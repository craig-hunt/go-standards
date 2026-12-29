#!/usr/bin/env bash
#
# Behavior tests for check-text-characters.sh. Every fixture gets built here
# from printf escapes, so this file stays ASCII and passes the scan it tests.
# A failing command inside the checker gets simulated with an exported bash
# function, which the checker's bash runs ahead of the real command.
#
# Usage: check-text-characters.test.sh
set -euo pipefail
# The output file gets rewritten for every case, which an inherited noclobber
# would refuse.
set +C
export LC_ALL=C
unset CDPATH
# mktemp keeps a relative TMPDIR relative, which would point somewhere else
# once a case changes directory, so it resolves first.
if [ -n "${TMPDIR:-}" ]; then
  TMPDIR="$(cd -P -- "${TMPDIR}" && pwd -P)"
  export TMPDIR
fi

CHECK="$(cd -- "$(dirname -- "$0")" && pwd)/check-text-characters.sh"
readonly CHECK
readonly EM_DASH=$'\xE2\x80\x94'
readonly EN_DASH=$'\xE2\x80\x93'
readonly BOM=$'\xEF\xBB\xBF'
readonly CLEAN=0
readonly FOUND=1
readonly BROKEN=2
readonly BANNED_REASON='banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
readonly NOT_UTF8_REASON='not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8'

WORK="$(mktemp -d)"
readonly WORK
# The permission reset is best effort, so a failure there still leaves the
# removal to run, and a removal that fails fails the suite.
cleanup() {
  local status=$?
  trap - EXIT
  chmod -R u+rwx -- "${WORK}" 2>/dev/null || true
  if ! rm -rf -- "${WORK}"; then
    printf 'could not remove the test directory %s\n' "${WORK}" >&2
    exit 2
  fi
  exit "${status}"
}
trap cleanup EXIT
readonly OUT="${WORK}/out"

passed=0
failed=0
SIMULATE=()
# A case that could hang sets a limit, so a regression fails that case by name
# instead of stalling the suite.
LIMIT=()

fail() {
  failed=$((failed + 1))
  printf 'FAIL %s\n' "$1" >&2
  sed 's/^/    /' "${OUT}" >&2
}

# Starts an empty case directory and clears any simulated failure.
fresh() {
  CASE="${WORK}/$1"
  mkdir -- "${CASE}"
  SIMULATE=()
  LIMIT=()
}

# The checker never answers this, so it marks a case directory the harness
# could not enter, which stops the suite rather than reading as a result.
readonly NO_CASE=125

# Runs the check inside the case directory and compares its exit status. The
# output file gets opened under errexit, so a failure to open it stops the
# suite instead of reading as the checker's status.
expect() {
  local label="$1" want="$2" got=0 log
  shift 2
  exec {log}> "${OUT}"
  (cd -- "${CASE}" || exit "${NO_CASE}"; "${LIMIT[@]}" env "${SIMULATE[@]}" bash "${CHECK}" "$@") < /dev/null >&"${log}" 2>&1 || got=$?
  exec {log}>&-
  if [ "${got}" -eq "${NO_CASE}" ]; then
    printf 'could not enter the case directory %s\n' "${CASE}" >&2
    exit 2
  fi
  if [ "${got}" -eq "${want}" ]; then
    passed=$((passed + 1))
  else
    fail "${label}: wanted exit ${want}, got ${got}"
  fi
}

expect_line() {
  if grep -F -x -q -- "$2" "${OUT}"; then
    passed=$((passed + 1))
  else
    fail "$1: no line reading '$2'"
  fi
}

