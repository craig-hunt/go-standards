#!/usr/bin/env bash
#
# Behavior tests for check-text-characters.sh. Every fixture gets built here
# from printf escapes, so this file stays ASCII and passes the scan it tests.
#
# Failures inside the checker get simulated with exported bash functions, which
# the checker's own bash picks up and runs ahead of the real command. Nothing
# in a temporary directory has to execute, so a noexec /tmp changes nothing.
#
# Usage: check-text-characters.test.sh
# Every fixture command runs under errexit, so a failed mkdir, printf or
# mkfifo stops the suite instead of letting a test pass on a fixture that
# never existed. Checker runs sit inside an if, where errexit does not apply.
set -Eeuo pipefail
# The output file gets rewritten for every case, which an inherited noclobber
# would refuse.
set +C
trap 'printf "fixture setup failed at line %s\n" "${LINENO}" >&2' ERR
export LC_ALL=C
# An exported CDPATH makes cd print the directory it chose, which would land in
# the path captured below.
unset CDPATH
# The runner drops POSIX mode for the same reason the check does: a failed
# exec redirection would otherwise end the suite with no diagnostic.
set +o posix

CHECK="$(cd -- "$(dirname -- "$0")" && pwd)/check-text-characters.sh"
readonly CHECK
readonly EM_DASH=$'\xE2\x80\x94'
readonly EN_DASH=$'\xE2\x80\x93'
readonly BOM=$'\xEF\xBB\xBF'
readonly ELLIPSIS=$'\xE2\x80\xA6'
readonly FOUND=1
readonly CLEAN=0
readonly BROKEN=2
# The checker never answers this, so it marks a case directory the harness
# could not enter, which must stop the suite rather than read as a result.
readonly NO_CASE=125
# The harness itself runs under C, which would hide a checker that inherited
# the caller's locale instead of pinning its own. Cases that matter run again
# under a UTF-8 locale, where the byte patterns would otherwise match nothing.
UTF8_LOCALE="$( (locale -a 2>/dev/null || true) | grep -iE '^[a-z_]*\.utf-?8$' | head -n 1 || true)"
readonly UTF8_LOCALE
if [ -z "${UTF8_LOCALE}" ]; then
  printf 'note: no UTF-8 locale is installed; the locale cases are skipped\n' >&2
fi

# GNU mktemp answers with a relative path when TMPDIR is relative, and every
# checker run starts inside a case directory, where that path would point
# somewhere else. TMPDIR and the scratch directory both resolve to absolute
# paths before anything changes directory.
if [ -n "${TMPDIR:-}" ]; then
  TMPDIR="$(cd -P -- "${TMPDIR}" && pwd -P)"
  export TMPDIR
fi
if ! CREATED="$(mktemp -d)" || [ -z "${CREATED}" ]; then
  echo 'could not create a scratch directory' >&2
  exit 2
fi
readonly CREATED
# Cleanup holds the path exactly as mktemp answered it and gets registered
# before anything else can fail. This shell never changes directory itself,
# since every checker run happens in a subshell, so that path stays valid.
# The trap runs under errexit, so a chmod that fails must not end it before
# the removal, and a removal that fails must fail the run.
cleanup() {
  local status=$?
  chmod -R u+rwx -- "${CREATED}" 2>/dev/null || true
  if ! rm -rf -- "${CREATED}"; then
    printf 'could not remove the test directory %s\n' "${CREATED}" >&2
    exit 2
  fi
  exit "${status}"
}
trap cleanup EXIT
WORK="$(cd -P -- "${CREATED}" && pwd -P)"
readonly WORK
readonly OUT="${WORK}/out"

passed=0
failed=0
# Extra environment for the next run of the checker, such as an exported
# function standing in for a command that should fail.
SIMULATE=()
# A case that could hang sets a limit, so a regression fails that case by
# name instead of stalling the suite. timeout answers 124 when it fires.
LIMIT=()

# Asserts that a directory holds nothing, and fails rather than passes when
# the directory cannot be listed at all.
expect_empty() {
  local label="$1" dir="$2" listing
  if ! listing="$(find "${dir}" -mindepth 1 -print -quit)"; then
    : > "${OUT}"
    fail "${label}: could not list ${dir}"
  elif [ -n "${listing}" ]; then
    : > "${OUT}"
    fail "${label}: ${dir} still holds ${listing}"
  else
    passed=$((passed + 1))
  fi
}

# Asserts that some line of the last run's output starts with the given text,
# for diagnostics that end in a path the test cannot predict.
expect_line_prefix() {
  local label="$1" prefix="$2" line
  while IFS= read -r line; do
    if [ "${line#"${prefix}"}" != "${line}" ]; then
      passed=$((passed + 1))
      return
    fi
  done < "${OUT}"
  fail "${label}: no line starting with '${prefix}'"
}

fail() {
  failed=$((failed + 1))
  printf 'FAIL %s\n' "$1" >&2
  sed 's/^/    /' "${OUT}" >&2
}

# Runs the check in the current case directory and compares its exit status.
# Arguments after the label and the expected status go to the check unchanged.
expect() {
  local label="$1" want="$2" got
  shift 2
  local log
  # Opened here, under errexit, so an output file that cannot be written stops
  # the suite instead of failing the run below and reading as status 1. The
  # checker reads nothing from standard input, so it gets /dev/null, and a
  # shim that reads it by mistake ends at once instead of waiting on a
  # terminal.
  exec {log}> "${OUT}"
  if (cd -- "${CASE}" || exit "${NO_CASE}"; "${LIMIT[@]}" env "${SIMULATE[@]}" bash "${CHECK}" "$@") < /dev/null >&"${log}" 2>&1; then
    got=0
  else
    got=$?
  fi
  exec {log}>&-
  SIMULATE=()
  LIMIT=()
  if [ "${got}" -eq "${NO_CASE}" ]; then
    printf 'could not enter %s for %s\n' "${CASE}" "${label}" >&2
    exit 2
  fi
  if [ "${got}" -eq "${want}" ]; then
    passed=$((passed + 1))
  else
    fail "${label}: wanted exit ${want}, got ${got}"
  fi
}

# Asserts that the last run printed a line holding the given text exactly.
expect_line() {
  local label="$1" text="$2"
  if grep -qxF -- "${text}" "${OUT}"; then
    passed=$((passed + 1))
  else
    fail "${label}: no line reading '${text}'"
  fi
}

fresh() {
  CASE="${WORK}/case-$1"
  mkdir -p "${CASE}"
}

fresh clean
printf 'plain text, nothing banned\n' > "${CASE}/a.md"
expect 'clean tree passes' "${CLEAN}" .

# Every alternative in the banned pattern gets a case of its own, so dropping
# any one of them from the pattern fails a named test.
for banned in \
  'em-dash:\xE2\x80\x94' \
  'zero-width space:\xE2\x80\x8B' \
  'zero-width non-joiner:\xE2\x80\x8C' \
  'zero-width joiner:\xE2\x80\x8D' \
  'word joiner:\xE2\x81\xA0' \
  'nonbreaking space:\xC2\xA0' \
  'narrow nonbreaking space:\xE2\x80\xAF' \
  'thin space:\xE2\x80\x89' \
  'soft hyphen:\xC2\xAD' \
  'combining grapheme joiner:\xCD\x8F' \
  'left single quote:\xE2\x80\x98' \
  'right single quote:\xE2\x80\x99' \
  'left double quote:\xE2\x80\x9C' \
  'right double quote:\xE2\x80\x9D' \
  'ellipsis:\xE2\x80\xA6'; do
  name="${banned%%:*}"
  fresh "char-${name// /-}"
  printf "one ${banned#*:} two\n" > "${CASE}/a.md"
  expect "${name} is reported" "${FOUND}" .
  if [ -n "${UTF8_LOCALE}" ]; then
    SIMULATE=("LC_ALL=${UTF8_LOCALE}" "LANG=${UTF8_LOCALE}")
    expect "${name} is reported under ${UTF8_LOCALE}" "${FOUND}" .
  fi
