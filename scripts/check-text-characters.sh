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
# output, so a clean run here says nothing at all about the watermark.
#
# Written in bash with grep -E, so the same file installs into every
# repository without adding an interpreter to any toolchain. grep -P stays
# out: the Git for Windows build refuses it under the C locale pinned below.
#
# Usage: check-text-characters.sh PATH [PATH ...]
# Every status gets judged by hand, including grep answering 1 for a clean
# file, so errexit stays off even when the caller exports it.
set +e -uo pipefail
# An exported SHELLOPTS or BASHOPTS can carry noclobber, which would refuse to
# rewrite the scratch files for each file scanned, and nocasematch, which
# would let the link boundary below accept a sibling spelled in another case.
set +C
shopt -u nocasematch
# POSIX mode, inherited or switched on by POSIXLY_CORRECT, ends the script on
# a failed exec redirection before its error branch can report it.
set +o posix

# The patterns match raw UTF-8 bytes, so grep reads bytes under C rather than
# characters under whatever locale the caller set.
export LC_ALL=C

# Every scan rests on grep telling a failed read apart from a clean file, and
# on its UTF-8 locale handling. BusyBox grep answers the clean status for text
# that is not UTF-8, so nothing but GNU grep gets trusted.
case "$(grep --version 2>/dev/null)" in
  *'(GNU grep)'*) ;;
  *)
    printf 'text character check needs GNU grep, since other implementations can pass text they could not check.\n' >&2
    exit 2
    ;;
esac

# $'...' builds the bytes from escapes, so this file stays ASCII and passes
# its own scan. Em-dash, the zero-width family, the invisible spaces, the
# curly quotes, and the ellipsis character.
readonly BANNED=$'\xE2\x80\x94|\xE2\x80[\x8B-\x8D]|\xE2\x81\xA0|\xC2\xA0|\xE2\x80\xAF|\xE2\x80\x89|\xC2\xAD|\xCD\x8F|\xE2\x80[\x98\x99\x9C\x9D]|\xE2\x80\xA6'
# An en-dash earns one exemption, a range between digits such as 2026-2027.
readonly EN_DASH=$'\xE2\x80\x93'
readonly EN_DASH_CONNECTOR="(^|[^0-9])${EN_DASH}|${EN_DASH}([^0-9]|\$)"
# A byte-order mark at the very start records the file's encoding on purpose
# and gets stripped before the search. Anywhere else it arrived by accident.
readonly STRAY_BOM=$'\xEF\xBB\xBF'
# Under this locale . matches any valid UTF-8 character and nothing else.
# Without it grep falls back to C, where . matches every byte and text in
# another encoding would pass, so the run refuses instead.
readonly UTF8=C.UTF-8
if [ "$(LC_ALL="${UTF8}" locale charmap 2>/dev/null)" != UTF-8 ]; then
  printf 'text character check needs the %s locale, which it uses to find text that is not UTF-8.\n' "${UTF8}" >&2
  exit 2
fi

readonly -a EXTENSIONS=(md mdx txt astro ts tsx js jsx json yml yaml py rs go java cs sh ps1 sql toml xml csproj props targets html css)
# Files whose whole name identifies them carry comments too.
readonly -a NAMES=(Makefile Dockerfile Containerfile Jenkinsfile go.mod go.work CODEOWNERS .gitattributes .gitignore .dockerignore .editorconfig .env.example)
# Generated output carries whatever characters its generator chose, and editor
# settings stay on one machine. find prunes these, so they are never opened.
readonly -a SKIP_DIRS=(node_modules vendor target dist .git .astro mutants.out bin obj __pycache__ .venv carousels StrykerOutput TestResults coverage pit-reports playwright-report .nyc_output htmlcov reports .idea .vscode)