# One case per banned character, each a file holding only that character.
for pair in 'em-dash:\xE2\x80\x94' 'zero-width space:\xE2\x80\x8B' 'zero-width non-joiner:\xE2\x80\x8C' \
  'zero-width joiner:\xE2\x80\x8D' 'word joiner:\xE2\x81\xA0' 'no-break space:\xC2\xA0' \
  'narrow no-break space:\xE2\x80\xAF' 'thin space:\xE2\x80\x89' 'soft hyphen:\xC2\xAD' \
  'combining grapheme joiner:\xCD\x8F' 'left single quote:\xE2\x80\x98' 'right single quote:\xE2\x80\x99' \
  'left double quote:\xE2\x80\x9C' 'right double quote:\xE2\x80\x9D' 'ellipsis:\xE2\x80\xA6'; do
  fresh "char-${pair%%:*}"
  printf "one ${pair#*:} two\n" > "${CASE}/a.md"
  expect "a ${pair%%:*} is reported" "${FOUND}" .
  expect_line "a ${pair%%:*} is named" "  ./a.md:1: ${BANNED_REASON}"
done

fresh clean
printf 'plain text\n' > "${CASE}/a.md"
expect 'a clean tree passes' "${CLEAN}" .
expect_line 'a clean tree is counted' 'text characters ok: 1 files scanned, no banned characters'
printf 'caf\xC3\xA9 costs \xE2\x82\xAC5, \xE4\xB8\xAD\xE6\x96\x87 \xF0\x9F\x98\x80\n' > "${CASE}/accents.md"
expect 'valid non-ASCII text passes' "${CLEAN}" .
SIMULATE=(LC_ALL=C.UTF-8)
expect 'valid non-ASCII text passes under a UTF-8 caller locale' "${CLEAN}" .
expect_line 'valid non-ASCII text is counted under a UTF-8 caller locale' 'text characters ok: 2 files scanned, no banned characters'
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
expect 'a banned character is found under a UTF-8 caller locale' "${FOUND}" .
for setting in SHELLOPTS=errexit SHELLOPTS=noclobber POSIXLY_CORRECT=1; do
  SIMULATE=("${setting}")
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  expect "a banned character is found under an inherited ${setting}" "${FOUND}" .
  expect_line "every file gets read under an inherited ${setting}" "text character check failed, 1 finding(s) across 2 files."
  printf 'plain text\n' > "${CASE}/a.md"
  expect "a clean tree passes under an inherited ${setting}" "${CLEAN}" .
done

fresh en-dash
printf 'pages 12%s15\n' "${EN_DASH}" > "${CASE}/range.md"
expect 'an en-dash between digits passes' "${CLEAN}" .
for text in "a ${EN_DASH} b" "${EN_DASH}5" "5${EN_DASH}" "5${EN_DASH}x" "x${EN_DASH}5"; do
  printf '%s\n' "${text}" > "${CASE}/connector.md"
  expect "the en-dash in '${text}' is reported" "${FOUND}" .
  expect_line "the en-dash in '${text}' is named" '  ./connector.md:1: en-dash outside a number range; use a comma and a conjunction'
done

fresh bom
printf '%splain\n' "${BOM}" > "${CASE}/lead.md"
expect 'a leading byte-order mark passes' "${CLEAN}" .
printf 'plain\nmid%sfile\n' "${BOM}" > "${CASE}/stray.md"
expect 'a stray byte-order mark is reported' "${FOUND}" .
expect_line 'a stray byte-order mark is named' '  ./stray.md:2: stray byte-order mark inside the file'
rm -- "${CASE}/stray.md"
printf 'plain\n%sline two\n' "${BOM}" > "${CASE}/second.md"
expect 'a byte-order mark opening the second line is reported' "${FOUND}" .
expect_line 'a byte-order mark opening the second line is named' '  ./second.md:2: stray byte-order mark inside the file'
rm -- "${CASE}/second.md"
printf '%s%splain\n' "${BOM}" "${BOM}" > "${CASE}/double.md"
expect 'a second leading byte-order mark is reported' "${FOUND}" .
expect_line 'a second leading byte-order mark is named' '  ./double.md:1: stray byte-order mark inside the file'

for pair in 'UTF-16 LE:\xFF\xFEa\x00\n\x00' 'UTF-16 BE:\xFE\xFF\x00a\x00\n' 'BOM-less UTF-16:a\x00b\x00\n\x00' \
  'Windows-1252:caf\xE9\n' 'a truncated sequence:one \xE2\x80 two\n' 'a NUL:one\x00two\n'; do
  fresh "encoding-${pair%%:*}"
  printf "${pair#*:}" > "${CASE}/a.md"
  expect "${pair%%:*} is reported" "${FOUND}" .
  expect_line "${pair%%:*} is named" "  ./a.md:1: ${NOT_UTF8_REASON}"