done

if [ -n "${UTF8_LOCALE}" ]; then
  fresh locale-range
  printf 'from 2026%s2027\none %s two\n' "${EN_DASH}" "${EN_DASH}" > "${CASE}/a.md"
  SIMULATE=("LC_ALL=${UTF8_LOCALE}" "LANG=${UTF8_LOCALE}")
  expect "an en-dash between words is reported under ${UTF8_LOCALE}" "${FOUND}" .
  expect_line "only the connector en-dash is reported under ${UTF8_LOCALE}" 'text character check failed, 1 finding(s) across 1 files.'
  expect_line "the connector en-dash is named under ${UTF8_LOCALE}" '  ./a.md:2: en-dash outside a number range; use a comma and a conjunction'
fi

fresh range
printf 'from 2026%s2027\n' "${EN_DASH}" > "${CASE}/a.md"
expect 'en-dash between digits passes' "${CLEAN}" .

fresh connector
printf 'one %s two\n' "${EN_DASH}" > "${CASE}/a.md"
expect 'en-dash between words is reported' "${FOUND}" .

# Each side of the en-dash exemption gets a digit on one side only, so
# dropping either alternative from the pattern fails a named test.
for shape in 'start of a line:%s two' 'start of a line before a digit:%s5' \
  'digit then a word:5%s a' 'word then a digit:a %s5' \
  'end of a line after a digit:5%s' 'end of a line after a word:a%s'; do
  fresh "en-${shape%%:*}"
  printf "${shape#*:}\n" "${EN_DASH}" > "${CASE}/a.md"
  expect "en-dash at the ${shape%%:*} is reported" "${FOUND}" .
done

fresh leading-bom
printf '%splain\n' "${BOM}" > "${CASE}/a.cs"
expect 'leading byte-order mark passes' "${CLEAN}" .

# The exemption covers one byte-order mark at the very start of the file and
# nothing else, so one opening a later line, or a second one straight after
# the first, still reports.
fresh second-line-bom
printf 'plain\n%splain\n' "${BOM}" > "${CASE}/a.cs"
expect 'a byte-order mark opening a later line is reported' "${FOUND}" .
expect_line 'the later-line mark names its line' '  ./a.cs:2: stray byte-order mark inside the file'

fresh double-bom
printf '%s%splain\n' "${BOM}" "${BOM}" > "${CASE}/a.cs"
expect 'a second leading byte-order mark is reported' "${FOUND}" .
expect_line 'the second leading mark names its line' '  ./a.cs:1: stray byte-order mark inside the file'

# The leading mark gets stripped with portable tools, so the exemption holds
# under BusyBox as well as GNU coreutils.
if command -v busybox > /dev/null 2>&1; then
  fresh busybox-bom
  printf '%splain\n' "${BOM}" > "${CASE}/a.cs"
  SIMULATE=('BASH_FUNC_head%%=() { busybox head "$@"; }' 'BASH_FUNC_od%%=() { busybox od "$@"; }' 'BASH_FUNC_tail%%=() { busybox tail "$@"; }' 'BASH_FUNC_cat%%=() { busybox cat "$@"; }' 'BASH_FUNC_wc%%=() { busybox wc "$@"; }')
  expect 'a leading byte-order mark passes under BusyBox tools' "${CLEAN}" .
  printf 'plain\nmid%sline\n' "${BOM}" > "${CASE}/a.cs"
  SIMULATE=('BASH_FUNC_head%%=() { busybox head "$@"; }' 'BASH_FUNC_od%%=() { busybox od "$@"; }' 'BASH_FUNC_tail%%=() { busybox tail "$@"; }' 'BASH_FUNC_cat%%=() { busybox cat "$@"; }' 'BASH_FUNC_wc%%=() { busybox wc "$@"; }')
  expect 'an embedded byte-order mark is reported under BusyBox tools' "${FOUND}" .
else
  printf 'note: busybox is not installed; the BusyBox cases are skipped\n' >&2
fi

fresh embedded-bom
printf 'plain\nmid%sline\n' "${BOM}" > "${CASE}/a.cs"
expect 'embedded byte-order mark is reported' "${FOUND}" .

fresh diagnostics
mkdir -p "${CASE}/docs"
printf 'plain\nplain\none %s two\nplain\nwait%s\n' "${EM_DASH}" "${ELLIPSIS}" > "${CASE}/docs/a.md"
expect 'two findings fail the run' "${FOUND}" docs
expect_line 'the first finding names its file and line' '  ./docs/a.md:3: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
expect_line 'the second finding names its file and line' '  ./docs/a.md:5: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
expect_line 'the summary counts both findings' 'text character check failed, 2 finding(s) across 1 files.'

fresh multiple-roots
mkdir -p "${CASE}/clean" "${CASE}/dirty"
printf 'plain\n' > "${CASE}/clean/a.md"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/dirty/b.md"
expect 'a finding in a later root fails the run' "${FOUND}" clean dirty
expect_line 'the later root finding is named' '  ./dirty/b.md:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
expect_line 'both roots are counted' 'text character check failed, 1 finding(s) across 2 files.'
expect 'a finding in an earlier root survives a clean later root' "${FOUND}" dirty clean
expect_line 'the earlier root finding is named' '  ./dirty/b.md:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
expect_line 'both roots are counted in either order' 'text character check failed, 1 finding(s) across 2 files.'
mkdir -p "${CASE}/bad"
ln -s missing.bin "${CASE}/bad/link.go"
expect 'a read failure in an earlier root survives a clean later root' "${BROKEN}" bad clean
expect_line 'the earlier read failure is named' 'could not read ./bad/link.go'
expect 'a read failure in an earlier root does not stop the later root' "${BROKEN}" bad dirty
expect_line 'the earlier read failure is named beside a later finding' 'could not read ./bad/link.go'
expect_line 'the later root is still scanned after a read failure' '  ./dirty/b.md:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'
ln -s "${CASE}/dirty/b.md" "${WORK}/outside-root.md"
expect 'a file root after a directory root still opens wherever it leads' "${FOUND}" clean "${WORK}/outside-root.md"
expect_line 'the file root after a directory is counted' 'text character check failed, 1 finding(s) across 2 files.'

fresh substring
mkdir -p "${CASE}/tests"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/tests/TestResultsParser.cs"
expect 'a skip name inside a file name does not skip it' "${FOUND}" .
mkdir -p "${CASE}/TestResultsParser"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/TestResultsParser/a.cs"
expect 'a skip name inside a directory name does not skip it' "${FOUND}" .
expect_line 'a file under a directory named like a skip name is reported' '  ./TestResultsParser/a.cs:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

# Every skipped directory gets a case of its own, holding a file the scan
# would otherwise select, so dropping a name from the list fails a test.
for skipped in node_modules vendor target dist .git .astro mutants.out bin obj \
  __pycache__ .venv carousels StrykerOutput TestResults coverage pit-reports \
  playwright-report .nyc_output htmlcov reports .idea .vscode; do
  fresh "skip-${skipped}"
  mkdir -p "${CASE}/${skipped}/x"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/${skipped}/x/a.go"
  printf 'plain\n' > "${CASE}/a.md"
  expect "${skipped} is skipped" "${CLEAN}" .
  expect_line "the rest of the tree is scanned beside ${skipped}" 'text characters ok: 1 files scanned, no banned characters'
