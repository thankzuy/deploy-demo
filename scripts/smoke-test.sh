#!/usr/bin/env bash
# Starts a built image with the production compose file and checks it really
# works end to end: containers healthy, database reachable, pages served.
# CI runs this on every build; locally, run `make smoke`.
#
# Usage: APP_IMAGE=deploy-demo APP_TAG=local scripts/smoke-test.sh
set -euo pipefail

: "${APP_IMAGE:?set APP_IMAGE}" "${APP_TAG:?set APP_TAG}"
export POSTGRES_PASSWORD=smoke-test-only
export APP_PORT="${APP_PORT:-18000}" # not 8000, so it can run next to a local copy

cd "$(dirname "$0")/.."
compose=(docker compose --project-name deploy-demo-smoke --file compose.yaml)
url="http://127.0.0.1:$APP_PORT"

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo "Smoke test FAILED. Recent logs:" >&2
    "${compose[@]}" logs --tail 50 >&2 || true
  fi
  "${compose[@]}" down --volumes >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

expect() { # expect <url> <text>: fail unless the response contains <text>
  local body
  body=$(curl -fsS --max-time 5 "$1") || { echo "Request failed: $1" >&2; return 1; }
  if [[ "$body" != *"$2"* ]]; then
    echo "Expected '$2' from $1, got: ${body:0:300}" >&2
    return 1
  fi
  echo "  ok: $1 contains '$2'"
}

echo "Starting $APP_IMAGE:$APP_TAG with the production compose file..."
"${compose[@]}" down --volumes >/dev/null 2>&1 || true # start from an empty database
"${compose[@]}" up --detach --wait --wait-timeout 90

echo "Checking responses..."
expect "$url/health" '"status":"ok"'
expect "$url/health" "\"version\":\"$APP_TAG\""
expect "$url/" 'id="visits">1<'
expect "$url/" 'id="visits">2<'

echo "Smoke test passed."
