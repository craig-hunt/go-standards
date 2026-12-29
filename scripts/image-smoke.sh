#!/usr/bin/env bash
# Builds the application image and runs it the way a deployment would: as a
# numeric non-root user, migrating a throwaway PostgreSQL, then serving until
# the readiness probe answers. Everything it creates gets removed afterward,
# and a removal that fails fails the run.
set -euo pipefail

for tool in curl jq; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "image smoke test needs ${tool}, which is not installed" >&2
    exit 2
  fi
done

readonly postgres_image="${POSTGRES_IMAGE:?POSTGRES_IMAGE must name a Postgres image}"
readonly run_id="$$-${RANDOM}"
readonly tag="go-standards-smoke:${run_id}"
readonly network="go-standards-smoke-${run_id}"
readonly database_container="go-standards-smoke-db-${run_id}"
readonly api_container="go-standards-smoke-api-${run_id}"
readonly database_host="db"
readonly database="demo"
readonly user="demo"
readonly api_port="8080/tcp"
readonly ready_path="/health/ready"
readonly tasks_path="/api/tasks"
readonly attempts=60
readonly request_seconds=5
password="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
readonly password
token="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
readonly token
readonly database_url="postgres://${user}:${password}@${database_host}:5432/${database}?sslmode=disable"
readonly seed_fixture="internal/task/testdata/seed-titles.json"

# The expected titles come from the fixture a Go test holds equal to
# SeedTitles, in the order the API lists them.
# Exactly one JSON document, as Go's json.Unmarshal requires of the same file.
if ! want_titles="$(jq -c -e -n '[inputs] | select(length == 1) | .[0]
    | select(type == "array" and length > 0 and all(type == "string"))' "${seed_fixture}")"; then
  echo "could not read the seed titles from ${seed_fixture}" >&2
  exit 2
fi
readonly want_titles
body="$(mktemp)"
readonly body

# Removes one Docker object, and any failure fails the run. With --force,
# Docker answers success for a container or image that never got created, so
# no error text gets interpreted. A network has no --force, so it gets
# removed only once this run created it.
remove() {
  local kind="$1" output
  shift
  if ! output="$(docker "${kind}" rm "$@" 2>&1)"; then
    echo "could not remove ${kind} ${*: -1}: ${output}" >&2
    return 1
  fi
}

network_created=0
cleanup() {
  local status=$? failed=0
  remove container --force --volumes "${api_container}" || failed=1
  remove container --force --volumes "${database_container}" || failed=1
  if [ "${network_created}" -eq 1 ]; then
    remove network "${network}" || failed=1
  fi
  remove image --force "${tag}" || failed=1
  rm -f -- "${body}" || failed=1
  if [ "${failed}" -ne 0 ]; then
    echo "image smoke test could not remove everything it created (${run_id})" >&2
    exit 2
  fi
  exit "${status}"
}
trap cleanup EXIT

docker build --quiet --tag "${tag}" . >/dev/null

# Kubernetes can enforce runAsNonRoot only against a numeric user, so a name
# such as nonroot, or no user at all, fails here.
image_user="$(docker image inspect --format '{{.Config.User}}' "${tag}")"
if ! [[ "${image_user}" =~ ^[1-9][0-9]*(:[0-9]+)?$ ]]; then
  echo "the image must run as a numeric non-root user, but it declares '${image_user}'" >&2
  exit 1
fi

docker network create "${network}" >/dev/null
network_created=1
docker run --detach --name "${database_container}" --network "${network}" --network-alias "${database_host}" \
  --env "POSTGRES_USER=${user}" \
  --env "POSTGRES_PASSWORD=${password}" \
  --env "POSTGRES_DB=${database}" \
  "${postgres_image}" >/dev/null
for _ in $(seq "${attempts}"); do
  if docker exec "${database_container}" pg_isready --host 127.0.0.1 --username "${user}" --dbname "${database}" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "${database_container}" pg_isready --host 127.0.0.1 --username "${user}" --dbname "${database}" >/dev/null

docker run --rm --network "${network}" --env "DATABASE_URL=${database_url}" \
  --entrypoint /usr/local/bin/migrate "${tag}"

docker run --detach --name "${api_container}" --network "${network}" \
  --env "DATABASE_URL=${database_url}" --env "API_TOKEN=${token}" \
  --publish "127.0.0.1::${api_port}" "${tag}" >/dev/null
host_port="$(docker port "${api_container}" "${api_port}" | head -n 1 | awk -F: '{print $NF}')"

# Writes the body to a file, so jq reads its exact bytes, and prints the
# status code. curl never follows a redirect here, so a 3xx answers with its
# own code and fails. --disable keeps a user's curlrc, which could follow
# redirects, out of the probe, and --noproxy keeps an environment proxy off a
# loopback address.
fetch() {
  curl --disable --silent --noproxy '*' --max-time "${request_seconds}" --output "${body}" --write-out '%{http_code}' "$@"
}

ready=0
for _ in $(seq "${attempts}"); do
  if code="$(fetch "http://127.0.0.1:${host_port}${ready_path}")" && [ "${code}" = 200 ] \
    && jq -e -n '[inputs] | length == 1 and (.[0] | type == "object" and .status == "ok")' \
      "${body}" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1
done
if [ "${ready}" -ne 1 ]; then
  echo "the API never reported ready on ${ready_path}; its log follows" >&2
  docker logs "${api_container}" >&2
  exit 1
fi

# The readiness probe only pings the database, so an authenticated read of the
# seeded tasks is what proves the migrator built the schema and loaded data.
if ! code="$(fetch --header "Authorization: Bearer ${token}" "http://127.0.0.1:${host_port}${tasks_path}")" \
  || [ "${code}" != 200 ] \
  || ! jq -e -n --argjson want "${want_titles}" '[inputs] | length == 1
      and (.[0].tasks | type == "array" and [.[].title] == $want)' "${body}" >/dev/null 2>&1; then
  echo "an authenticated read of ${tasks_path} did not return the seeded tasks (status ${code:-none})" >&2
  exit 1
fi
echo "image smoke test ok: runs as ${image_user}, migrates, serves the seeded tasks, and reports ready"
