#!/usr/bin/env bash
# Runs ON THE SERVER, in /opt/app. Switches the app to a new image and rolls
# back automatically if the new version doesn't become healthy.
#
# Usage: deploy.sh <image> <tag> [registry-user]
#   image          e.g. ghcr.io/you/deploy-demo
#   tag            e.g. sha-1a2b3c4 (CI tags every image with its commit)
#   registry-user  optional: read a registry token from stdin and log in just
#                  for this deploy. CI does this, so no password stays on the server.
set -euo pipefail

usage="Usage: deploy.sh <image> <tag> [registry-user]"
IMAGE="${1:?$usage}"
TAG="${2:?$usage}"
REGISTRY_USER="${3:-}"

# Refuse odd input: these values end up in .env and in commands.
[[ "$IMAGE" =~ ^[a-z0-9][a-z0-9._/:-]*$ ]] || { echo "Invalid image name: $IMAGE" >&2; exit 2; }
[[ "$TAG" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || { echo "Invalid tag: $TAG" >&2; exit 2; }

cd "$(dirname "$0")"
ENV_FILE=.env
[ -f "$ENV_FILE" ] || { echo "No $ENV_FILE in $(pwd). Run setup-server.sh first." >&2; exit 1; }

get_var() { sed -n "s/^$1=//p" "$ENV_FILE"; }
set_var() { # set_var NAME VALUE: update NAME in .env, or add it
  if grep -q "^$1=" "$ENV_FILE"; then
    sed -i "s|^$1=.*|$1=$2|" "$ENV_FILE"
  else
    echo "$1=$2" >>"$ENV_FILE"
  fi
}

PORT=$(get_var APP_PORT)
PORT="${PORT:-8000}"

healthy() { # Is the app up and connected to its database?
  local body
  body=$(curl -fsS --max-time 5 "http://127.0.0.1:$PORT/health") || return 1
  [[ "$body" == *'"status":"ok"'* ]]
}

start() { # start IMAGE TAG: run that version and wait until it's healthy
  set_var APP_IMAGE "$1"
  set_var APP_TAG "$2"
  docker compose up --detach --wait --wait-timeout 90 && healthy
}

OLD_IMAGE=$(get_var APP_IMAGE)
OLD_TAG=$(get_var APP_TAG)

if [ -n "$REGISTRY_USER" ]; then
  REGISTRY="${IMAGE%%/*}" # e.g. ghcr.io
  docker login "$REGISTRY" --username "$REGISTRY_USER" --password-stdin
  trap 'docker logout "$REGISTRY" >/dev/null 2>&1 || true' EXIT
fi

echo "==> Pulling $IMAGE:$TAG"
docker pull "$IMAGE:$TAG"

echo "==> Starting $TAG (running before: ${OLD_TAG:-nothing})"
if start "$IMAGE" "$TAG"; then
  echo "==> Deployed $TAG"
  # Remove unused images older than a week. Recent ones stay for quick rollbacks.
  docker image prune --all --force --filter "until=168h" >/dev/null || true
  exit 0
fi

echo "!!! $TAG did not become healthy. Its logs:" >&2
docker compose logs --tail 40 app >&2 || true

if [ -n "$OLD_TAG" ]; then
  echo "==> Rolling back to $OLD_TAG" >&2
  if start "$OLD_IMAGE" "$OLD_TAG"; then
    echo "==> Rolled back. $OLD_TAG is running again." >&2
  else
    echo "!!! Rollback failed too. Check the server: docker compose ps" >&2
  fi
fi
exit 1