done

fresh locale
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_locale%%=() { echo ANSI_X3.4-1968; }')
expect 'a missing UTF-8 locale is refused' "${BROKEN}" .
expect_line 'a missing UTF-8 locale is named' 'text character check needs the C.UTF-8 locale, which it uses to find text that is not UTF-8.'

fresh filters
mkdir -p "${CASE}/node_modules" "${CASE}/web/cypress/videos" "${CASE}/docs"
mkdir -p "${CASE}/docs/old.backup-1" "${CASE}/cypress/screenshots"
for file in node_modules/a.md web/cypress/videos/a.md cypress/screenshots/a.md docs/a.png docs/notes.backup-1.md docs/old.backup-1/a.md; do
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/${file}"
done
expect 'skipped directories and other extensions pass' "${CLEAN}" .
printf 'plain\n' > "${CASE}/cypress/spec.md"
expect 'a bare cypress root still skips its screenshots' "${CLEAN}" cypress
expect_line 'a bare cypress root still reads its own files' 'text characters ok: 1 files scanned, no banned characters'
for file in Makefile Dockerfile docs/a.go; do
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/${file}"
  expect "${file} is scanned" "${FOUND}" .
  rm -- "${CASE}/${file}"
done

fresh roots
mkdir -p "${CASE}/dist" "${CASE}/real" "${CASE}/-name"
printf 'one %s two\n' "${EM_DASH}" | tee "${CASE}/dist/a.md" "${CASE}/real/a.md" "${CASE}/go.sum" "${CASE}/-name/a.md" > /dev/null
ln -s real "${CASE}/link"
expect 'a file named directly gets scanned whatever its extension' "${FOUND}" go.sum
expect_line 'a file named directly is reported' "  ./go.sum:1: ${BANNED_REASON}"
expect 'a root named like a skipped directory gets scanned' "${FOUND}" dist
expect_line 'a root named like a skipped directory is reported' "  ./dist/a.md:1: ${BANNED_REASON}"
expect 'a symlinked root gets followed' "${FOUND}" link
expect_line 'a symlinked root is reported' "  ./link/a.md:1: ${BANNED_REASON}"
expect 'a root starting with a dash reads as a path' "${FOUND}" -name
expect_line 'a root starting with a dash is reported' "  ./-name/a.md:1: ${BANNED_REASON}"
newline_name=$'line\nbreak.md'
if printf 'one %s two\n' "${EM_DASH}" 2>/dev/null > "${CASE}/real/${newline_name}"; then
  expect 'a control character in a file name is reported' "${FOUND}" real
  expect_line 'a control character in a file name prints escaped' "  \$'./real/line\\nbreak.md':1: ${BANNED_REASON}"
else
  printf 'note: this filesystem refuses a newline in a name; the escaped-name case is skipped\n' >&2
fi

fresh links
mkdir -- "${CASE}/tree" "${CASE}/outside"
printf 'one %s two\n' "${EM_DASH}" | tee "${CASE}/tree/notes.bin" "${CASE}/outside/a.md" > /dev/null
ln -s notes.bin "${CASE}/tree/link.go"
expect 'a link inside the tree to a file inside it gets scanned' "${FOUND}" tree
expect_line 'a link inside the tree is reported under its own name' "  ./tree/link.go:1: ${BANNED_REASON}"
expect 'a link inside a root spelled with a leading // gets scanned' "${FOUND}" "/${CASE}/tree"
# The caller's TMPDIR can hold a control character, and a name holding one
# prints in its %q form.
shown_link="/${CASE}/tree/link.go"
if [[ "${shown_link}" == *[[:cntrl:]]* ]]; then
  printf -v shown_link '%q' "${shown_link}"
