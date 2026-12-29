#!/usr/bin/env bash
#
# Fails when prose carries a character that marks machine drafting, or when
# a file is not UTF-8 text, since the character search reads only UTF-8.
#
# The em-dash is banned outright and the en-dash is allowed only between
# digits, per the writing rules. The invisible characters belong to no rule
# because nobody types them deliberately: they arrive through copy and paste
# from a rendered page, and they survive into published content where any
# reader's tooling can grep for them.
#
# This checks characters and nothing else. Anthropic's text watermark lives in
# word choice, and its documentation states that nothing gets added to the
# output, so a clean run here says nothing at all about the watermark. Keeping
# that distinction visible matters more than catching either one.
#
# Written in bash with grep -E rather than in a scripting language, so the same
# file installs into every repository without adding an interpreter to any
# toolchain. The Maven image carries no python3; every one of these carries
# GNU grep, and so does the bash that Git for Windows ships. grep -P stays out:
# that build refuses -P under the C locale this check pins.
#
# Usage: check-text-characters.sh PATH [PATH ...]
set -uo pipefail
# An exported SHELLOPTS carries the caller's options into this bash, so every
# option the run depends on gets set here rather than inherited. Every status
# below gets captured and judged by hand, including grep answering 1 for a
# clean file, which an inherited errexit would turn into an early exit. The
# scratch files get rewritten for every file scanned, which an inherited
# noclobber would refuse after the first.
set +eEC
# POSIX mode, whether inherited through SHELLOPTS or switched on by
# POSIXLY_CORRECT, makes a failed exec redirection end the script with status
# 1, even inside an if, so a scratch file that cannot be opened would read as
# a finding and skip its diagnostic.
set +o posix
# An exported CDPATH makes cd print the directory it chose, which would land
# inside the scratch path resolved below.
unset CDPATH

# The patterns below match raw UTF-8 bytes, which requires grep to read bytes
# rather than characters, so the locale gets pinned rather than inherited. C
# exists in every environment, unlike C.UTF-8, and leaving the locale to the
# caller made this check find nothing under a UTF-8 locale and refuse to run
# under a C one.
export LC_ALL=C

# Every scan rests on grep telling a failed read apart from a clean file.
# GNU grep answers 2 for a read it could not finish. BusyBox grep answers 1,
# the status it uses for no match, and its count prints 0, so a file it could
# not read would scan clean. Nothing but GNU grep gets trusted.
if ! grep_version="$(grep --version 2>/dev/null)"; then
  grep_version=''
fi
case "${grep_version}" in
  *'(GNU grep)'*) ;;
  *)
    printf 'text character check needs GNU grep, since other implementations can report a file they could not read as clean.\n' >&2
    exit 2
    ;;
esac

# Patterns hold raw UTF-8 bytes, which bash's $'...' quoting builds from
# escapes, so this file stays ASCII and passes its own scan. ERE has no \x
# escape of its own, and byte sequences behave identically in every locale.
#
# Em-dash, the zero-width family, the invisible spaces, the curly quotes, and
# the ellipsis character.
readonly BANNED=$'\xE2\x80\x94|\xE2\x80[\x8B-\x8D]|\xE2\x81\xA0|\xC2\xA0|\xE2\x80\xAF|\xE2\x80\x89|\xC2\xAD|\xCD\x8F|\xE2\x80[\x98\x99\x9C\x9D]|\xE2\x80\xA6'
# An en-dash earns one exemption, a range between digits such as 2026-2027.
# ERE has no lookaround, so a line edge or a non-digit on either side stands
# in for one.
readonly EN_DASH=$'\xE2\x80\x93'
readonly EN_DASH_CONNECTOR="(^|[^0-9])${EN_DASH}|${EN_DASH}([^0-9]|\$)"
# A byte-order mark at the very start records the file's encoding, which .NET
# and MSBuild tooling write on purpose. Anywhere else it arrived by accident,
# so the leading one gets stripped before the search rather than reported.
readonly STRAY_BOM=$'\xEF\xBB\xBF'
# The locale grep reads each copy under to find bytes that are not UTF-8 text.
# Under it, . matches any valid character, NUL included, and nothing else.
readonly UTF8=C.UTF-8
# Without that locale grep falls back to C, where . matches every byte, so
# text in another encoding would pass. The run refuses instead.
if ! charmap="$(LC_ALL="${UTF8}" locale charmap 2>/dev/null)" || [ "${charmap}" != UTF-8 ]; then
  printf 'text character check needs the %s locale, which it uses to find text that is not UTF-8.\n' "${UTF8}" >&2
  exit 2