done

fresh backup-file
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.backup-1.md"
expect 'a backup file is skipped' "${CLEAN}" .

fresh backup-dir
mkdir -p "${CASE}/old.backup-2"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/old.backup-2/a.md"
expect 'a backup directory is skipped' "${CLEAN}" .

fresh cypress
mkdir -p "${CASE}/cypress/videos" "${CASE}/cypress/screenshots"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/cypress/videos/a.json"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/cypress/screenshots/a.json"
printf 'plain\n' > "${CASE}/cypress/a.json"
for root in . cypress ./cypress cypress/. cypress/; do
  expect "cypress output is skipped with a ${root} root" "${CLEAN}" "${root}"
  expect_line "the cypress sources are scanned with a ${root} root" 'text characters ok: 1 files scanned, no banned characters'
done
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/cypress/spec.ts"
expect 'a bare cypress root still scans its sources' "${FOUND}" cypress

# Run from inside the cypress directory, . and .. name it without a cypress
# component in any path find prints.
fresh cypress-inside
mkdir -p "${CASE}/cypress/videos" "${CASE}/cypress/screenshots" "${CASE}/cypress/e2e"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/cypress/videos/a.json"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/cypress/screenshots/a.json"
printf 'plain\n' > "${CASE}/cypress/e2e/spec.ts"
outer="${CASE}"
CASE="${outer}/cypress"
expect 'cypress output is skipped when . is the cypress directory' "${CLEAN}" .
expect_line 'the cypress sources are scanned from inside' 'text characters ok: 1 files scanned, no banned characters'
CASE="${outer}/cypress/e2e"
expect 'cypress output is skipped when .. is the cypress directory' "${CLEAN}" ..
expect_line 'the cypress sources are scanned from below' 'text characters ok: 1 files scanned, no banned characters'
CASE="${outer}"
expect 'cypress output is skipped with an absolute cypress root' "${CLEAN}" "${outer}/cypress"
expect_line 'the cypress sources are scanned with an absolute root' 'text characters ok: 1 files scanned, no banned characters'

# The root's spelling goes into a find pattern, so a bracket in it must match
# itself rather than act as a character class.
# A symlink with another name that leads to a cypress directory gets followed
# into it, so its generated output gets pruned too.
fresh cypress-symlink
mkdir -p "${CASE}/project/cypress/videos" "${CASE}/project/cypress/screenshots"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/project/cypress/videos/a.json"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/project/cypress/screenshots/a.json"
ln -s project/cypress "${CASE}/e2e-link"
expect 'a symlinked cypress root with another name prunes its output' "${CLEAN}" e2e-link
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/project/cypress/spec.ts"
expect 'a symlinked cypress root still scans its sources' "${FOUND}" e2e-link

# A name that ends in a newline must not read as the name without it.
fresh cypress-newline
mkdir -p "${CASE}/cypress"$'\n'"/videos"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/cypress"$'\n'"/videos/a.json"
expect 'a directory named cypress plus a newline is not treated as cypress' "${FOUND}" "cypress"$'\n'

fresh cypress-glob
mkdir -p "${CASE}/a[1]/cypress/videos" "${CASE}/a[1]/cypress/e2e" "${CASE}/a1/cypress/videos"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a[1]/cypress/videos/a.json"
expect 'a cypress root spelled with a bracket still prunes its output' "${CLEAN}" 'a[1]/cypress/e2e/..'

fresh editor
mkdir -p "${CASE}/.vscode" "${CASE}/.idea"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/.vscode/settings.json"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/.idea/workspace.xml"
expect 'ignored editor settings are skipped' "${CLEAN}" .

# Every selected extension gets a fixture of its own, so dropping one from the
# list fails a named test.
for extension in md mdx txt astro ts tsx js jsx json yml yaml py rs go java cs sh ps1 sql toml xml csproj props targets html css; do
  fresh "ext-${extension}"
  printf '// one %s two\n' "${EM_DASH}" > "${CASE}/a.${extension}"
  expect ".${extension} files are scanned" "${FOUND}" .
done

fresh unselected
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.bin"
expect 'an unselected extension is left alone' "${CLEAN}" .
expect 'an unselected extension named as a root is scanned' "${FOUND}" a.bin
expect_line 'the named root is reported' '  ./a.bin:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

for named in Makefile Dockerfile Containerfile Jenkinsfile go.mod go.work CODEOWNERS \
  .gitattributes .gitignore .dockerignore .editorconfig .env.example \
  Directory.Build.props Directory.Build.targets; do
  fresh "named-${named}"
  printf '# one %s two\n' "${EM_DASH}" > "${CASE}/${named}"
  expect "${named} is scanned" "${FOUND}" .
done

fresh no-final-newline
printf 'one %s two' "${EM_DASH}" > "${CASE}/a.md"
expect 'a file without a final newline is scanned' "${FOUND}" .
printf '%splain' "${BOM}" > "${CASE}/a.md"
expect 'a marked file without a final newline passes' "${CLEAN}" .

fresh newline
mkdir -p "${CASE}/odd"$'\n'"bin"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/odd"$'\n'"bin/a.md"
expect 'a newline in a directory name keeps the file' "${FOUND}" .
expect_line 'a newline in a name prints escaped on one line' "  \$'./odd\\nbin/a.md':1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character"

fresh dash
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/-notes.md"
expect 'a root with a leading dash is scanned' "${FOUND}" -notes.md

fresh dash-clean
printf 'plain\n' > "${CASE}/-name.md"
expect 'a clean root with a leading dash passes' "${CLEAN}" -name.md

for operator in '!' '(' ')'; do
  fresh "operator-$(printf '%d' "'${operator}")"
  printf 'plain\n' > "${CASE}/outside.md"
  mkdir -p "${CASE}/${operator}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/${operator}/a.md"
  expect "a directory root named ${operator} is scanned" "${FOUND}" "${operator}"
  expect_line "a directory root named ${operator} scans only itself" 'text character check failed, 1 finding(s) across 1 files.'
done

fresh symlink-dir
mkdir -p "${CASE}/real"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/real/a.md"
ln -s real "${CASE}/link"
expect 'a symlinked directory root is followed' "${FOUND}" link

fresh symlink-file
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/real.md"
ln -s real.md "${CASE}/link.md"
expect 'a symlinked file root is followed' "${FOUND}" link.md

fresh parent
mkdir -p "${CASE}/bin/repo"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/bin/repo/a.md"
expect 'a skip name above the root does not skip the root' "${FOUND}" "${CASE}/bin/repo"

fresh root-named
mkdir -p "${CASE}/dist"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/dist/a.md"
expect 'a root carrying a skip name is scanned' "${FOUND}" dist