fi
expect_line 'a link inside a root spelled with a leading // is reported' "  ${shown_link}:1: ${BANNED_REASON}"
tree_case="${CASE}"
CASE="/${tree_case}/tree"
expect 'a link found from a working directory spelled with a leading // gets scanned' "${FOUND}" .
expect_line 'a link found from a working directory spelled with a leading // is reported' "  ./link.go:1: ${BANNED_REASON}"
CASE="${tree_case}"
ln -s ../outside/a.md "${CASE}/tree/out.md"
expect 'a link leading outside the tree fails the run' "${BROKEN}" tree
expect_line 'a link leading outside the tree is named' './tree/out.md leads outside ./tree'
rm -- "${CASE}/tree/out.md"
ln -s missing.md "${CASE}/tree/gone.md"
expect 'a dangling link fails the run' "${BROKEN}" tree
expect_line 'a dangling link is named' './tree/gone.md is a link that dangles or leads to something other than a file'

fresh inside-cypress
mkdir -p "${CASE}/cypress/videos" "${CASE}/cypress/screenshots"
printf 'one %s two\n' "${EM_DASH}" | tee "${CASE}/cypress/videos/a.md" "${CASE}/cypress/screenshots/a.md" > /dev/null
printf 'plain\n' > "${CASE}/cypress/a.md"
ln -s cypress "${CASE}/l[1]"
for spelling in 'l[1]' 'l[1]/'; do
  expect "the cypress root ${spelling} skips its videos and screenshots" "${CLEAN}" "${spelling}"
  expect_line "the cypress root ${spelling} still reads its own files" 'text characters ok: 1 files scanned, no banned characters'
done
CASE="${CASE}/cypress"
expect 'a scan run from inside a cypress directory skips its videos and screenshots' "${CLEAN}" .
expect_line 'a scan run from inside a cypress directory still reads its own files' 'text characters ok: 1 files scanned, no banned characters'

fresh two-matches
printf 'one %s two\nplain\nthree %s four\n' "${EM_DASH}" "${EM_DASH}" > "${CASE}/a.md"
expect 'two matching lines are reported' "${FOUND}" .
expect_line 'the first matching line is named' "  ./a.md:1: ${BANNED_REASON}"
expect_line 'the second matching line is named' "  ./a.md:3: ${BANNED_REASON}"
expect_line 'both matches are counted' 'text character check failed, 2 finding(s) across 1 files.'

fresh special-roots
# A Windows mount cannot hold a FIFO, so that case runs only where one exists.
LIMIT=(timeout 10)
if mkfifo "${CASE}/pipe.md" 2>/dev/null; then
  expect 'a FIFO named directly is refused' "${BROKEN}" pipe.md
  expect_line 'a FIFO named directly is named' './pipe.md is not a regular file'
else
  printf 'note: this filesystem cannot hold a FIFO; the FIFO root case is skipped\n' >&2
fi
expect 'a device named directly is refused' "${BROKEN}" /dev/null
expect_line 'a device named directly is named' '/dev/null is not a regular file'
LIMIT=()
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_printf%%=() { if [ "$1" = "%s\\0" ]; then return 1; fi; builtin printf "$@"; }')
expect 'a file list that cannot be written fails the run' "${BROKEN}" a.md
expect_line 'a file list that cannot be written is named' 'could not record ./a.md for scanning'

fresh link-edges
# A Windows mount folds case and refuses a newline in a name, so each case
# runs only where the filesystem can hold its fixture.
mkdir -- "${CASE}/tree"
target_name=$'notes\n'
if printf 'one %s two\n' "${EM_DASH}" 2>/dev/null > "${CASE}/tree/${target_name}"; then
  ln -s "${target_name}" "${CASE}/tree/link.go"
  expect 'a link to a file whose name ends in a newline gets scanned' "${FOUND}" tree
  expect_line 'a link to a file whose name ends in a newline is reported' "  ./tree/link.go:1: ${BANNED_REASON}"
  rm -- "${CASE}/tree/${target_name}" "${CASE}/tree/link.go"
else
  printf 'note: this filesystem refuses a newline in a name; the newline link case is skipped\n' >&2
