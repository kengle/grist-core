#!/bin/sh
# Shared helpers for the deploy scripts. Sourced, never executed directly.
#
# The image lists live here and nowhere else, so init.sh, build-grist-image.sh and deploy.sh
# cannot drift apart about what this deployment needs.

say() { printf '%s\n' "$*"; }

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

# Every script needs a working docker CLI and daemon; catch that before doing anything else.
require_docker() {
    command -v docker >/dev/null 2>&1 || fail "docker is not on PATH"
    docker info >/dev/null 2>&1 || fail "cannot reach the docker daemon"
}

compose() { docker compose "$@"; }

# Mirror prefix, defaulted the same way init.sh writes it into .env.
deploy_mirror() {
    printf '%s\n' "${DOCKER_HUB_MIRROR:-docker.1panel.live}"
}

# Images the Grist image is built from. gvisor ships as an image too, so building never
# downloads it - the Dockerfile only copies /runsc out of it.
build_base_images() {
    mirror=$(deploy_mirror)
    printf '%s\n' \
        "$mirror/library/node:22-trixie-slim" \
        "$mirror/library/python:3.11-slim-trixie" \
        "$mirror/gristlabs/gvisor-unprivileged:buster"
}

# Images the running stack needs, besides the Grist image itself.
runtime_images() {
    mirror=$(deploy_mirror)
    printf '%s\n' \
        "$mirror/library/caddy:2" \
        "$mirror/authelia/authelia:4.39.28" \
        "$mirror/lldap/lldap:v0.6.3"
}

# Everything init.sh pulls.
all_images() {
    build_base_images
    runtime_images
}

# Fail unless every image named by the arguments is already present locally.
require_images() {
    for image in "$@"; do
        docker image inspect "$image" >/dev/null 2>&1 ||
            fail "missing image $image; run ./init.sh to pull it"
    done
}

# Pull what is missing, leave what is there. Three attempts each, then give up: init.sh is the
# step that is supposed to leave the environment ready, so a silent failure here just moves the
# problem to the build.
pull_missing_images() {
    pulled=0
    present=0
    for image in $(all_images); do
        if docker image inspect "$image" >/dev/null 2>&1; then
            say "  have:   $image"
            present=$((present + 1))
            continue
        fi
        attempt=1
        while [ $attempt -le 3 ]; do
            if docker pull -q "$image" >/dev/null 2>&1; then
                say "  pulled: $image"
                pulled=$((pulled + 1))
                break
            fi
            attempt=$((attempt + 1))
            if [ $attempt -le 3 ]; then sleep 5; fi
        done
        require_images "$image"
    done
    say "  $present already present, $pulled pulled"
}