fi

# MSBuild's .props and .targets carry comments as much as a .csproj does.
readonly -a EXTENSIONS=(md mdx txt astro ts tsx js jsx json yml yaml py rs go java cs sh ps1 sql toml xml csproj props targets html css)
# Files whose whole name identifies them carry comments too, and an extension
# list never reaches them.
readonly -a NAMES=(Makefile Dockerfile Containerfile Jenkinsfile go.mod go.work CODEOWNERS .gitattributes .gitignore .dockerignore .editorconfig .env.example)
# Generated output carries whatever characters its generator chose, so a
# mutation report or a coverage page says nothing about prose written here.
# Editor settings stay local to one machine and are ignored by git, so scanning
# them would fail a local run on a file CI never sees. Each name matches a
# whole directory component below the root being scanned, never a substring
# and never a directory above that root.
readonly -a SKIP_DIRS=(node_modules vendor target dist .git .astro mutants.out bin obj __pycache__ .venv carousels StrykerOutput TestResults coverage pit-reports playwright-report .nyc_output htmlcov reports .idea .vscode)

# find prunes these during the walk rather than leaving a filter to drop them
# afterward: a pruned directory is never opened, so one it could not read
# cannot fail the run, and its contents are never listed at all.
PRUNE=(\()
for dir in "${SKIP_DIRS[@]}"; do
  PRUNE+=(-type d -name "${dir}" -o)
done
PRUNE+=(-type d -path '*/cypress/videos' -o -type d -path '*/cypress/screenshots' -o -name '*.backup-*' \))
readonly -a PRUNE

WANT=(\()
for extension in "${EXTENSIONS[@]}"; do
  WANT+=(-name "*.${extension}" -o)
done
for name in "${NAMES[@]}"; do
  WANT+=(-name "${name}" -o)
done
unset 'WANT[${#WANT[@]}-1]'
WANT+=(\))
readonly -a WANT

if [ "$#" -eq 0 ]; then
  echo 'usage: check-text-characters.sh PATH [PATH ...]' >&2
  exit 2
fi

# A pipeline reports the status of its last command and nothing else, which is
# why both of the fail-open defects below lived here: sed failing on a file it
# could not read and grep answering 1 on the empty input it got read as a clean
# file, and find failing on a subtree it could not read read as a smaller tree.
# Both readers now write to a file and get their status checked on its own.
# Assigned apart from readonly, which would answer for itself and hide a
# mktemp failure, leaving every scratch path below rooted at /.
if ! CREATED="$(mktemp -d)" || [ -z "${CREATED}" ]; then
  echo 'could not create a scratch directory' >&2
  exit 2
fi
readonly CREATED
# Cleanup holds the path exactly as mktemp answered it, so it still reaches the
# directory if resolving that path fails below. Nothing in this script changes
# directory, so a relative answer stays valid for the whole run.
# The scratch directory holds copies of every scanned file and the lines that
# matched, so a removal that fails is a failure of the run. An EXIT trap keeps
# the script's status even when its last command fails, so cleanup reports the
# failure and sets the status itself.
cleanup() {
  trap - EXIT
  if ! rm -rf -- "${CREATED}"; then
    display "${CREATED}"
    printf 'could not remove the scratch directory %s\n' "${SHOWN}" >&2
    exit 2
  fi
}
trap cleanup EXIT
# GNU mktemp keeps a relative TMPDIR relative, so a TMPDIR such as -local would
# hand sort and rm a path that reads as an option. Every later use takes the
# resolved, absolute path.
if ! SCRATCH="$(cd -P -- "${CREATED}" && pwd -P)" || [ -z "${SCRATCH}" ]; then
  echo 'could not resolve the scratch directory' >&2
  exit 2