fi
if mkdir -- "${CASE}/Tree" 2>/dev/null; then
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/Tree/a.md"
  ln -s ../Tree/a.md "${CASE}/tree/out.md"
  SIMULATE=(BASHOPTS=nocasematch)
  expect 'a link to a sibling spelled in another case fails under an inherited nocasematch' "${BROKEN}" tree
  expect_line 'a link to a sibling spelled in another case is named' './tree/out.md leads outside ./tree'
else
  printf 'note: this filesystem folds case; the nocasematch link case is skipped\n' >&2
fi

fresh missing-name
SIMULATE=()
expect 'a missing path with a control character is refused' "${BROKEN}" $'gone\nname'
expect_line 'a missing path prints escaped' "path does not exist: \$'gone\\nname'"

fresh long-match
{ printf 'start '; head -c 100000 /dev/zero | tr '\0' 'x'; printf ' %s end\n' "${EM_DASH}"; } > "${CASE}/a.md"
expect 'a 100 KB matching line is reported' "${FOUND}" .
expect_line 'a 100 KB matching line is named' "  ./a.md:1: ${BANNED_REASON}"
expect_line 'a 100 KB matching line counts once' 'text character check failed, 1 finding(s) across 1 files.'

fresh cleanup-failure
printf 'plain\n' > "${CASE}/a.md"
mkdir -p -- "${CASE}/tmp"
SIMULATE=('BASH_FUNC_rm%%=() { return 1; }' TMPDIR="${CASE}/tmp")
expect 'a scratch directory that cannot be removed fails the run' "${BROKEN}" .
if grep -q '^could not remove the scratch directory ' "${OUT}" && ! grep -q '^text characters ok' "${OUT}"; then
  passed=$((passed + 1))
else
  fail 'a failed removal is named and no success gets announced'
fi
# A run killed mid-scan leaves through the EXIT trap, which still removes the
# scratch directory and names a removal that fails. Bash re-raises the signal
# after the trap, so the run keeps the signal status either way.
rm -rf -- "${CASE}/tmp"
mkdir -- "${CASE}/tmp"
killed='BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; kill -TERM "$$"; }'
# A relative TMPDIR keeps the scratch path free of control characters the
# caller's TMPDIR might hold, so the checker prints it unescaped.
SIMULATE=("${killed}" TMPDIR=tmp)
expect 'a run killed mid-scan keeps the signal status' 143 .
if left="$(ls -A -- "${CASE}/tmp")" && [ -z "${left}" ]; then
  passed=$((passed + 1))
else
  fail 'a run killed mid-scan removes its scratch directory'
fi
# The removal stand-in records the path it was handed, so the expected name
# comes from the checker itself rather than from a listing.
SIMULATE=("${killed}" "RM_SEEN=${CASE}/rm-seen" 'BASH_FUNC_rm%%=() { printf "%s" "${@: -1}" > "${RM_SEEN}"; return 1; }' TMPDIR=tmp)
expect 'a failed removal after a run gets killed keeps the signal status' 143 .
expect_line 'a failed removal after a run gets killed is named' "could not remove the scratch directory $(cat -- "${CASE}/rm-seen")"

# Every selected extension and named file gets scanned, and every skipped
# directory gets pruned. The lists here state the rule independently of the
# checker's own, so dropping an entry from either side fails a case.
fresh selection
for name in a.md a.mdx a.txt a.astro a.ts a.tsx a.js a.jsx a.json a.yml a.yaml a.py a.rs a.go a.java a.cs a.sh \
  a.ps1 a.sql a.toml a.xml a.csproj a.props a.targets a.html a.css Makefile Dockerfile Containerfile Jenkinsfile \
  go.mod go.work CODEOWNERS .gitattributes .gitignore .dockerignore .editorconfig .env.example; do
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/${name}"
  expect "${name} is scanned" "${FOUND}" .
  expect_line "${name} is reported" "  ./${name}:1: ${BANNED_REASON}"
  rm -- "${CASE}/${name}"
