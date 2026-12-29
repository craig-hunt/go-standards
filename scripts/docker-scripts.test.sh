#!/usr/bin/env bash
# Tests the two scripts that drive Docker, image-smoke.sh and
# with-test-postgres.sh, against stand-ins for docker, curl and sleep. The
# stand-ins are exported bash functions, which the script's bash runs ahead of
# any command on PATH, so no case can reach the real Docker. Each case asserts
# the exit status, which objects got removed, and what got printed.
set -euo pipefail
unset CDPATH
# Logs and response files get rewritten for every case, which an inherited
# noclobber would refuse. An exported SHELLOPTS follows this change into the
# scripts under test.
set +C

readonly SMOKE="scripts/image-smoke.sh"
readonly HELPER="scripts/with-test-postgres.sh"
readonly SEED_FIXTURE="internal/task/testdata/seed-titles.json"
readonly READY_OK='{"status":"ok"}'
readonly CLEANUP_FAILED=2

if ! command -v jq >/dev/null 2>&1; then
  echo 'docker script tests need jq' >&2
  exit 2
fi
# The expected titles are the fixture a Go test holds equal to SeedTitles, so
# a fault in how the smoke test reads them cannot also change this response.
TASKS_OK="$(jq -c -e 'select(type == "array" and length > 0) | {tasks: map({title: ., completed: false}), remaining: length}' "${SEED_FIXTURE}")"
readonly TASKS_OK

WORK="$(mktemp -d)"
WORK="$(cd -P -- "${WORK}" && pwd -P)"
readonly WORK
trap 'rm -rf -- "${WORK}"' EXIT
readonly LOG="${WORK}/docker.log"
readonly CURL_LOG="${WORK}/curl.log"
readonly OUT="${WORK}/out"

# docker logs every call and succeeds, unless DOCKER_FAIL names the start of
# the call, in which case it prints DOCKER_ERROR and exits DOCKER_STATUS.
docker() {
  printf '%s\n' "$*" >> "${DOCKER_LOG}"
  if [ -n "${DOCKER_FAIL:-}" ] && [[ "$*" == "${DOCKER_FAIL}"* ]]; then
    printf '%s\n' "${DOCKER_ERROR:-simulated failure}" >&2
    return "${DOCKER_STATUS:-1}"
  fi
  case "$1 ${2:-}" in
    'image inspect') printf '%s\n' "${IMAGE_USER-65532:65532}" ;;
    'port '*) printf '127.0.0.1:49152\n' ;;
  esac
}
# curl refuses a call without a finite positive --max-time, then writes the
# canned body for the path asked for to --output and prints its status code.
curl() {
  printf '%s\n' "$*" >> "${CURL_LOG}"
  local output='' limit='' url="${*: -1}"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --output) output="$2"; shift ;;
      --max-time) limit="$2"; shift ;;
    esac
    shift
  done
  [[ "${limit}" =~ ^[1-9][0-9]*$ ]] && [ -n "${output}" ] || return 2
  case "${url}" in
    */health/ready) emit_body "${READY_BODY}" > "${output}"; printf '%s' "${READY_CODE:-200}" ;;
    */api/tasks) emit_body "${TASKS_BODY}" > "${output}"; printf '%s' "${TASKS_CODE:-200}" ;;
    *) return 7 ;;
  esac
  # A transfer can end early after a complete-looking answer, so CURL_FAIL
  # names the endpoint whose call fails only after writing a body and a 200.
  case "${url}" in
    *"${CURL_FAIL:-no endpoint fails}") return 18 ;;
  esac
}
# Bodies print exactly as given. A case that sets BODY_NUL has each NUL_MARK
# become a NUL byte. The mark is a raw control byte, which jq always escapes,
# so it can never turn up inside a generated body or a seed title.
NUL_MARK=$'\001'
export NUL_MARK
emit_body() {
  local rest="$1"
  while [ -n "${BODY_NUL:-}" ] && [[ "${rest}" == *"${NUL_MARK}"* ]]; do
    printf '%s\0' "${rest%%"${NUL_MARK}"*}"
    rest="${rest#*"${NUL_MARK}"}"
  done
  printf '%s' "${rest}"
}
sleep() { :; }
export -f docker curl emit_body sleep