fi
readonly SCRATCH
readonly LIST="${SCRATCH}/files"
readonly WALK_ERRORS="${SCRATCH}/walk-errors"
readonly RAW="${SCRATCH}/raw"
readonly SOURCE_SIZE="${SCRATCH}/source-size"
readonly SCRUBBED="${SCRATCH}/scrubbed"
readonly HITS="${SCRATCH}/hits"
readonly TEXT="${SCRATCH}/text"

# Names print through this, so a newline or other control character in a file
# name shows as an escape rather than splitting one finding across two lines.
# The name keeps its real bytes everywhere it gets used as a path.
display() {
  if [[ "$1" == *[[:cntrl:]]* ]]; then
    printf -v SHOWN '%q' "$1"
  else
    SHOWN="$1"
  fi
}

scanned=0
findings=0
broke=0

# Reads the file once, with the leading byte-order mark removed so a deliberate
# encoding marker never reports while the same character mid-file still does.
# Answers non-zero when the file could not be read, which the caller treats as a
# failure rather than as a file with nothing in it.
# Stores in the named variable the count a tool printed, with the padding
# BusyBox wc adds removed, and fails unless what remains is a plain decimal
# number. An empty or garbled count would otherwise read as zero inside $(( ))
# or fail to compare at all inside [ ], and either way let a check pass that
# never ran.
count() {
  local count_name="$1" count_value="$2"
  # Only the padding around the number goes. Whitespace inside it means the
  # tool printed something other than one count, such as two lines.
  count_value="${count_value#"${count_value%%[![:space:]]*}"}"
  count_value="${count_value%"${count_value##*[![:space:]]}"}"
  case "${count_value}" in
    '' | *[!0-9]*) return 1 ;;
  esac
  # Eighteen digits stay inside bash's 64-bit arithmetic, where a longer
  # number would wrap, possibly to zero.
  [ "${#count_value}" -le 18 ] || return 1
  printf -v "${count_name}" '%d' "$((10#${count_value}))"
}

# How long one source file gets to open and copy. Nothing in a source tree
# needs more, and a FIFO swapped in for a listed file would otherwise hold the
# open forever, since bash has no way to open a file without blocking.
readonly SOURCE_SECONDS=60
# Not regular, and outside the walked tree, as copy_source reports them.
readonly NOT_REGULAR=4
readonly OUTSIDE=5
# What scrub answers for a file that opens with a UTF-16 byte-order mark.
# Every pattern below matches UTF-8 bytes and would find nothing in UTF-16
# text, so such a file gets reported rather than scanned.
readonly NOT_UTF8=2