# Some filesystems, a Windows mount under WSL among them, cannot hold a FIFO.
# The case runs wherever one can be made and reports a skip elsewhere.
fresh fifo
if mkfifo -- "${CASE}/pipe" 2>/dev/null; then
  expect 'a FIFO root fails the run' "${BROKEN}" pipe

  # A file swapped for a FIFO after the walk listed it must fail the run, not
  # leave the scan waiting for a writer that never comes, whatever the FIFO's
  # mode. The shim shortens the checker's limit, and the harness limit fails
  # the case by name if the checker hangs regardless.
  for mode in 644 444; do
    fresh "fifo-swap-${mode}"
    printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
    SIMULATE=("MODE=${mode}"
      'BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; unlink ./a.md && mkfifo -m "${MODE}" -- ./a.md; return $s; }'
      'BASH_FUNC_timeout%%=() { shift; command timeout 2 "$@"; }')
    LIMIT=(timeout 30)
    expect "a file swapped for a mode ${mode} FIFO mid-scan fails the run" "${BROKEN}" .
    expect_line "a file swapped for a mode ${mode} FIFO mid-scan is named" 'timed out reading ./a.md'
  done

  fresh root-swap-fifo
  mkdir -p "${CASE}/tree"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/tree/a.md"
  SIMULATE=('BASH_FUNC_pwd%%=() { local here; here="$(builtin pwd "$@")" || return; if [ "${here##*/}" = tree ]; then mv -- "${here}" "${here}.moved" && mkfifo -- "${here}"; fi; printf "%s\n" "${here}"; }')
  LIMIT=(timeout 30)
  expect 'a root swapped for a FIFO before the walk fails the run' "${BROKEN}" tree
  expect_line 'a root swapped for a FIFO before the walk is named' './tree stopped being a directory before it could be walked'

  # BusyBox timeout answers 143 where GNU answers 124, and both must read as
  # a timeout.
  if command -v busybox > /dev/null 2>&1; then
    fresh fifo-swap-busybox
    printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
    SIMULATE=('BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; unlink ./a.md && mkfifo -m 444 -- ./a.md; return $s; }'
      'BASH_FUNC_timeout%%=() { shift; busybox timeout 2 "$@"; }')
    LIMIT=(timeout 30)
    expect 'a FIFO swap under BusyBox timeout fails the run' "${BROKEN}" .
    expect_line 'a FIFO swap under BusyBox timeout is named' 'timed out reading ./a.md'
  else
    printf 'note: busybox is not installed; the BusyBox timeout case is skipped\n' >&2
  fi
else
  printf 'note: %s cannot hold a FIFO; the FIFO case is skipped\n' "${WORK}" >&2
fi

# A file swapped for a device opens at once, so the type of the opened
# descriptor is what refuses it.
fresh device-swap
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; unlink ./a.md && ln -s /dev/null ./a.md; return $s; }')
expect 'a file swapped for a device mid-scan fails the run' "${BROKEN}" .
expect_line 'a file swapped for a device mid-scan is named' './a.md is not a regular file'

# A file deleted after the walk listed it must fail the run and stay deleted,
# never come back as an empty file that scans clean.
fresh deleted-source
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; unlink ./a.md; return $s; }')
expect 'a file deleted mid-scan fails the run' "${BROKEN}" .
expect_line 'a file deleted mid-scan is named' 'could not read ./a.md'
if [ -e "${CASE}/a.md" ] || [ -L "${CASE}/a.md" ]; then
  : > "${OUT}"
  fail 'a file deleted mid-scan stays deleted'
else
  passed=$((passed + 1))
fi

# Unreadable files and directories get simulated with exported functions, so
# these cases run on every filesystem.
fresh unreadable-file-simulated
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_cat%%=() { return 2; }')
expect 'a file that cannot be read fails the run' "${BROKEN}" .
expect_line 'a file that cannot be read is named' 'could not read ./a.md'

# BusyBox answers 0 after a read that failed partway and after a write that
# never landed, so the copy gets measured rather than trusted. Each shim
# copies too little and still answers 0.
# The source must be read once, into a snapshot that every later step
# works on, or a file replaced between two reads gets judged by one version
# and scanned as another. Each shim below logs the tool that reads the
# source, by name or through its standard input, and exactly one may.
# The same holds when TMPDIR reaches the scratch area through a symlink,
# where the kernel reports physical paths and a logical scratch path would
# miss them.
ln -s -- "${WORK}" "${WORK}/tmp-link"
for tmp in "${TMPDIR:-/tmp}" "${WORK}/tmp-link"; do
  fresh "single-read-${tmp##*/}"
  printf '%splain\none %s two\n' "${BOM}" "${EM_DASH}" > "${CASE}/a.md"
  printf 'plain\n' > "${CASE}/b.md"
  read_log="${WORK}/single-read.log"
  : > "${read_log}"
  # The copy runs in a child shell, which cannot see the checker's scratch
  # path, so each shim logs any read of a path inside the case directory,
  # whether named as an argument or reached through standard input.
  SIMULATE=(
    "READ_LOG=${read_log}"
    "SOURCES=${CASE}"
    "TMPDIR=${tmp}"
    'BASH_FUNC_log_source%%=() { case "$2" in "${SOURCES}"/* | ./*) printf "%s %s\n" "$1" "$2" >> "${READ_LOG}" ;; esac; }'
    'BASH_FUNC_head%%=() { log_source head "${@: -1}"; command head "$@"; }'
    'BASH_FUNC_od%%=() { log_source od "${@: -1}"; command od "$@"; }'
    'BASH_FUNC_tail%%=() { log_source tail "${@: -1}"; command tail "$@"; }'
    'BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; log_source grep "${@: -1}"; command grep "$@"; }'
    'BASH_FUNC_cat%%=() { if [ "$#" -eq 0 ]; then log_source cat "$(readlink /proc/self/fd/0)"; else log_source cat "${@: -1}"; fi; command cat "$@"; }'
    'BASH_FUNC_wc%%=() { log_source wc "$(readlink /proc/self/fd/0)"; command wc "$@"; }'
    'BASH_FUNC_tr%%=() { log_source tr "$(readlink /proc/self/fd/0)"; command tr "$@"; }'
  )
  expect "with TMPDIR ${tmp}, a marked file is still scanned when its source is read once" "${FOUND}" .
  if [ "$(sort -- "${read_log}")" = "$(printf 'cat %s/a.md\ncat %s/b.md' "${CASE}" "${CASE}")" ]; then
    passed=$((passed + 1))
  else
    cp -- "${read_log}" "${OUT}"
    fail "with TMPDIR ${tmp}, each source file is read exactly once, by the copy"
  fi
done

fresh short-copy
printf 'plain\none %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_cat%%=() { command head -c 3; return 0; }')
expect 'a copy cut short by a failed read fails the run' "${BROKEN}" .
expect_line 'a copy cut short is named' 'could not read ./a.md completely'

fresh empty-copy
printf 'plain\none %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_cat%%=() { return 0; }')
expect 'a copy that never reached the scratch file fails the run' "${BROKEN}" .

fresh short-stripped-copy
printf '%splain\none %s two\n' "${BOM}" "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_tail%%=() { return 0; }')
expect 'a stripped copy that never landed fails the run' "${BROKEN}" .