passed=0
failed=0
fail() {
  failed=$((failed + 1))
  printf 'FAIL %s\n' "$1"
  sed 's/^/    /' "${OUT}"
}

# Runs one command with the stand-ins in place. Settings a case needs come
# first as NAME=value arguments, which env applies before the command.
run() {
  : > "${LOG}"
  : > "${CURL_LOG}"
  rm -rf -- "${WORK}/tmp"
  mkdir -- "${WORK}/tmp"
  local path="${PATH}"
  if [ "$1" = --no-path ]; then
    path="${WORK}/empty"
    shift
  fi
  set +e
  env PATH="${path}" TMPDIR="${WORK}/tmp" DOCKER_LOG="${LOG}" CURL_LOG="${CURL_LOG}" POSTGRES_IMAGE=postgres:test \
    READY_BODY="${READY_OK}" TASKS_BODY="${TASKS_OK}" "$@" > "${OUT}" 2>&1
  status=$?
  set -e
}

expect_status() {
  if [ "${status}" -eq "$2" ]; then
    passed=$((passed + 1))
  else
    fail "$1: wanted exit $2, got ${status}"
  fi
}

expect_line() {
  if grep -F -x -q -- "$2" "${OUT}"; then
    passed=$((passed + 1))
  else
    fail "$1: no line reading '$2'"
  fi
}

expect_call() {
  if grep -F -x -q -- "$2" "${LOG}"; then
    passed=$((passed + 1))
  else
    fail "$1: no docker call reading '$2'"
  fi
}

expect_no_call() {
  if grep -E -q -- "$2" "${LOG}"; then
    fail "$1: an unexpected docker call matched '$2'"
  else
    passed=$((passed + 1))
  fi
}

# The smoke test keeps each response body in a temporary file, which every
# run must remove whatever its outcome.
expect_no_leftovers() {
  local left
  if left="$(ls -A -- "${WORK}/tmp")" && [ -z "${left}" ]; then
    passed=$((passed + 1))
  else
    fail "$1 leaves nothing in TMPDIR, but found '${left}'"
  fi
}

# The names a run created, read from the calls that created them, so each
# removal gets compared with exactly the object this run made.
created() {
  sed -n "$1" "${LOG}" | head -n 1
}
smoke_names() {
  tag="$(created 's/^build --quiet --tag \([^ ]*\) .*/\1/p')"
  network="${tag/#go-standards-smoke:/go-standards-smoke-}"
  api="${tag/#go-standards-smoke:/go-standards-smoke-api-}"
  db="${tag/#go-standards-smoke:/go-standards-smoke-db-}"
}
expect_full_cleanup() {
  smoke_names
  expect_call "$1 removes its API container and volumes" "container rm --force --volumes ${api}"
  expect_call "$1 removes its database container and volumes" "container rm --force --volumes ${db}"
  expect_call "$1 removes its image" "image rm --force ${tag}"
}

run bash "${SMOKE}"
expect_status 'a healthy image passes' 0
expect_line 'a healthy image is reported' 'image smoke test ok: runs as 65532:65532, migrates, serves the seeded tasks, and reports ready'
expect_full_cleanup 'a passing run'
expect_call 'a passing run created the network it removes' "network create ${network}"
expect_call 'a passing run removes its network' "network rm ${network}"
expect_call 'a passing run started the API container it removes' "$(created "s/^\(run --detach --name ${api} .*\)/\1/p")"
expect_call 'a passing run started the database container it removes' "$(created "s/^\(run --detach --name ${db} --network ${network} .*\)/\1/p")"
expect_no_leftovers 'a passing run'
if [ "$(cut -d' ' -f1 "${CURL_LOG}" | sort -u)" = --disable ] && ! grep -v -q -e "--noproxy \*" "${CURL_LOG}"; then
  passed=$((passed + 1))
else
  fail 'every probe ignores curlrc and environment proxies'
fi