# Runs in a child shell under timeout, so a blocked open ends with the child.
# It opens the source read-only, which never creates a file the walk listed
# but someone deleted since, and it takes the type, the size and the contents
# from that one descriptor, so a file replaced while the scan runs cannot be
# checked as one thing and copied as another. bash's test inspects the open
# descriptor itself for /dev/fd/N. The size comes from metadata, so measuring
# it reads nothing.
#
# A third argument names the physical directory a walk started from. The file
# actually opened, as the kernel reports it for the descriptor, must lie
# inside it, so a symlink found during the walk cannot pull in a file from
# elsewhere on the machine, even one swapped in after the walk listed it.
copy_source() {
  set +o posix
  # An exported BASHOPTS can carry nocasematch into this shell, which would
  # let the case below accept a sibling directory whose name differs only in
  # case.
  shopt -u nocasematch
  local src opened
  exec {src}< "$1" || exit 1
  [ -f "/dev/fd/${src}" ] || exit "${NOT_REGULAR}"
  if [ "$#" -ge 3 ]; then
    opened="$(readlink -- "/proc/self/fd/${src}")" || exit 1
    case "${opened}" in
      "$3"/*) ;;
      *) exit "${OUTSIDE}" ;;
    esac
  fi
  stat -L -c %s -- "/dev/fd/${src}" > "$2" || exit 1
  cat <&"${src}"
}
export -f copy_source
export NOT_REGULAR OUTSIDE

scrub() {
  local file="$1" shown="$2" status printed size raw_size head scrubbed_size
  timeout "${SOURCE_SECONDS}" bash -c 'copy_source "$@"' copy_source "${file}" "${SOURCE_SIZE}" "${SCOPE[@]}" > "${RAW}" 2>/dev/null
  status=$?
  case "${status}" in
    0) ;;
    "${NOT_REGULAR}")
      printf '%s is not a regular file\n' "${shown}" >&2
      return 1
      ;;
    "${OUTSIDE}")
      printf '%s leads outside the tree being scanned\n' "${shown}" >&2
      return 1
      ;;
    # GNU timeout answers 124 when the limit fires, and BusyBox answers 143.
    124 | 143)
      printf 'timed out reading %s\n' "${shown}" >&2
      return 1
      ;;
    *)
      printf 'could not read %s\n' "${shown}" >&2
      return 1
      ;;
  esac
  # A copy tool's exit status alone proves nothing: BusyBox answers 0 after a
  # read that failed partway or a write that never landed, so the copy gets
  # held to the size the descriptor reported.
  if ! printed="$(< "${SOURCE_SIZE}")" || ! count size "${printed}"; then
    printf 'could not read %s\n' "${shown}" >&2
    return 1
  fi
  if ! printed="$(wc -c < "${RAW}")" || ! count raw_size "${printed}" || [ "${raw_size}" -ne "${size}" ]; then
    printf 'could not read %s completely\n' "${shown}" >&2
    return 1
  fi
  # The first bytes get compared as hex, since command substitution would
  # drop a NUL or a trailing newline among them.
  if ! head="$(od -An -tx1 -N3 -- "${RAW}")"; then
    printf 'could not read %s\n' "${shown}" >&2
    return 1
  fi
  head="${head//[[:space:]]/}"
  case "${head}" in
    fffe* | feff*) return "${NOT_UTF8}" ;;
  esac
  if [ "${head}" != efbbbf ]; then
    SCAN="${RAW}"
    return 0
  fi
  if ! tail -c +4 -- "${RAW}" > "${SCRUBBED}" 2>/dev/null \
    || ! printed="$(wc -c < "${SCRUBBED}")" \
    || ! count scrubbed_size "${printed}" \
    || [ "${scrubbed_size}" -ne "$((raw_size - 3))" ]; then
    printf 'could not read %s completely\n' "${shown}" >&2
    return 1
  fi
  SCAN="${SCRUBBED}"
}

# Every pattern above matches UTF-8 bytes, so text in any other encoding, such
# as Windows-1252 or UTF-16 without a byte-order mark, would pass unread. A
# line holding a byte that is not UTF-8, or a NUL, which UTF-8 text never
# holds but UTF-16 holds in nearly every character, gets reported. tr turns
# each NUL into 0xFF, a byte UTF-8 never uses, so it cannot complete a
# sequence the bytes before it began, and one grep under the UTF-8 locale
# finds both, with their line numbers.
check_encoding() {
  local file="$1" fd status printed scan_size text_size
  if ! exec {fd}> "${TEXT}"; then
    printf 'could not check the encoding of %s\n' "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  tr '\0' '\377' < "${SCAN}" >&"${fd}"
  status=$?
  exec {fd}>&-
  if [ "${status}" -ne 0 ] \
    || ! printed="$(stat -c %s -- "${SCAN}")" || ! count scan_size "${printed}" \
    || ! printed="$(stat -c %s -- "${TEXT}")" || ! count text_size "${printed}" \
    || [ "${text_size}" -ne "${scan_size}" ]; then
    printf 'could not check the encoding of %s\n' "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  report "${file}" '.*' 'not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8' "${TEXT}" "${UTF8}" -x -v
}

# Reports every line of the scan copy matching a pattern. A fourth argument
# names another copy to read instead, a fifth the locale to read it under, and
# any further arguments go to grep.
report() {
  local file="$1" pattern="$2" reason="$3" status expected read_back=0 out in
  local source="${4:-${SCAN}}" locale="${5:-C}"
  local -a flags=("${@:6}")
  # -a treats the scrubbed copy as text, so a stray control byte cannot silence
  # a match. The file name comes from the caller because the bytes being read
  # live in the scrubbed copy, which is not the name a reader needs to see.
  #
  # The output descriptor gets opened once and checked, then handed to grep.
  # A redirect on grep itself answers 1 when it fails, the same status grep
  # uses for no match, and a here-string hides its own temporary file.
  if ! exec {out}> "${HITS}"; then
    printf 'could not record the matches in %s\n' "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  LC_ALL="${locale}" grep -naE "${flags[@]}" -- "${pattern}" "${source}" >&"${out}"
  status=$?
  exec {out}>&-
  # grep answers 0 for a match and 1 for none. Anything higher means grep
  # itself failed, and a check that treats its own failure as a clean result
  # reports green for whatever it never read.
  if [ "${status}" -gt 1 ]; then
    printf 'grep failed with status %s on %s\n' "${status}" "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  # read answers the same status for an I/O error as for the end of the file,
  # so the loop below cannot tell a cut-short read from a finished one. An
  # independent count of matching lines settles it: every line grep counted
  # must come back out of the file.
  expected="$(LC_ALL="${locale}" grep -caE "${flags[@]}" -- "${pattern}" "${source}")"
  status=$?
  if [ "${status}" -gt 1 ]; then
    printf 'grep failed with status %s counting matches in %s\n' "${status}" "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  if ! count expected "${expected}"; then
    printf 'grep printed no usable count of matches in %s\n' "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  if ! exec {in}< "${HITS}"; then
    printf 'could not read the matches found in %s\n' "${file}" >&2
    broke=$((broke + 1))
    return
  fi
  while IFS= read -r -u "${in}" hit; do
    read_back=$((read_back + 1))
    printf '  %s:%s: %s\n' "${file}" "${hit%%:*}" "${reason}" >&2
    findings=$((findings + 1))
  done
  exec {in}<&-
  if [ "${read_back}" -ne "${expected}" ]; then
    printf 'read back %s of %s matches found in %s\n' "${read_back}" "${expected}" "${file}" >&2
    broke=$((broke + 1))
  fi
}

# The cypress patterns in PRUNE need a cypress component in the path find
# prints, which a root such as . or .. run from inside a cypress directory
# never shows. When the root itself resolves to a directory named cypress, its
# own videos and screenshots get pruned by the root's spelling instead. The
# root goes into a find pattern, so its glob characters get escaped first.
# Always answers 0: a root that cannot be entered fails in the walk itself.
# Sets ESCAPED to the name with every glob character escaped, so find -path
# matches it literally.
glob_escape() {
  ESCAPED="${1//\\/\\\\}"
  ESCAPED="${ESCAPED//\*/\\*}"
  ESCAPED="${ESCAPED//\?/\\?}"
  ESCAPED="${ESCAPED//\[/\\[}"
}

