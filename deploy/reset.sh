#!/bin/sh
# Reset this deployment to a clean slate.
#
# Removes: generated configuration, all persistent state, leftover data from
# earlier runs elsewhere on this machine, and the container-side remains.
#
# Nothing is deleted until --yes is passed. Run without arguments first: it
# prints every path and command it would act on.
#
#   ./reset.sh              # dry run, prints the plan
#   ./reset.sh --yes        # delete the deployment and its leftovers
#   ./reset.sh --yes --all  # also drop pulled base images and the build cache
set -eu
cd "$(dirname "$0")"

CONFIRM=
ALL=
for arg in "$@"; do
    case "$arg" in
        --yes) CONFIRM=1 ;;
        --all) ALL=1 ;;
        *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
    esac
done

say() { printf '%s\n' "$*"; }

drop_file() {
    if [ ! -e "$1" ]; then say "  missing, skipped: $1"; return 0; fi
    if [ -z "$CONFIRM" ]; then say "  would remove file: $1"; return 0; fi
    rm -f "$1"; say "  removed file: $1"
}

drop_tree() {
    if [ ! -d "$1" ]; then say "  missing, skipped: $1"; return 0; fi
    if [ -z "$CONFIRM" ]; then
        say "  would remove tree: $1  ($(du -sh "$1" | cut -f1))"
        return 0
    fi
    rm -rf "$1"; say "  removed tree: $1"
}

say "== 1. containers, volumes, networks"
if docker info >/dev/null 2>&1; then
    if [ -n "$CONFIRM" ]; then
        docker compose down -v --remove-orphans 2>/dev/null || true
        # Volume left behind by the pre-rename project name ("deploy").
        docker volume rm deploy_caddy-data 2>/dev/null || true
        say "  compose project down, volumes removed"
    else
        say "  would run: docker compose down -v --remove-orphans"
        say "  would remove volume: deploy_caddy-data (pre-rename leftover, if present)"
    fi
else
    say "  docker not reachable, skipped (start OrbStack and re-run to cover this)"
fi

say ""
say "== 2. generated configuration (deploy/)"
drop_file .env
drop_file grist.env
drop_file lldap.env
drop_file caddy-root.crt

say ""
say "== 3. persistent state (deploy/)"
drop_tree state

say ""
say "== 4. leftover data from earlier runs"
drop_tree "$HOME/workshop/vibe/xx/data"
drop_tree "$HOME/workshop/vibe/xx/grist-core"
drop_tree "$HOME/workshop/vibe/xx/grist"
drop_file "$HOME/.pi-pocket/grist-mcp-secret"

say ""
say "== 5. images built from this repo"
if docker info >/dev/null 2>&1; then
    tags=$(docker images --filter 'reference=grist-merged' --format '{{.Repository}}:{{.Tag}}' 2>/dev/null || true)
    if [ -z "$tags" ]; then
        say "  none found"
    else
        printf '%s\n' "$tags" | while read -r t; do
            [ -n "$t" ] || continue
            if [ -n "$CONFIRM" ]; then
                docker rmi -f "$t" >/dev/null 2>&1 || true
                say "  removed image: $t"
            else
                say "  would remove image: $t"
            fi
        done
    fi
    if [ -n "$ALL" ]; then
        if [ -n "$CONFIRM" ]; then
            docker image prune -a -f >/dev/null 2>&1 || true
            docker builder prune -f >/dev/null 2>&1 || true
            say "  pruned all unused images and the build cache"
        else
            say "  would prune all unused images and the build cache"
        fi
    else
        say "  base images (node/python/caddy/authelia/lldap) kept; add --all to drop them"
    fi
else
    say "  docker not reachable, skipped"
fi

say ""
say "== 6. trusted Caddy roots still in the keychains"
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
say "  (run these after the new CA is exported, not before)"

say ""
say "== next"
say "  1. start the deployment with the values baked into it:"
say "       GRIST_SITE_DOMAIN=<domain> GRIST_ADMIN_EMAIL=<email> ./deploy.sh"
say "  2. export and trust the new Caddy root:"
say "       docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt ./caddy-root.crt"
say "     then install it and delete the old roots listed above"
say "  3. create a Grist API key under Account settings / Developer for MCP clients"
if [ -z "$CONFIRM" ]; then
    say ""
    say "dry run only: nothing was changed. Re-run with --yes to apply."
fi
