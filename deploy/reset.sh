#!/bin/sh
# Wipe this deployment: stop and remove its containers, remove its data, and delete the
# configuration init.sh generated. Never touches images.
#
# Nothing is removed until --yes is passed. Without it, every path and command is printed.
#
#   ./reset.sh        # dry run, prints the plan
#   ./reset.sh --yes  # actually remove it
set -eu

cd "$(dirname "$0")"
. ./common.sh

CONFIRM=
for arg in "$@"; do
    case "$arg" in
        --yes) CONFIRM=1 ;;
        *) fail "unknown argument: $arg" ;;
    esac
done

DATA_ROOT=${DATA_ROOT:-./state}

drop_file() {
    if [ ! -e "$1" ]; then say "  missing, skipped: $1"; return 0; fi
    if [ -z "$CONFIRM" ]; then say "  would remove file: $1"; return 0; fi
    rm -f "$1"
    say "  removed file: $1"
}

drop_tree() {
    if [ ! -d "$1" ]; then say "  missing, skipped: $1"; return 0; fi
    if [ -z "$CONFIRM" ]; then
        say "  would remove tree: $1  ($(du -sh "$1" | cut -f1))"
        return 0
    fi
    rm -rf "$1"
    say "  removed tree: $1"
}

# Compose names this volume after the project; see the pinned project name in compose.yml.
CADDY_VOLUME=grist_caddy-data

say "== 1. containers, networks and volumes"
if docker info >/dev/null 2>&1; then
    if [ -n "$CONFIRM" ]; then
        compose down -v --remove-orphans 2>/dev/null || true
        # `down -v` only removes volumes Compose itself created; one made by hand, or by an older
        # deployment, survives it and keeps the Caddy CA alive across a reset. Remove it by name.
        docker volume rm -f "$CADDY_VOLUME" >/dev/null 2>&1 || true
        say "  containers, network and volumes removed"
    else
        say "  would run: docker compose down -v --remove-orphans"
        say "  would remove volume: $CADDY_VOLUME"
    fi
else
    say "  docker not reachable, skipped"
fi

say ""
say "== 2. configuration written by init.sh"
drop_file .env
drop_file grist.env
drop_file lldap.env
drop_file caddy-root.crt
drop_file "$DATA_ROOT/authelia/configuration.yml"

say ""
say "== 3. data"
drop_tree "$DATA_ROOT"

say ""
say "== 4. trusted Caddy roots still in the keychains"
found=
for kc in /Library/Keychains/System.keychain "$HOME/Library/Keychains/login.keychain-db"; do
    hashes=$(security find-certificate -c "Caddy Local Authority" -a -Z "$kc" 2>/dev/null |
        awk '/SHA-1 hash/ {print $3}' || true)
    for h in $hashes; do
        found=1
        case "$kc" in
            /Library*) say "  sudo security delete-certificate -Z $h $kc" ;;
            *)         say "  security delete-certificate -Z $h $kc" ;;
        esac
    done
done
[ -n "$found" ] || say "  none"
say "  (run these after the next deployment exports its new root, not before)"

say ""
say "== next"
say "  ./init.sh               regenerate configuration and make sure every image is present"
say "  ./build-grist-image.sh  build the Grist image"
say "  ./deploy.sh             start the stack and finish first-run setup"
if [ -z "$CONFIRM" ]; then
    say ""
    say "dry run only: nothing was changed. Re-run with --yes to apply."
fi