fresh unsized-file
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_stat%%=() { case "${@: -1}" in /dev/fd/*) return 1 ;; esac; command stat "$@"; }')
expect 'a file that cannot be measured fails the run' "${BROKEN}" .
expect_line 'a file that cannot be measured is named' 'could not read ./a.md'

fresh unreadable-head
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_od%%=() { return 1; }')
expect 'a file whose first bytes cannot be read fails the run' "${BROKEN}" .

# A count that prints nothing, or prints something other than a number,
# would read as zero or fail to compare, and either way let a check pass that
# never ran. Each site gets an empty count and a garbled one, with every
# other step left to succeed. The sort shim leaves a marker, so a wc reading
# a pipe can tell the walk count, before the sort, from the list count after.
forms=('' 'x' '1 2' $'1\n2' '18446744073709551616')
tags=(empty garbled spaced two-lines too-long)
for i in "${!forms[@]}"; do
  printed="${forms[i]}"
  tag="${tags[i]}"

  fresh "unusable-match-count-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; if [ "$1" = -caE ]; then printf "%s" "${PRINTED}"; return 0; fi; command grep "$@"; }')
  expect "a match count of ${tag} fails the run" "${BROKEN}" .
  expect_line "a match count of ${tag} is named" 'grep printed no usable count of matches in ./a.md'

  fresh "unusable-walk-count-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_wc%%=() { case "$(readlink /proc/self/fd/0)" in pipe:*) if [ ! -e "${SCRATCH}/sorted" ]; then command cat > /dev/null; printf "%s" "${PRINTED}"; return 0; fi ;; esac; command wc "$@"; }'
    'BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; : > "${SCRATCH}/sorted"; return $s; }')
  expect "a walk count of ${tag} fails the run" "${BROKEN}" .
  expect_line "a walk count of ${tag} is named" 'could not record the file list under .'

  fresh "unusable-list-count-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_wc%%=() { case "$(readlink /proc/self/fd/0)" in pipe:*) if [ -e "${SCRATCH}/sorted" ]; then command cat > /dev/null; printf "%s" "${PRINTED}"; return 0; fi ;; esac; command wc "$@"; }'
    'BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; : > "${SCRATCH}/sorted"; return $s; }')
  expect "a file list count of ${tag} fails the run" "${BROKEN}" .
  expect_line "a file list count of ${tag} is named" 'could not count the file list under .'

  fresh "unusable-list-size-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_stat%%=() { if [ "${@: -1}" = "${LIST}" ]; then printf "%s" "${PRINTED}"; return 0; fi; command stat "$@"; }')
  expect "a file list size of ${tag} fails the run" "${BROKEN}" .
  expect_line "a file list size of ${tag} is named" 'could not record the file list under . completely'

  fresh "unusable-sorted-size-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; : > "${SCRATCH}/sorted"; return $s; }'
    'BASH_FUNC_stat%%=() { if [ "${@: -1}" = "${LIST}" ] && [ -e "${SCRATCH}/sorted" ]; then printf "%s" "${PRINTED}"; return 0; fi; command stat "$@"; }')
  expect "a sorted file list size of ${tag} fails the run" "${BROKEN}" .
  expect_line "a sorted file list size of ${tag} is named" 'could not sort the file list under . completely'

  fresh "unusable-source-size-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_stat%%=() { case "${@: -1}" in /dev/fd/*) printf "%s" "${PRINTED}"; return 0 ;; esac; command stat "$@"; }')
  expect "a source size of ${tag} fails the run" "${BROKEN}" .
  expect_line "a source size of ${tag} is named" 'could not read ./a.md'

  fresh "unusable-copy-size-${tag}"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_wc%%=() { if [ "$(readlink /proc/self/fd/0)" = "${RAW}" ]; then printf "%s" "${PRINTED}"; return 0; fi; command wc "$@"; }')
  expect "a copy size of ${tag} fails the run" "${BROKEN}" .
  expect_line "a copy size of ${tag} is named" 'could not read ./a.md completely'

  fresh "unusable-stripped-size-${tag}"
  printf '%sone %s two\n' "${BOM}" "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=("PRINTED=${printed}" 'BASH_FUNC_wc%%=() { if [ "$(readlink /proc/self/fd/0)" = "${SCRUBBED}" ]; then printf "%s" "${PRINTED}"; return 0; fi; command wc "$@"; }')
  expect "a stripped copy size of ${tag} fails the run" "${BROKEN}" .
  expect_line "a stripped copy size of ${tag} is named" 'could not read ./a.md completely'
done

# The check trusts no grep but GNU grep, since BusyBox grep answers 1 after a
# failed read, the status it uses for no match. Every grep shim above hands
# --version to the real grep, so the identity check sees GNU grep there.
if command -v busybox > /dev/null 2>&1; then
  fresh busybox-grep
  printf 'plain\n' > "${CASE}/a.md"
  SIMULATE=('BASH_FUNC_grep%%=() { busybox grep "$@"; }')
  expect 'BusyBox grep is refused' "${BROKEN}" .
  expect_line 'BusyBox grep is named as the reason' 'text character check needs GNU grep, since other implementations can report a file they could not read as clean.'
else
  printf 'note: busybox is not installed; the BusyBox grep case is skipped\n' >&2
fi

fresh other-grep
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_grep%%=() { if [ "$1" = --version ]; then echo "grep (BSD grep, GNU compatible) 2.6.0"; return 0; fi; command grep "$@"; }')
expect 'a grep that only claims GNU compatibility is refused' "${BROKEN}" .

fresh silent-grep-version
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_grep%%=() { if [ "$1" = --version ]; then echo "grep (GNU grep) 3.11"; return 2; fi; command grep "$@"; }')
expect 'a grep whose identity check fails is refused' "${BROKEN}" .

# A directory root replaced by a file between the checks and the walk walks
# as nothing, which must fail rather than pass as an empty tree. pwd runs
# inside the root just before the walk, which is where the shim swaps it.
fresh root-swap-file
mkdir -p "${CASE}/tree"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/tree/a.md"
SIMULATE=('BASH_FUNC_pwd%%=() { local here; here="$(builtin pwd "$@")" || return; if [ "${here##*/}" = tree ]; then mv -- "${here}" "${here}.moved" && printf "x\n" > "${here}"; fi; printf "%s\n" "${here}"; }')
expect 'a root swapped for a file before the walk fails the run' "${BROKEN}" tree
expect_line 'a root swapped for a file before the walk is named' './tree stopped being a directory before it could be walked'

# Padding around a count is legal, since some wc implementations print it,
# and must not fail a clean tree.
fresh padded-counts
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_wc%%=() { local n; n="$(command wc "$@")" || return; printf "  %s \n" "${n}"; }')
expect 'counts padded with spaces still pass a clean tree' "${CLEAN}" .

# A symlink with a selected name gets scanned through to its target, whatever
# the target's own name, and a link that dangles or leads to a directory
# fails the run rather than being skipped.
fresh symlinked-source
mkdir -p "${CASE}/pkg"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/pkg/target.bin"
ln -s target.bin "${CASE}/pkg/link.go"
expect 'a symlinked source file is scanned through its link' "${FOUND}" .
expect_line 'a symlinked source file is reported by its link name' '  ./pkg/link.go:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

fresh dangling-symlink
ln -s missing.bin "${CASE}/link.go"
expect 'a dangling symlinked source fails the run' "${BROKEN}" .
expect_line 'a dangling symlinked source is named' 'could not read ./link.go'

fresh directory-symlink
mkdir -p "${CASE}/real"
ln -s real "${CASE}/link.md"
expect 'a selected name linking to a directory fails the run' "${BROKEN}" .
expect_line 'a selected name linking to a directory is named' './link.md is not a regular file'

# The type and size come from the open descriptor, and so must the contents.
# The shim swaps a clean file of the same size in under the name at the
# moment the descriptor is measured, so a copy that reopened the name would
# scan the clean file and pass.
fresh swap-after-open
printf 'one %s\n' "${EM_DASH}" > "${CASE}/a.md"
printf 'plain12\n' > "${CASE}/clean.bin"
SIMULATE=('BASH_FUNC_stat%%=() { case "${@: -1}" in /dev/fd/*) local p; p="$(readlink -- "${@: -1}")"; if [ "${p##*/}" = a.md ]; then mv -f -- "${p%/*}/clean.bin" "${p}"; fi ;; esac; command stat "$@"; }')
expect 'contents come from the file that was opened, not a later one' "${FOUND}" .
# The swap must actually have happened, or the case proves nothing.
if [ "$(cat -- "${CASE}/a.md")" = plain12 ] && [ ! -e "${CASE}/clean.bin" ]; then
  passed=$((passed + 1))
else
  : > "${OUT}"
  fail 'the swap after open really replaced the name'
fi