done
printf 'plain\n' > "${CASE}/kept.md"
for dir in node_modules vendor target dist .git .astro mutants.out bin obj __pycache__ .venv carousels StrykerOutput \
  TestResults coverage pit-reports playwright-report .nyc_output htmlcov reports .idea .vscode; do
  mkdir -p -- "${CASE}/sub/${dir}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/sub/${dir}/a.md"
  expect "${dir} is skipped" "${CLEAN}" .
  expect_line "${dir} is skipped while the rest gets read" 'text characters ok: 1 files scanned, no banned characters'
  rm -rf -- "${CASE}/sub"
done

# Every root gets scanned and counted, in either order, and a root that fails
# leaves the roots after it scanned.
fresh multiple-roots
mkdir -- "${CASE}/clean" "${CASE}/dirty"
printf 'plain\n' > "${CASE}/clean/a.md"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/dirty/a.md"
for order in 'clean dirty' 'dirty clean'; do
  read -r -a roots <<< "${order}"
  expect "roots read in the order ${order} report the finding" "${FOUND}" "${roots[@]}"
  expect_line "roots read in the order ${order} are named" "  ./dirty/a.md:1: ${BANNED_REASON}"
  expect_line "roots read in the order ${order} are counted together" 'text character check failed, 1 finding(s) across 2 files.'
done
expect 'a failed root followed by a dirty one fails the run' "${BROKEN}" /dev/null dirty
expect_line 'the failed root is named' '/dev/null is not a regular file'
expect_line 'the root after a failed one still gets reported' "  ./dirty/a.md:1: ${BANNED_REASON}"
expect 'a missing root followed by a dirty one fails the run' "${BROKEN}" missing dirty
expect_line 'the missing root is named' 'path does not exist: missing'
expect_line 'the root after a missing one still gets reported' "  ./dirty/a.md:1: ${BANNED_REASON}"
expect 'two failed roots and a dirty one fail the run' "${BROKEN}" /dev/null missing dirty
expect_line 'the first of two failed roots is named' '/dev/null is not a regular file'
expect_line 'the second of two failed roots is named' 'path does not exist: missing'
expect_line 'the dirty root after two failed ones gets reported' "  ./dirty/a.md:1: ${BANNED_REASON}"
expect_line 'two failed roots are both counted' 'text character check could not read 2 path(s).'

fresh usage
expect 'no path is refused' "${BROKEN}"
expect 'a missing path is refused' "${BROKEN}" missing
expect_line 'a missing path is named' 'path does not exist: missing'

fresh grep-failure
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; return 2; }')
expect 'a failing grep fails the run' "${BROKEN}" .
expect_line 'a failing grep is named' 'grep failed with status 2 on ./a.md'
expect_line 'a file whose every search fails counts once' 'text character check could not read 1 path(s).'

# Only the first search of the run fails, so the summary must keep that file's
# failure while every later search and the next file succeed.
fresh one-search-fails
printf 'a %s b\n' "${EN_DASH}" | tee "${CASE}/a.md" "${CASE}/b.md" > /dev/null
SIMULATE=("GREP_MARK=${CASE}/failed-once" 'BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; [ -e "${GREP_MARK}" ] || { : > "${GREP_MARK}"; return 2; }; command grep "$@"; }')
expect 'one failed search among many fails the run' "${BROKEN}" .
for name in a b; do
  expect_line "the searches after a failed one still read ${name}.md" "  ./${name}.md:1: en-dash outside a number range; use a comma and a conjunction"
done
expect_line 'one failed search counts its file once and no other' 'text character check could not read 1 path(s).'

fresh other-grep
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_grep%%=() { if [ "$1" = --version ]; then echo "grep (BusyBox) 1.36.1"; return 0; fi; command grep "$@"; }')
expect 'a grep other than GNU grep is refused' "${BROKEN}" .
expect_line 'a grep other than GNU grep is named' 'text character check needs GNU grep, since other implementations can pass text they could not check.'

# A copy step that prints its output and then fails still fails the run.
for tool in sed tr; do
  fresh "failing-${tool}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("BASH_FUNC_${tool}%%=() { command ${tool} \"\$@\"; return 1; }")
  expect "a failing ${tool} fails the run" "${BROKEN}" .
  expect_line "a failing ${tool} names the file" 'could not read ./a.md'
done