# Sets REAL to the physical path of a directory, or fails. -P resolves
# symlinks, so a link with any name leads to the directory find -H follows it
# into. Command substitution strips every trailing newline, which would make
# a directory named cypress plus a newline read as cypress, so a sentinel
# after pwd keeps those bytes and only the one newline pwd adds gets removed.
resolve_directory() {
  REAL="$(cd -P -- "$1" 2>/dev/null && pwd -P && printf x)" || return 1
  REAL="${REAL%x}"
  REAL="${REAL%$'\n'}"
}

# Takes the root and its physical path, resolved once by the caller, so the
# prune and the scope below judge the same directory.
cypress_prune() {
  local dir="$1" real="$2"
  ROOT_PRUNE=("${PRUNE[@]}")
  if [ "${real##*/}" = cypress ]; then
    glob_escape "${dir}"
    unset 'ROOT_PRUNE[${#ROOT_PRUNE[@]}-1]'
    ROOT_PRUNE+=(-o -type d -path "${ESCAPED}/videos" -o -type d -path "${ESCAPED}/screenshots" \))
  fi
  return 0
}

# Rewrites a path without empty or . components, so cypress, ./cypress,
# cypress/ and cypress/. all walk as ./cypress and the skip patterns, which
# match the literal paths find prints, treat them alike. Every relative result
# starts with ./, because find reads a leading dash, ! or ( as part of its
# expression and sed and grep read a leading dash as an option. .. stays as
# written, since collapsing it lexically would change where a symlink leads.
normalize() {
  local rest="$1" part out=''
  while [ -n "${rest}" ]; do
    part="${rest%%/*}"
    if [ "${part}" = "${rest}" ]; then
      rest=''
    else
      rest="${rest#*/}"
    fi
    case "${part}" in
      '' | .) ;;
      *) out="${out:+${out}/}${part}" ;;
    esac
  done
  case "$1" in
    /*) NORMALIZED="/${out}" ;;
    *) NORMALIZED="./${out}" ;;
  esac
  NORMALIZED="${NORMALIZED%/}"
  [ -n "${NORMALIZED}" ] || NORMALIZED=/
}

for root in "$@"; do
  if [ ! -e "${root}" ]; then
    display "${root}"
    printf 'path does not exist: %s\n' "${SHOWN}" >&2
    exit 2
  fi
  # Only a regular file or a directory can be scanned. A FIFO, socket or
  # device would fall through to the walk, find nothing below it, and pass.
  # The type gets decided once, here, and every later step holds the root to
  # it: the walk lists a directory root only while it is still a directory,
  # and the copy refuses a file root that is no longer a regular file.
  if [ -f "${root}" ]; then
    kind=file
  elif [ -d "${root}" ]; then
    kind=directory
  else
    display "${root}"
    printf 'not a file or directory: %s\n' "${SHOWN}" >&2
    exit 2
  fi
  normalize "${root}"
  root="${NORMALIZED}"
  display "${root}"
  shown_root="${SHOWN}"
  # A root named on the command line gets scanned whatever its name or
  # extension, because naming it is the request. -H follows a root that is a
  # symlink; without it find lists the link itself and the run passed with
  # nothing scanned.
  if [ "${kind}" = file ]; then
    # A file named as a root is the request itself, so it opens wherever it
    # leads.
    SCOPE=()
    if ! printf '%s\0' "${root}" > "${LIST}"; then
      printf 'could not record %s for scanning\n' "${shown_root}" >&2
      broke=$((broke + 1))
      continue
    fi
    # LC_ALL=C makes the length a byte count, and the NUL adds one.
    listed=$((${#root} + 1))
    root_seen=1
  else
    # -mindepth 1 keeps the skip names off the root itself, so a checkout that
    # happens to sit in a directory called bin still gets scanned. find's
    # stderr lands in a file, where a directory it could not read fails the
    # run instead of looking like a directory holding nothing. Whatever it did
    # reach still gets scanned, because findings from part of a tree beat
    # none. Names travel NUL-delimited, since a newline is legal in a file
    # name.
    #
    # find writes into a pipe rather than the list file, because BusyBox find
    # answers 0 when a write to a file fails. wc counts every byte find
    # produced, tee records them, and the list file must then measure that
    # count, so a write that failed silently cannot pass as a short tree.
    #
    # The root itself gets listed first, and only while it is still a
    # directory. A root replaced by a file or a FIFO since the checks above
    # walks as nothing at all, and with find answering 0 that would pass as
    # an empty tree. The read loop below requires the root's own entry. The
    # root clause comes first, so the skip names never apply to the root.
    #
    # A symlink with a selected name gets listed too, since the compiler and
    # every other reader follow it to its target. The copy follows it the same
    # way, and fails the run for a link that dangles or leads to anything but
    # a regular file.
    #
    # The physical root also bounds where any file found below it may lead.
    # A root of / leaves an empty prefix, which still matches every absolute
    # path.
    if ! resolve_directory "${root}"; then
      printf 'could not resolve %s\n' "${shown_root}" >&2
      broke=$((broke + 1))
      continue
    fi
    cypress_prune "${root}" "${REAL}"
    SCOPE=("${REAL%/}")
    glob_escape "${root}"
    root_seen=0
    walk="$(find -H "${root}" -path "${ESCAPED}" \( -type d -print0 -o -prune \) \
      -o "${ROOT_PRUNE[@]}" -prune -o \( -type f -o -type l \) "${WANT[@]}" -print0 2> "${WALK_ERRORS}" \
      | tee -- "${LIST}" | wc -c; printf ' %s' "${PIPESTATUS[@]}")"
    walk_parts=(${walk})
    if [ "${#walk_parts[@]}" -ne 4 ] || ! count listed "${walk_parts[0]}" \
      || [ "${walk_parts[2]}" -ne 0 ] || [ "${walk_parts[3]}" -ne 0 ]; then
      printf 'could not record the file list under %s\n' "${shown_root}" >&2
      broke=$((broke + 1))
      continue
    fi
    if [ "${walk_parts[1]}" -ne 0 ]; then
      printf 'could not walk every path under %s\n' "${shown_root}" >&2
      sed 's/^/  /' "${WALK_ERRORS}" >&2
      broke=$((broke + 1))
    fi
  fi
  if ! printed="$(stat -c %s -- "${LIST}")" || ! count recorded "${printed}" || [ "${recorded}" -ne "${listed}" ]; then
    printf 'could not record the file list under %s completely\n' "${shown_root}" >&2
    broke=$((broke + 1))
    continue
  fi

  # sort rewrites the list in place, so the result gets measured again rather
  # than trusted on its status.
  if ! sort -z -o "${LIST}" -- "${LIST}"; then
    printf 'could not sort the file list under %s\n' "${shown_root}" >&2
    broke=$((broke + 1))
    continue
  fi
  if ! printed="$(stat -c %s -- "${LIST}")" || ! count recorded "${printed}" || [ "${recorded}" -ne "${listed}" ]; then
    printf 'could not sort the file list under %s completely\n' "${shown_root}" >&2
    broke=$((broke + 1))
    continue
  fi

  # The same end-of-file ambiguity applies here, so the number of names in
  # the list gets counted on its own and the loop must read every one of them.
  if ! printed="$(tr -cd '\0' < "${LIST}" | wc -c)" || ! count expected_files "${printed}"; then
    printf 'could not count the file list under %s\n' "${shown_root}" >&2
    broke=$((broke + 1))
    continue
  fi
  if ! exec {list_fd}< "${LIST}"; then
    printf 'could not read the file list under %s\n' "${shown_root}" >&2
    broke=$((broke + 1))
    continue
  fi
  listed=0
  while IFS= read -r -d '' -u "${list_fd}" file; do
    listed=$((listed + 1))
    if [ "${root_seen}" -eq 0 ] && [ "${file}" = "${root}" ]; then
      root_seen=1
      continue
    fi
    scanned=$((scanned + 1))
    display "${file}"
    scrub "${file}" "${SHOWN}"
    case "$?" in
      0) ;;
      "${NOT_UTF8}")
        printf '  %s:1: %s\n' "${SHOWN}" 'UTF-16 byte-order mark; save the file as UTF-8, the only encoding this check can read' >&2
        findings=$((findings + 1))
        continue
        ;;
      *)
        broke=$((broke + 1))
        continue
        ;;
    esac
    report "${SHOWN}" "${BANNED}" 'banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
    report "${SHOWN}" "${EN_DASH_CONNECTOR}" 'en-dash outside a number range; use a comma and a conjunction'
    report "${SHOWN}" "${STRAY_BOM}" 'stray byte-order mark inside the file'
    check_encoding "${SHOWN}"
  done
  exec {list_fd}<&-
  if [ "${root_seen}" -ne 1 ]; then
    printf '%s stopped being a directory before it could be walked\n' "${shown_root}" >&2
    broke=$((broke + 1))
  fi
  if [ "${listed}" -ne "${expected_files}" ]; then
    printf 'read %s of %s listed files under %s\n' "${listed}" "${expected_files}" "${shown_root}" >&2
    broke=$((broke + 1))
  fi
done

# Cleanup runs before any summary, so a run whose scratch copies stay behind
# never announces a result.
cleanup

if [ "${broke}" -gt 0 ]; then
  echo >&2
  echo "text character check could not finish ${broke} step(s) of reading or checking files." >&2
  echo 'Treat this as a failure rather than a pass: a check that could not read a file knows nothing about it.' >&2
  exit 2
fi

if [ "${findings}" -gt 0 ]; then
  echo >&2
  echo "text character check failed, ${findings} finding(s) across ${scanned} files." >&2
  echo 'Each line above names a banned character or text that is not UTF-8, and how to fix it.' >&2
  exit 1
fi

printf 'text characters ok: %s files scanned, no banned characters\n' "${scanned}"