# A symlink found during the walk must lead inside the tree being scanned,
# so the result never depends on files elsewhere on the machine. A file named
# as a root is the request itself and opens wherever it leads.
fresh symlink-outside
mkdir -p "${CASE}/tree"
printf 'one %s two\n' "${EM_DASH}" > "${WORK}/outside.bin"
ln -s "${WORK}/outside.bin" "${CASE}/tree/out.md"
expect 'a symlink leading outside the tree fails the run' "${BROKEN}" tree
expect_line 'a symlink leading outside the tree is named' './tree/out.md leads outside the tree being scanned'
ln -s "${WORK}/outside.bin" "${CASE}/root-link.md"
expect 'a file root that is a symlink still opens wherever it leads' "${FOUND}" root-link.md

# A root that cannot be resolved to its physical path fails the run, since
# neither the cypress prune nor the symlink bound could be judged.
fresh unresolvable-root
mkdir -p "${CASE}/tree"
printf 'plain\n' > "${CASE}/tree/a.md"
SIMULATE=('BASH_FUNC_pwd%%=() { local here; here="$(builtin pwd "$@")" || return; if [ "${here##*/}" = tree ]; then return 1; fi; printf "%s\n" "${here}"; }')
expect 'a root that cannot be resolved fails the run' "${BROKEN}" tree
expect_line 'a root that cannot be resolved is named' 'could not resolve ./tree'

# A descriptor whose path cannot be read fails as a failed read, not as a
# file that leads outside the tree.
fresh unreadable-opened-path
mkdir -p "${CASE}/tree"
printf 'plain\n' > "${CASE}/tree/a.md"
SIMULATE=('BASH_FUNC_readlink%%=() { case "${@: -1}" in /proc/self/fd/*) return 1 ;; esac; command readlink "$@"; }')
expect 'an opened path that cannot be read fails the run' "${BROKEN}" tree
expect_line 'an opened path that cannot be read is named as a failed read' 'could not read ./tree/a.md'

# A sibling whose name only starts like the tree's own name stays outside it.
fresh symlink-sibling
mkdir -p "${CASE}/tree" "${CASE}/tree2"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/tree2/a.bin"
ln -s ../tree2/a.bin "${CASE}/tree/in.md"
expect 'a symlink into a sibling sharing the prefix fails the run' "${BROKEN}" tree

# UTF-16 text holds none of the UTF-8 bytes the patterns match, so a file
# opening with a UTF-16 byte-order mark gets reported, in either byte order.
fresh utf16
printf '\xff\xfea\x00\x14\x20\n\x00' > "${CASE}/le.ps1"
expect 'a UTF-16LE file is reported' "${FOUND}" .
expect_line 'a UTF-16LE file is named' '  ./le.ps1:1: UTF-16 byte-order mark; save the file as UTF-8, the only encoding this check can read'
fresh utf16-be
printf '\xfe\xff\x00a\x20\x14\x00\n' > "${CASE}/be.sql"
expect 'a UTF-16BE file is reported' "${FOUND}" .
expect_line 'a UTF-16BE file is named' '  ./be.sql:1: UTF-16 byte-order mark; save the file as UTF-8, the only encoding this check can read'

# The patterns match UTF-8 bytes, so text in another encoding gets reported
# by line rather than passing unread: Windows-1252, UTF-16 without a mark,
# and a NUL alone. Valid UTF-8 beyond ASCII passes.
fresh cp1252
printf 'plain\none \x97 two\n' > "${CASE}/a.md"
expect 'a Windows-1252 file is reported' "${FOUND}" .
expect_line 'a Windows-1252 file names the line' '  ./a.md:2: not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8'
fresh utf16-no-mark
printf 'a\x00\x14\x20\n\x00' > "${CASE}/a.md"
expect 'a UTF-16 file without a mark is reported' "${FOUND}" .
expect_line 'a UTF-16 file without a mark names its first line' '  ./a.md:1: not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8'
# A NUL right after the start of a multibyte sequence must not complete it.
for bytes in '\xc9\x00' '\xc2\x00\x14\x20' '\xe2\x80\x00'; do
  fresh "nul-after-lead-${bytes//\\/}"
  printf "plain\n${bytes}\n" > "${CASE}/a.md"
  expect "a NUL after the lead bytes ${bytes} is reported" "${FOUND}" .
  expect_line "a NUL after the lead bytes ${bytes} names its line" '  ./a.md:2: not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8'
done
# A file that opens with a NUL before FF FE is not UTF-16 with a mark.
fresh nul-before-mark
printf '\x00\xff\xfe\n' > "${CASE}/a.md"
expect 'a NUL before FF FE is judged as text, not as a mark' "${FOUND}" .
expect_line 'a NUL before FF FE is reported as not UTF-8' '  ./a.md:1: not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8'
fresh nul-alone
printf 'plain\nx\x00y\n' > "${CASE}/a.md"
expect 'a NUL in otherwise clean text is reported' "${FOUND}" .
expect_line 'a NUL names its line' '  ./a.md:2: not UTF-8 text: a NUL or a byte outside UTF-8; save the file as UTF-8'
fresh valid-utf8
printf 'caf\xc3\xa9 \xe2\x82\xac \xf0\x9f\x98\x80\n' > "${CASE}/a.md"
expect 'valid UTF-8 beyond ASCII passes' 0 .

# Without the UTF-8 locale the encoding check cannot work, so the run
# refuses rather than passing everything.
fresh no-utf8-locale
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_locale%%=() { echo ANSI_X3.4-1968; }')
expect 'a missing UTF-8 locale refuses the run' "${BROKEN}" .
expect_line 'a missing UTF-8 locale is named' 'text character check needs the C.UTF-8 locale, which it uses to find text that is not UTF-8.'
SIMULATE=('BASH_FUNC_locale%%=() { echo UTF-8; return 1; }')
expect 'a locale command that fails refuses the run' "${BROKEN}" .

# The encoding check reads a copy tr writes, so a tr that reports failure
# after writing the whole copy, or writes short and reports success, fails
# the run.
fresh encoding-tr-fails
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_tr%%=() { if [ "${2:-}" = "\377" ]; then command tr "$@"; return 1; fi; command tr "$@"; }')
expect 'a failed encoding copy fails the run' "${BROKEN}" .
expect_line 'a failed encoding copy is named' 'could not check the encoding of ./a.md'
SIMULATE=('BASH_FUNC_tr%%=() { if [ "${2:-}" = "\377" ]; then command tr "$@" | head -c 2; return 0; fi; command tr "$@"; }')
expect 'a short encoding copy fails the run' "${BROKEN}" .
expect_line 'a short encoding copy is named' 'could not check the encoding of ./a.md'

# An inherited nocasematch must not let a link into a sibling whose name
# differs only in case pass as inside the tree. This needs a filesystem that
# tells the two names apart.
fresh nocasematch
mkdir -p "${CASE}/tree"
if [ ! -e "${CASE}/TREE" ]; then
  mkdir -p "${CASE}/Tree"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/Tree/a.bin"
  ln -s ../Tree/a.bin "${CASE}/tree/in.md"
  SIMULATE=('BASHOPTS=nocasematch')
  expect 'an inherited nocasematch does not widen the tree' "${BROKEN}" tree
  expect_line 'a sibling differing in case is named as outside' './tree/in.md leads outside the tree being scanned'
else
  echo 'skip: this filesystem folds case, so the nocasematch case cannot run'
fi