# Scratch paths that cannot be opened fail with a reason, even under POSIX
# mode, where a failed exec redirection would otherwise end the script. A
# stand-in mktemp hands over a scratch directory, named through the
# environment, where a directory blocks each write and a write-only file
# blocks each read. A write-only file reads anyway as root or on a Windows
# mount, so the read cases run only where the mode holds.
probe="${WORK}/write-only-probe"
: > "${probe}"
chmod 200 -- "${probe}"
if cat -- "${probe}" 2>/dev/null; then
  write_only_holds=0
  printf 'note: write-only files read here; the failed-read cases are skipped\n' >&2
else
  write_only_holds=1
fi
for setting in POSIXLY_CORRECT=1 SHELLOPTS=posix; do
  for blocked in write-hits write-files read-hits read-files; do
    if [ "${blocked}" != "${blocked#read-}" ] && [ "${write_only_holds}" -eq 0 ]; then
      continue
    fi
    fresh "posix-${setting%%=*}-${blocked}"
    printf 'plain\n' > "${CASE}/a.md"
    mkdir -- "${CASE}/scratch"
    case "${blocked}" in
      write-*) mkdir -- "${CASE}/scratch/${blocked#write-}" ;;
      read-*) : > "${CASE}/scratch/${blocked#read-}"; chmod 200 -- "${CASE}/scratch/${blocked#read-}" ;;
    esac
    SIMULATE=("${setting}" "SCRATCH_STANDIN=${CASE}/scratch" 'BASH_FUNC_mktemp%%=() { printf "%s\n" "${SCRATCH_STANDIN}"; }')
    expect "a scratch path blocking a ${blocked} fails under ${setting}" "${BROKEN}" a.md
    case "${blocked}" in
      write-hits) expect_line "a blocked matches write is named under ${setting}" 'could not record the matches in ./a.md' ;;
      write-files) expect_line "a blocked file list write is named under ${setting}" 'could not record ./a.md for scanning' ;;
      read-hits) expect_line "a blocked matches read is named under ${setting}" 'could not read back the matches in ./a.md' ;;
      read-files) expect_line "a blocked file list read is named under ${setting}" 'could not read the file list under ./a.md' ;;
    esac
  done
done

# A scratch directory whose path starts with a dash still prints what the
# walk reported, rather than handing that path to sed as an option.
fresh dash-scratch
printf 'plain\n' > "${CASE}/a.md"
mkdir -- "${CASE}/-local"
SIMULATE=(TMPDIR=-local 'BASH_FUNC_find%%=() { echo "find: simulated walk error" >&2; command find "$@"; return 1; }')
expect 'a failed walk under a dash-led scratch path fails the run' "${BROKEN}" .
expect_line 'a failed walk under a dash-led scratch path is named' 'could not walk every path under .'
expect_line 'a failed walk under a dash-led scratch path prints what find reported' '  find: simulated walk error'

# Root ignores permissions, and a Windows mount ignores chmod, so these cases
# run only where a removed read permission actually holds.
fresh unreadable
printf 'plain\n' > "${CASE}/a.md"
mkdir -- "${CASE}/locked"
chmod 000 -- "${CASE}/a.md" "${CASE}/locked"
if [ ! -r "${CASE}/a.md" ] && [ ! -r "${CASE}/locked" ]; then
  expect 'an unreadable file fails the run' "${BROKEN}" a.md
  expect_line 'an unreadable file is named' 'could not read ./a.md'
  rm -f -- "${CASE}/a.md"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/b.md"
  expect 'an unreadable directory fails the run' "${BROKEN}" .
  expect_line 'an unreadable directory is named' 'could not walk every path under .'
  expect_line 'what the same walk reached still gets reported' "  ./b.md:1: ${BANNED_REASON}"
else
  printf 'note: read permissions do not hold here; the unreadable cases are skipped\n' >&2
fi

if [ "${failed}" -ne 0 ]; then
  printf '%s of %s text character tests failed\n' "${failed}" "$((failed + passed))" >&2
  exit 1
fi
printf 'text character tests ok: %s passed\n' "${passed}"
