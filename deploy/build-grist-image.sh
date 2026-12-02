#!/bin/sh
# Build the Grist image on top of the base images init.sh already pulled.
#
# Always a full rebuild: no layer is reused, so a change in the checkout can never be masked by a
# stale layer, and the image is always exactly what is on disk. Nothing is downloaded: the Debian
# and npm packages come from the mirrors configured in .env, and gvisor ships as an image that the
# build only copies /runsc out of.
set -eu

cd "$(dirname "$0")"
. ./common.sh

require_docker

[ -f .env ] || fail ".env is missing; run ./init.sh first"
. ./.env
GRIST_IMAGE=${GRIST_IMAGE:-grist-merged:local}

say "== base images"
require_images $(build_base_images)
say "  all present"

say ""
say "== build $GRIST_IMAGE (full rebuild, no layer cache)"
start=$(date +%s)
compose build --no-cache grist || fail "build failed"
elapsed=$(($(date +%s) - start))

say ""
say "== verify"
docker image inspect "$GRIST_IMAGE" >/dev/null 2>&1 || fail "image $GRIST_IMAGE was not produced"
docker run --rm --entrypoint sh "$GRIST_IMAGE" -c '
    test -f /grist/apps/mcp-bridge/dist/server.js || { echo "the MCP bridge is missing"; exit 1; }
    test -e /grist/ext && { echo "unexpected /grist/ext: this is a community build"; exit 1; }
    exit 0
' || fail "image contents look wrong"

size=$(docker image inspect "$GRIST_IMAGE" --format '{{.Size}}' |
    awk '{printf "%.0f MB", $1 / 1024 / 1024}')
say "  $GRIST_IMAGE ($size), built in ${elapsed}s"

say ""
say "Next step: ./deploy.sh"