PRUNE=(\()
for dir in "${SKIP_DIRS[@]}"; do
  PRUNE+=(-name "${dir}" -o)
done
PRUNE+=(-path '*/cypress/videos' -o -path '*/cypress/screenshots' -o -name '*.backup-*' \))
WANT=(\()
for extension in "${EXTENSIONS[@]}"; do
  WANT+=(-name "*.${extension}" -o)
done
for name in "${NAMES[@]}"; do
  WANT+=(-name "${name}" -o)
done
WANT[${#WANT[@]}-1]=\)

if [ "$#" -eq 0 ]; then
  echo 'usage: check-text-characters.sh PATH [PATH ...]' >&2
  exit 2
fi

# Names print through this, so a control character in a file name shows as an
# escape rather than splitting one diagnostic across lines. The name keeps its
# real bytes everywhere it gets used as a path.
show() {
  if [[ "$1" == *[[:cntrl:]]* ]]; then
    printf -v SHOWN '%q' "$1"
  else
    SHOWN="$1"
  fi
}

SCRATCH="$(mktemp -d)" || exit 2
readonly SCRATCH
# The scratch directory holds copies of scanned files, so a removal that fails
# fails the run. It runs before the summary on the way out, and from the trap
# on every earlier exit.
remove_scratch() {
  trap - EXIT
  if ! rm -rf -- "${SCRATCH}"; then
    show "${SCRATCH}"
    printf 'could not remove the scratch directory %s\n' "${SHOWN}" >&2
    exit 2
  fi
}
trap 'status=$?; remove_scratch; exit "${status}"' EXIT
readonly LIST="${SCRATCH}/files"
readonly WALK_ERRORS="${SCRATCH}/walk-errors"
readonly COPY="${SCRATCH}/copy"
readonly HITS="${SCRATCH}/hits"

scanned=0
findings=0
broke=0

# Copies the file once, without its leading byte-order mark. Each NUL becomes
# 0xFF, a byte UTF-8 never uses, so UTF-16 text, which holds a NUL in nearly
# every character, fails the encoding check. Answers non-zero when the file
# could not be read, which the caller treats as a failure rather than as a
# file with nothing in it.
scrub() {
  if ! sed -e '1s/^\xEF\xBB\xBF//' -- "$1" 2>/dev/null | tr '\0' '\377' > "${COPY}"; then
    printf 'could not read %s\n' "${SHOWN}" >&2
    return 1
  fi
}

# Reports every line of the copy that grep matches, read under the locale and
# with the flags the caller gives, the pattern last behind -e. A search that
# fails sets file_broke.
report() {
  local reason="$1" locale="$2" status out in hit
  shift 2
  # The matches go to a file opened and checked first, since a redirect that
  # fails on grep itself answers 1, the status grep uses for no match.
  if ! exec {out}> "${HITS}"; then
    printf 'could not record the matches in %s\n' "${SHOWN}" >&2
    file_broke=1
    return
  fi
  LC_ALL="${locale}" grep -naE "${@:1:$#-1}" -e "${@: -1}" -- "${COPY}" >&"${out}"
  status=$?
  exec {out}>&-
  # grep answers 0 for a match and 1 for none. Anything higher means grep
  # itself failed, and a check that reads its own failure as a clean result
  # reports green for whatever it never read.
  if [ "${status}" -gt 1 ]; then
    printf 'grep failed with status %s on %s\n' "${status}" "${SHOWN}" >&2
    file_broke=1
    return
  fi
  if ! exec {in}< "${HITS}"; then
    printf 'could not read back the matches in %s\n' "${SHOWN}" >&2
    file_broke=1
    return
  fi
  while IFS= read -r -u "${in}" hit; do
    printf '  %s:%s: %s\n' "${SHOWN}" "${hit%%:*}" "${reason}" >&2
    findings=$((findings + 1))
  done
  exec {in}<&-
}

# Escapes the characters find -path treats as a glob, so a root matches only
# itself.
glob_escape() {
  ESCAPED="${1//\\/\\\\}"
  ESCAPED="${ESCAPED//\*/\\*}"
  ESCAPED="${ESCAPED//\?/\\?}"
  ESCAPED="${ESCAPED//\[/\\[}"
}

# A link found inside a directory root gets scanned only when it leads to a
# regular file inside that root, so a scan never reaches outside the tree it
# was given and a dangling link fails rather than passing unread.
check_link() {
  local target
  # The x keeps a trailing newline in the target's name from being stripped.
  if ! target="$(realpath -e -- "$1" 2>/dev/null && printf x)"; then
    target=''
  fi
  target="${target%x}"
  target="${target%$'\n'}"
  if [ -z "${target}" ] || [ ! -f "${target}" ]; then
    printf '%s is a link that dangles or leads to something other than a file\n' "${SHOWN}" >&2
    return 1
  fi
  case "${target}" in
    "${REAL%/}"/*) ;;
    *)
      printf '%s leads outside %s\n' "${SHOWN}" "${SHOWN_ROOT}" >&2
      return 1
      ;;
  esac
}

for root in "$@"; do
  if [ ! -e "${root}" ]; then
    show "${root}"
    printf 'path does not exist: %s\n' "${SHOWN}" >&2
    broke=$((broke + 1))
    continue
  fi
  # find reads a root starting with a dash, ! or ( as part of its expression.
  case "${root}" in
    /* | ./* | . | ..) ;;
    *) root="./${root}" ;;
  esac
  # Trailing slashes come off, so find prints a/b rather than a//b and the
  # patterns built from the root's spelling below match what it prints.
  while [[ "${root}" == */ && "${root}" != / ]]; do
    root="${root%/}"
  done
  show "${root}"
  SHOWN_ROOT="${SHOWN}"
  # A file named on the command line always gets scanned. Below a directory
  # root, -H follows the root if it is a link, and the filters apply only to
  # what lies inside it. A directory find could not read would otherwise look
  # like one holding nothing, so whatever it did reach still gets scanned and
  # the failure still fails the run.
  if [ ! -d "${root}" ]; then
    # A FIFO could wait forever for a writer and a device could stream without
    # end, so only a regular file named directly gets read.
    if [ ! -f "${root}" ]; then
      printf '%s is not a regular file\n' "${SHOWN_ROOT}" >&2
      broke=$((broke + 1))
      continue
    fi
    if ! printf '%s\0' "${root}" > "${LIST}"; then
      printf 'could not record %s for scanning\n' "${SHOWN_ROOT}" >&2
      broke=$((broke + 1))
      continue
    fi
  else
    # The physical path bounds where links below the root may lead. pwd -P
    # resolves it, and the x keeps a trailing newline in a name from being
    # stripped. A root that is itself a cypress directory, such as . run from
    # inside one, prunes its own videos and screenshots by its spelling.
    if ! REAL="$(cd -P -- "${root}" && pwd -P && printf x)"; then
      printf 'could not resolve %s\n' "${SHOWN_ROOT}" >&2
      broke=$((broke + 1))
      continue
    fi
    REAL="${REAL%x}"
    REAL="${REAL%$'\n'}"
    # pwd -P keeps a leading // that realpath collapses, so the boundary
    # starts with one slash to match the targets it gets compared with.
    while [[ "${REAL}" == //* ]]; do
      REAL="${REAL#/}"
    done
    ROOT_PRUNE=("${PRUNE[@]}")
    if [ "${REAL##*/}" = cypress ]; then
      glob_escape "${root}"
      ROOT_PRUNE[${#ROOT_PRUNE[@]}-1]=-o
      ROOT_PRUNE+=(-path "${ESCAPED}/videos" -o -path "${ESCAPED}/screenshots" \))
    fi
    if ! find -H "${root}" -mindepth 1 "${ROOT_PRUNE[@]}" -prune -o \( -type f -o -type l \) "${WANT[@]}" -print0 \
      > "${LIST}" 2> "${WALK_ERRORS}"; then
      printf 'could not walk every path under %s\n' "${SHOWN_ROOT}" >&2
      sed -e 's/^/  /' -- "${WALK_ERRORS}" >&2
      broke=$((broke + 1))
    fi
  fi
  # The list gets opened once and checked, since a redirect that fails on the
  # loop itself would end it quietly and read as a tree holding nothing.
  if ! exec {list_fd}< "${LIST}"; then
    printf 'could not read the file list under %s\n' "${SHOWN_ROOT}" >&2
    broke=$((broke + 1))
    continue
  fi
  while IFS= read -r -d '' -u "${list_fd}" file; do
    scanned=$((scanned + 1))
    show "${file}"
    if [ -L "${file}" ] && [ -d "${root}" ] && ! check_link "${file}"; then
      broke=$((broke + 1))
      continue
    fi
    if ! scrub "${file}"; then
      broke=$((broke + 1))
      continue
    fi
    # A file counts once in the summary however many of its searches fail.
    file_broke=0
    report 'banned character: em-dash, an invisible character, a curly quote, or an ellipsis character' C "${BANNED}"
    report 'en-dash outside a number range; use a comma and a conjunction' C "${EN_DASH_CONNECTOR}"
    report 'stray byte-order mark inside the file' C "${STRAY_BOM}"
    report 'not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8' "${UTF8}" -x -v '.*'
    broke=$((broke + file_broke))
  done
  exec {list_fd}<&-
done

remove_scratch

if [ "${broke}" -gt 0 ]; then
  echo >&2
  echo "text character check could not read ${broke} path(s)." >&2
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