run DOCKER_FAIL=build DOCKER_STATUS=17 bash "${SMOKE}"
expect_status 'a failed build keeps its status' 17
expect_full_cleanup 'a failed build'
expect_no_call 'a failed build removes no network it never created' '^network rm'
expect_no_leftovers 'a failed build'

run DOCKER_FAIL='run --rm' DOCKER_STATUS=23 bash "${SMOKE}"
expect_status 'a failed migration keeps its status' 23
expect_full_cleanup 'a failed migration'
expect_call 'a failed migration removes its network' "network rm ${network}"

# A container that fails to start keeps its status, and everything created
# before it still gets removed.
for kind in db api; do
  run DOCKER_FAIL="run --detach --name go-standards-smoke-${kind}-" DOCKER_STATUS=31 bash "${SMOKE}"
  expect_status "a ${kind} container that fails to start keeps its status" 31
  expect_full_cleanup "a ${kind} container that fails to start"
  expect_call "a ${kind} container that fails to start still removes the network" "network rm ${network}"
  expect_no_leftovers "a ${kind} container that fails to start"
done

# Each removal fails alone, so ignoring any one of them shows, and the rest of
# the cleanup still runs after it.
for kind in api db network image; do
  case "${kind}" in
    api) call='container rm --force --volumes go-standards-smoke-api-' ;;
    db) call='container rm --force --volumes go-standards-smoke-db-' ;;
    network) call='network rm' ;;
    image) call='image rm' ;;
  esac
  run DOCKER_FAIL="${call}" DOCKER_ERROR='Error response from daemon: 404 page not found' bash "${SMOKE}"
  smoke_names
  case "${kind}" in
    api) object="container ${api}" ;;
    db) object="container ${db}" ;;
    network) object="network ${network}" ;;
    image) object="image ${tag}" ;;
  esac
  expect_status "a failed ${kind} removal fails the run" "${CLEANUP_FAILED}"
  expect_line "a failed ${kind} removal is named" "could not remove ${object}: Error response from daemon: 404 page not found"
  expect_call "a failed ${kind} removal still removes the image" "image rm --force ${tag}"
  expect_call "a failed ${kind} removal still removes the database" "container rm --force --volumes ${db}"
  expect_call "a failed ${kind} removal still removes the network" "network rm ${network}"
done

for user in nonroot:nonroot 0:0 0 ''; do
  run IMAGE_USER="${user}" bash "${SMOKE}"
  expect_status "an image declaring user '${user}' fails" 1
  expect_line "an image declaring user '${user}' is named" "the image must run as a numeric non-root user, but it declares '${user}'"
  expect_full_cleanup "an image declaring user '${user}'"
done

for body in '{"status":"ok"}invalid' '{"status":"unavailable"}' '"ok"' '' '{"status":"ok"}{"status":"ok"}'; do
  run READY_BODY="${body}" bash "${SMOKE}"
  expect_status "a readiness answer of '${body}' fails" 1
  expect_line "a readiness answer of '${body}' is named" 'the API never reported ready on /health/ready; its log follows'
done
for body in "{\"sta${NUL_MARK}tus\":\"ok\",\"status\":\"ok\"}" "{\"status\":\"ok\"}${NUL_MARK}"; do
  run BODY_NUL=1 READY_BODY="${body}" bash "${SMOKE}"
  expect_status "a readiness answer of '${body}' fails" 1
  expect_line "a readiness answer of '${body}' is named" 'the API never reported ready on /health/ready; its log follows'
done
for code in 302 500; do
  run READY_CODE="${code}" bash "${SMOKE}"
  expect_status "a readiness status of ${code} fails" 1
done
run CURL_FAIL=/health/ready bash "${SMOKE}"
expect_status 'a readiness probe whose transfer fails after a 200 fails' 1
expect_line 'a readiness probe whose transfer fails is named' 'the API never reported ready on /health/ready; its log follows'
expect_no_leftovers 'a failed readiness probe'
run CURL_FAIL=/api/tasks bash "${SMOKE}"
expect_status 'a task read whose transfer fails after a 200 fails' 1
expect_line 'a task read whose transfer fails is named' 'an authenticated read of /api/tasks did not return the seeded tasks (status 200)'