# The root's type gets decided once, so a directory replaced by a clean file
# after that decision fails the run instead of scanning as the file. Only a
# name holding a control character reaches printf between the decision and
# the branch, which is where the shim swaps the root.
fresh root-type-swap
tree=$'tr\tee'
mkdir -p "${CASE}/${tree}"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/${tree}/a.md"
SIMULATE=("TREE=./${tree}" 'BASH_FUNC_printf%%=() { if [ "$1" = -v ] && [ "${4:-}" = "${TREE}" ] && [ -d "${TREE}" ]; then mv -- "${TREE}" "${TREE}.moved" && builtin printf "plain\n" > "${TREE}"; fi; builtin printf "$@"; }')
expect 'a directory root replaced by a file after its type is decided fails the run' "${BROKEN}" "${tree}"

# The scratch directory holds copies of what was scanned, so a removal that
# fails must fail the run even when the scan itself passed. The shim removes
# the directory, so nothing stays behind, and then answers failure.
fresh failing-cleanup
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_rm%%=() { command rm "$@"; printf "%s" "${@: -1}" > removed; return 1; }')
expect 'a scratch directory that cannot be removed fails a clean run' "${BROKEN}" .
expect_line 'a scratch directory that cannot be removed is named' "could not remove the scratch directory $(cat -- "${CASE}/removed")"
if grep -qF 'text characters ok' -- "${OUT}"; then
  fail 'a scratch directory that cannot be removed still announced success'
else
  passed=$((passed + 1))
fi

# A walk that fails partway still scans what it reached, and still fails.
fresh partial-walk-simulated
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_find%%=() { command find "$@"; echo "find: simulated failure" >&2; return 1; }')
expect 'a failed walk fails the run' "${BROKEN}" .
expect_line 'a failed walk still reports what it reached' '  ./a.md:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

# BusyBox find and sort answer 0 after a write that never landed, so the file
# list gets measured against the bytes find produced. Each shim below records
# too little, or fails one step, while every earlier step succeeds.
fresh silent-list-write
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_tee%%=() { command cat; : > "${@: -1}"; return 0; }')
expect 'a file list that never landed fails the run' "${BROKEN}" .
expect_line 'a file list that never landed is named' 'could not record the file list under . completely'

fresh failing-list-write
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_tee%%=() { command tee "$@"; return 1; }')
expect 'a file list write that fails fails the run' "${BROKEN}" .
expect_line 'a file list write that fails is named' 'could not record the file list under .'

fresh failing-walk-count
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
# The count still prints, so only its status can tell.
SIMULATE=('BASH_FUNC_wc%%=() { command wc "$@"; return 1; }')
expect 'a walk whose output cannot be counted fails the run' "${BROKEN}" .
expect_line 'a walk whose output cannot be counted is named' 'could not record the file list under .'

# A count that prints nothing leaves one status short, which set -u would
# otherwise turn into an exit with the status reserved for findings.
fresh silent-walk-count
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_wc%%=() { command cat > /dev/null; return 0; }')
expect 'a walk count that prints nothing fails the run' "${BROKEN}" .
expect_line 'a walk count that prints nothing is named' 'could not record the file list under .'

# The shims print the true size and then fail, so only the status can tell,
# once before the sort and once after it.
fresh unmeasured-list
SIMULATE=('BASH_FUNC_stat%%=() { if [ "${@: -1}" = "${LIST}" ]; then command stat "$@"; return 1; fi; command stat "$@"; }')
expect 'a file list that cannot be measured fails the run' "${BROKEN}" .
expect_line 'a file list that cannot be measured is named' 'could not record the file list under . completely'

fresh unmeasured-sorted-list
SIMULATE=(
  'BASH_FUNC_sort%%=() { command sort "$@"; local s=$?; : > "${SCRATCH}/sorted"; return $s; }'
  'BASH_FUNC_stat%%=() { if [ "${@: -1}" = "${LIST}" ] && [ -e "${SCRATCH}/sorted" ]; then command stat "$@"; return 1; fi; command stat "$@"; }'
)
expect 'a sorted file list that cannot be measured fails the run' "${BROKEN}" .
expect_line 'a sorted file list that cannot be measured is named' 'could not sort the file list under . completely'

fresh silent-file-root-list
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_stat%%=() { if [ "${@: -1}" = "${LIST}" ]; then echo 0; return 0; fi; command stat "$@"; }')
expect 'a file root whose list measures short fails the run' "${BROKEN}" a.md
expect_line 'a file root whose list measures short is named' 'could not record the file list under ./a.md completely'

fresh silent-sort
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_sort%%=() { : > "${@: -1}"; return 0; }')
expect 'a sort that silently empties the list fails the run' "${BROKEN}" .
expect_line 'a sort that silently empties the list is named' 'could not sort the file list under . completely'

# The remaining cases need real permissions, which a filesystem without Unix
# permission metadata (a Windows mount under WSL) or a root user ignores. A
# probe decides, and a skip gets reported rather than passing silently.
probe="${WORK}/permission-probe"
printf 'x\n' > "${probe}"
chmod 000 "${probe}"
if cat -- "${probe}" > /dev/null 2>&1; then
  permissions=false
  printf 'note: %s does not enforce file permissions; the permission cases are skipped\n' "${WORK}" >&2
else
  permissions=true
fi
chmod 600 "${probe}"

if "${permissions}"; then
  fresh locked-skipped
  mkdir -p "${CASE}/.git/locked"
  chmod 000 "${CASE}/.git/locked"
  printf 'plain\n' > "${CASE}/a.md"
  expect 'an unreadable skipped directory passes' "${CLEAN}" .

  fresh locked
  mkdir -p "${CASE}/docs/locked"
  chmod 000 "${CASE}/docs/locked"
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  expect 'an unreadable scanned directory fails the run' "${BROKEN}" .
  expect_line 'an unreadable directory leaves the reachable files scanned' '  ./a.md:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

  # The size file gets reused from one source to the next, so a size that
  # could not be written must fail the run rather than leave the previous
  # file's size in place. Both files measure the same, so a stale size would
  # match.
  fresh stale-source-size
  printf 'plain12\n' > "${CASE}/a.md"
  printf 'one %s\n' "${EM_DASH}" > "${CASE}/b.md"
  SIMULATE=('BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; command grep "$@"; local s=$?; chmod 400 "${SOURCE_SIZE}"; return $s; }')
  expect 'a source size that cannot be written fails the run' "${BROKEN}" .
  expect_line 'a source size that cannot be written is named' 'could not read ./b.md'

  # A read-only file must still scan.
  fresh read-only-source
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  chmod 444 "${CASE}/a.md"
  expect 'a read-only file is still scanned' "${FOUND}" .

  fresh unreadable-file
  printf 'plain\n' > "${CASE}/a.md"
  chmod 000 "${CASE}/a.md"
  expect 'an unreadable file fails the run' "${BROKEN}" .

  # The last search on a file is the encoding check, and the fixture holds a
  # byte outside UTF-8 so that search has a match to read back. Locking the
  # matches it just wrote leaves the read of those matches as the only check
  # that can notice, since no later grep reuses the file.
  fresh unreadable-matches
  printf 'one %s two\n\227\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=('BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; command grep "$@"; local s=$?; [ "${@: -1}" = "${TEXT}" ] && chmod 000 "${HITS}"; return $s; }')
  expect 'matches that cannot be read back fail the run' "${BROKEN}" .
  expect_line 'matches that cannot be read back are named' 'could not read the matches found in ./a.md'

  fresh unwritable-matches
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  # Read-only rather than locked, so the read of the first matches still
  # succeeds and the failed rewrite stands as the only failure.
  SIMULATE=('BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; command grep "$@"; local s=$?; chmod 400 "${HITS}"; return $s; }')
  expect 'a match file that cannot be rewritten fails the run' "${BROKEN}" .
  expect_line 'a match file that cannot be rewritten is named' 'could not record the matches in ./a.md'
  expect_line 'the first matches still read back before the rewrite fails' '  ./a.md:1: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

  # The list gets locked once the count has read it, so the open for the read
  # loop is the only step that fails.
  fresh unreadable-list
  printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
  SIMULATE=('BASH_FUNC_tr%%=() { command tr "$@"; local s=$?; chmod 000 "${LIST}"; return $s; }')
  expect 'a file list that cannot be read back fails the run' "${BROKEN}" .
  expect_line 'a file list that cannot be read back is named' 'could not read the file list under .'

  # Under POSIX mode a failed exec redirection ends bash with status 1 even
  # inside an if, so each checked open runs again with the mode inherited
  # both ways it can arrive.
  for posix in POSIXLY_CORRECT=1 SHELLOPTS=posix; do
    tag="${posix%%=*}"
    fresh "posix-${tag}-unwritable-matches"
    printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
    SIMULATE=("${posix}" 'BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; command grep "$@"; local s=$?; chmod 400 "${HITS}"; return $s; }')
    expect "under ${posix}, a match file that cannot be rewritten fails the run" "${BROKEN}" .
    expect_line "under ${posix}, a match file that cannot be rewritten is named" 'could not record the matches in ./a.md'

    fresh "posix-${tag}-unreadable-matches"
    printf 'one %s two\n\227\n' "${EM_DASH}" > "${CASE}/a.md"
    SIMULATE=("${posix}" 'BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; command grep "$@"; local s=$?; [ "${@: -1}" = "${TEXT}" ] && chmod 000 "${HITS}"; return $s; }')
    expect "under ${posix}, matches that cannot be read back fail the run" "${BROKEN}" .
    expect_line "under ${posix}, matches that cannot be read back are named" 'could not read the matches found in ./a.md'

    fresh "posix-${tag}-unreadable-list"
    printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
    SIMULATE=("${posix}" 'BASH_FUNC_tr%%=() { command tr "$@"; local s=$?; chmod 000 "${LIST}"; return $s; }')
    expect "under ${posix}, a file list that cannot be read back fails the run" "${BROKEN}" .
    expect_line "under ${posix}, a file list that cannot be read back is named" 'could not read the file list under .'
  done