# Each generated body gets its own assignment, so a jq failure stops the suite
# instead of feeding an empty body to a case that expects a rejection.
tasks_object="$(jq -c '.tasks |= (to_entries | map({key: (.key | tostring), value}) | from_entries)' <<< "${TASKS_OK}")"
tasks_short="$(jq -c '.tasks |= .[:1]' <<< "${TASKS_OK}")"
tasks_reversed="$(jq -c '.tasks |= reverse' <<< "${TASKS_OK}")"
for body in "${tasks_object}" '{"tasks":"none"}' '{"tasks":1}' '{"tasks":[null]}' '{"tasks":[]}' 'not json' \
  "${tasks_short}" "${TASKS_OK}trailing" "${tasks_reversed}"; do
  run TASKS_BODY="${body}" bash "${SMOKE}"
  expect_status "a task list of '${body}' fails" 1
done
run BODY_NUL=1 TASKS_BODY="${TASKS_OK}${NUL_MARK}" bash "${SMOKE}"
expect_status 'a task list followed by a NUL fails' 1
run TASKS_CODE=401 bash "${SMOKE}"
expect_status 'an unauthorized task read fails' 1

# The smoke test reads the fixture relative to where it runs, so a directory
# holding only a bad fixture shows each one gets refused.
for fixture in '[]' '{}' '[1]' 'not json' '["a"] {}' '["a"] ["a"]'; do
  mkdir -p "${WORK}/fixture/internal/task/testdata"
  printf '%s\n' "${fixture}" > "${WORK}/fixture/${SEED_FIXTURE}"
  run bash -c 'cd -- "$1" && bash "$2"' fixture "${WORK}/fixture" "${PWD}/${SMOKE}"
  expect_status "a seed fixture of '${fixture}' is refused" "${CLEANUP_FAILED}"
  expect_line "a seed fixture of '${fixture}' is named" "could not read the seed titles from ${SEED_FIXTURE}"
done

# A title holding a backslash escape stays exactly as the fixture spells it.
printf '%s\n' '["tab \\t here", "quote \" here"]' > "${WORK}/fixture/${SEED_FIXTURE}"
escaped_tasks="$(jq -c '{tasks: map({title: ., completed: false}), remaining: length}' "${WORK}/fixture/${SEED_FIXTURE}")"
run TASKS_BODY="${escaped_tasks}" bash -c 'cd -- "$1" && bash "$2"' fixture "${WORK}/fixture" "${PWD}/${SMOKE}"
expect_status 'seed titles holding escapes pass unchanged' 0

mkdir -- "${WORK}/empty"
run --no-path /bin/bash "${SMOKE}"
expect_status 'a missing jq fails before anything runs' "${CLEANUP_FAILED}"
expect_line 'a missing jq is named' 'image smoke test needs jq, which is not installed'
expect_no_call 'a missing jq builds nothing' '^build'

helper_name() {
  container="$(created 's/^run --detach --name \([^ ]*\) .*/\1/p')"
}
run bash "${HELPER}" true
helper_name
expect_status 'a passing command keeps its status' 0
expect_call 'the helper removes the container it started, with its volumes' "rm --force --volumes ${container}"

run bash "${HELPER}" bash -c 'exit 5'
helper_name
expect_status 'a failing command keeps its status' 5
expect_call 'a failing command still removes the container it started' "rm --force --volumes ${container}"

run DOCKER_FAIL='run --detach' DOCKER_STATUS=125 bash "${HELPER}" true
helper_name
expect_status 'a container that fails to start keeps its status' 125
expect_call 'a container that fails to start still gets removed' "rm --force --volumes ${container}"

run DOCKER_FAIL=rm DOCKER_ERROR='Cannot connect to the Docker daemon' bash "${HELPER}" true
helper_name
expect_status 'a failed removal fails the run' "${CLEANUP_FAILED}"
expect_line 'a failed removal is named' "could not remove the test container ${container}: Cannot connect to the Docker daemon"

if [ "${failed}" -ne 0 ]; then
  printf 'docker script tests: %s failed, %s passed\n' "${failed}" "${passed}"
  exit 1
fi
printf 'docker script tests ok: %s passed\n' "${passed}"