fi

# read answers the same status for an I/O error as for the end of a file.
# A read that fails on the matches, or on the file list, must still fail the
# run. The file list reads NUL-delimited, so a -d in the second argument tells
# the two loops apart. The arguments get tested one by one, because the loops
# call read with IFS emptied and $* then joins them with nothing between.
fresh failing-match-read
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_read%%=() { if [ "$2" = -d ]; then builtin read "$@"; else return 1; fi; }')
expect 'a match that cannot be read back fails the run' "${BROKEN}" .

fresh failing-list-read
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
printf 'plain\n' > "${CASE}/b.md"
SIMULATE=('BASH_FUNC_read%%=() { if [ "$2" = -d ] && [ "${listed:-0}" -ge 1 ]; then return 1; fi; builtin read "$@"; }')
expect 'a file list cut short fails the run' "${BROKEN}" .

fresh failing-grep
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; return 2; }')
expect 'a failing grep fails the run' "${BROKEN}" .
expect_line 'a failing grep is named' 'grep failed with status 2 on ./a.md'
expect_line 'each failed search counts as its own step' 'text character check could not finish 4 step(s) of reading or checking files.'

# The match search succeeds and only the independent count fails, so the check
# on the count is the only thing that can notice.
fresh failing-count
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_grep%%=() { [ "$1" != --version ] || { command grep "$@"; return; }; if [ "$1" = -caE ]; then return 2; fi; command grep "$@"; }')
expect 'a failing match count fails the run' "${BROKEN}" .
expect_line 'a failing match count is named' 'grep failed with status 2 counting matches in ./a.md'

fresh failing-mktemp
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_mktemp%%=() { return 1; }')
expect 'a failing mktemp fails the run' "${BROKEN}" .

fresh failing-list-write
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_printf%%=() { if [ "$1" = "%s\\0" ]; then builtin printf "$@"; return 1; fi; builtin printf "$@"; }')
expect 'a file root that cannot be recorded fails the run' "${BROKEN}" a.md
expect_line 'a file root that cannot be recorded is named' 'could not record ./a.md for scanning'

fresh failing-list-count
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_tr%%=() { return 1; }')
expect 'a file list that cannot be counted fails the run' "${BROKEN}" .
expect_line 'a file list that cannot be counted is named' 'could not count the file list under .'

fresh failing-sort
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('BASH_FUNC_sort%%=() { return 2; }')
expect 'a failing sort fails the run' "${BROKEN}" .

# An exported SHELLOPTS carries errexit into the checker's bash, where grep
# answering 1 for a clean file would end the run early.
fresh inherited-errexit
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('SHELLOPTS=errexit')
expect 'an inherited errexit leaves a clean file passing' "${CLEAN}" .
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/b.md"
SIMULATE=('SHELLOPTS=errexit')
expect 'an inherited errexit still reports a finding' "${FOUND}" .
expect_line 'an inherited errexit counts every file' 'text character check failed, 1 finding(s) across 2 files.'

fresh inherited-noclobber
printf 'plain\n' > "${CASE}/a.md"
printf 'plain\n' > "${CASE}/b.md"
SIMULATE=('SHELLOPTS=noclobber')
expect 'an inherited noclobber leaves clean files passing' "${CLEAN}" .

# A relative TMPDIR that starts with a dash must neither break the scan nor
# leave the scratch directory behind.
fresh dash-tmpdir
mkdir -p "${CASE}/-local"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('TMPDIR=-local')
expect 'a dash-led relative TMPDIR still reports a finding' "${FOUND}" a.md
expect_empty 'a dash-led relative TMPDIR leaves no scratch directory behind' "${CASE}/-local"

# grep reads a file holding a NUL as binary and answers with one summary line
# unless told to read it as text, which would hide the line of the finding.
# CDPATH and a relative TMPDIR together once made cd print a second copy of
# the scratch path, which broke the scan and stranded the directory.
fresh cdpath-tmpdir
mkdir -p "${CASE}/rel"
printf 'one %s two\n' "${EM_DASH}" > "${CASE}/a.md"
SIMULATE=('CDPATH=.' 'TMPDIR=rel')
expect 'CDPATH with a relative TMPDIR still reports a finding' "${FOUND}" a.md
expect_empty 'CDPATH with a relative TMPDIR leaves no scratch directory behind' "${CASE}/rel"

# A scratch path that cannot be resolved must still be removed on the way out.
fresh unresolved-scratch
mkdir -p "${CASE}/tmp"
printf 'plain\n' > "${CASE}/a.md"
SIMULATE=('TMPDIR=tmp' 'BASH_FUNC_pwd%%=() { return 1; }')
expect 'an unresolvable scratch path fails the run' "${BROKEN}" a.md
expect_empty 'an unresolvable scratch path is removed' "${CASE}/tmp"

fresh nul
printf 'one\000two\nthree %s four\n' "${EM_DASH}" > "${CASE}/a.md"
expect 'a file holding a NUL still reports its finding' "${FOUND}" .
expect_line 'the finding after a NUL names its line' '  ./a.md:2: banned character: em-dash, an invisible character, a curly quote, or an ellipsis character'

fresh usage
expect 'no arguments fails the run' "${BROKEN}"
expect 'a missing path fails the run' "${BROKEN}" nowhere

if [ "${failed}" -gt 0 ]; then
  printf '%s of %s text character tests failed\n' "${failed}" "$((passed + failed))" >&2
  exit 1
fi
printf 'text character tests ok: %s passed\n' "${passed}"
