#!/bin/sh
# One shot: generate configuration, start LLDAP, create the bind account, finish Grist's
# first-run setup, then start everything. Safe to re-run.
set -eu
cd "$(dirname "$0")"

say() { printf '%s\n' "$*"; }

# Pull each image the build and the stack need, one at a time, before Compose starts. BuildKit asks
# for every base image's metadata at once, and the registry mirrors tend to answer that burst with
# 403 Forbidden; pulling sequentially first keeps the build itself off the network. Images already
# present are skipped, so a rebuild costs nothing.
prepull_images() {
    mirror=${DOCKER_HUB_MIRROR:-docker.1panel.live}
    for image in \
        "$mirror/library/node:22-trixie-slim" \
        "$mirror/library/python:3.11-slim-trixie" \
        "$mirror/gristlabs/gvisor-unprivileged:buster" \
        "$mirror/library/caddy:2" \
        "$mirror/authelia/authelia:4.39.28" \
        "$mirror/lldap/lldap:v0.6.3"; do
        if docker image inspect "$image" >/dev/null 2>&1; then
            say "have: $image"
            continue
        fi
        attempt=1
        while [ $attempt -le 3 ]; do
            if docker pull -q "$image" >/dev/null 2>&1; then
                say "pulled: $image"
                break
            fi
            attempt=$((attempt + 1))
            if [ $attempt -le 3 ]; then sleep 5; fi
        done
        if ! docker image inspect "$image" >/dev/null 2>&1; then
            say "warning: could not pull $image; letting the build try anyway"
        fi
    done
}

./init.sh
. ./.env
prepull_images

docker compose up -d lldap
./bootstrap.sh
docker compose up -d

DATA_ROOT=${DATA_ROOT:-./state}
# grist.env holds values with spaces (GVISOR_FLAGS), so read the two keys instead of sourcing it.
GRIST_BOOT_KEY=$(sed -n 's/^GRIST_BOOT_KEY=//p' grist.env)
GRIST_ADMIN_EMAIL=$(sed -n 's/^GRIST_ADMIN_EMAIL=//p' grist.env)
GRIST_TEMPLATE_ORG=$(sed -n 's/^GRIST_TEMPLATE_ORG=//p' grist.env)
# 443 is implicit in an https URL; any other port has to be spelled out.
URL="https://$GRIST_SITE_DOMAIN"
[ "$PUBLIC_PORT" = "443" ] || URL="$URL:$PUBLIC_PORT"
say "waiting for Grist on $URL ..."
i=0
RESOLVE="--resolve $GRIST_SITE_DOMAIN:$PUBLIC_PORT:127.0.0.1"
while [ $i -lt 90 ]; do
    if curl -fsSk $RESOLVE "$URL/boot" >/dev/null 2>&1; then break; fi
    i=$((i + 1)); sleep 2
done

if [ -z "$GRIST_BOOT_KEY" ]; then
    # Removing the key is what deploy.sh does once setup is done, so a re-run finds it absent.
    say "no GRIST_BOOT_KEY in grist.env: first-run setup is already done and the boot key was"
    say "removed. Skipping /boot/login."
else
    RESPONSE=$(curl -sk $RESOLVE -X POST "$URL/boot/login" \
        -H 'Content-Type: application/json' \
        -d "{\"bootKey\":\"$GRIST_BOOT_KEY\",\"adminEmail\":\"$GRIST_ADMIN_EMAIL\"}" \
        -w '\n%{http_code}' || true)
    CODE=$(printf '%s' "$RESPONSE" | tail -1)
    BODY=$(printf '%s' "$RESPONSE" | sed '$d')
    if [ "$CODE" != "204" ]; then
        say "Grist setup failed: HTTP $CODE"
        say "$BODY"
        say ""
        say "Last lines from the containers:"
        docker compose logs --tail=20 grist caddy 2>&1 || true
        exit 1
    fi
    say "Grist setup complete: install admin is $GRIST_ADMIN_EMAIL"

    # The boot key is a first-install credential: whoever holds it can sign in as the install
    # admin at /boot, and Caddy keeps /boot outside forward auth. Once the admin is set it is
    # only a liability. Clear both halves of it: the activation row carries its own generated
    # key (ActivationsManager.current), so unsetting the environment variable alone would just
    # reveal that one. Re-adding the line to grist.env restores the boot key.
    say ""
    say "removing the boot key ..."
    docker compose exec -T grist curl -sS -f -o /dev/null \
        -X PATCH http://127.0.0.1:8484/api/install/prefs \
        -H 'Content-Type: application/json' \
        -H "Remote-Email: $GRIST_ADMIN_EMAIL" \
        -d '{"envVars":{"GRIST_BOOT_KEY":null}}' \
        || say "  warning: could not clear the stored boot key; remove it from the admin panel"
    grep -v '^GRIST_BOOT_KEY=' grist.env > grist.env.tmp || true
    mv grist.env.tmp grist.env
    chmod 600 grist.env
    docker compose up -d grist >/dev/null
    say "boot key removed: /boot can no longer sign anyone in"
fi

# GRIST_TEMPLATE_ORG names an org by its "domain", which has to exist before the templates page
# can show anything. Create it once; later runs find it and skip. The org starts empty, so the
# page reads "no templates" until someone puts documents in it and shares them publicly.
ensure_template_org() {
    [ -n "$GRIST_TEMPLATE_ORG" ] || return 0
    # Removing the boot key recreates the grist container just above, so wait for its own API to
    # answer before asking it to create anything. On a re-run the container is already up.
    i=0
    while [ $i -lt 60 ]; do
        if docker compose exec -T grist curl -fsS -o /dev/null \
            -H "Remote-Email: $GRIST_ADMIN_EMAIL" \
            http://127.0.0.1:8484/api/orgs 2>/dev/null; then break; fi
        i=$((i + 1)); sleep 2
    done
    docker compose exec -T \
        -e ADMIN_EMAIL="$GRIST_ADMIN_EMAIL" \
        -e TEMPLATE_ORG="$GRIST_TEMPLATE_ORG" \
        grist node -e '
const base = "http://127.0.0.1:8484/api";
const headers = { "Remote-Email": process.env.ADMIN_EMAIL, "Content-Type": "application/json" };
(async () => {
  const orgs = await (await fetch(base + "/orgs", { headers })).json();
  if (orgs.some((o) => o.domain === process.env.TEMPLATE_ORG)) {
    console.log("template org already exists: " + process.env.TEMPLATE_ORG);
    return;
  }
  const resp = await fetch(base + "/orgs", {
    method: "POST",
    headers,
    body: JSON.stringify({ name: "Templates", domain: process.env.TEMPLATE_ORG }),
  });
  if (!resp.ok) {
    console.log("could not create template org: HTTP " + resp.status + " " + (await resp.text()));
    process.exitCode = 1;
    return;
  }
  console.log("created template org: " + process.env.TEMPLATE_ORG);
})();
' || say "  warning: could not create the template org; the templates page will stay empty"
}

say ""
ensure_template_org

# Import every *.grist file sitting next to this script into the template org, so a fresh install
# already has something to show. The name comes from the file name; a doc that is already there is
# left alone, so re-running costs nothing. The import goes through POST /api/docs, which takes a
# multipart upload plus the target workspace.
import_template_docs() {
    [ -n "$GRIST_TEMPLATE_ORG" ] || return 0
    for file in *.grist; do
        [ -e "$file" ] || continue
        name=${file%.grist}
        docker compose cp "$file" grist:/tmp/grist-template-import.grist >/dev/null || {
            say "  warning: could not copy $file into the container"
            continue
        }
        docker compose exec -T \
            -e ADMIN_EMAIL="$GRIST_ADMIN_EMAIL" \
            -e TEMPLATE_ORG="$GRIST_TEMPLATE_ORG" \
            -e DOC_NAME="$name" \
            grist node -e '
const fs = require("fs");
const base = "http://127.0.0.1:8484/api";
const headers = { "Remote-Email": process.env.ADMIN_EMAIL };
const getJson = async (url) => (await fetch(url, { headers })).json();
(async () => {
  const orgs = await getJson(base + "/orgs");
  const org = orgs.find((o) => o.domain === process.env.TEMPLATE_ORG);
  if (!org) {
    console.log("no template org: " + process.env.TEMPLATE_ORG);
    process.exitCode = 1;
    return;
  }
  const workspaces = await getJson(base + "/orgs/" + org.id + "/workspaces");
  const ws = workspaces[0];
  if (!ws) {
    console.log("template org has no workspace");
    process.exitCode = 1;
    return;
  }
  if ((ws.docs || []).some((d) => d.name === process.env.DOC_NAME)) {
    console.log("template already imported: " + process.env.DOC_NAME);
    return;
  }
  const body = new FormData();
  body.append("upload", new Blob([fs.readFileSync("/tmp/grist-template-import.grist")]),
    process.env.DOC_NAME + ".grist");
  body.append("workspaceId", String(ws.id));
  body.append("documentName", process.env.DOC_NAME);
  // Forward-auth identity counts as ambient, not explicit, so Grist asks mutating requests for a
  // header a cross-site form could not set. FormData sets its own Content-Type, so send this one.
  const resp = await fetch(base + "/docs", {
    method: "POST",
    headers: { ...headers, "X-Requested-With": "XMLHttpRequest" },
    body,
  });
  if (!resp.ok) {
    console.log("import failed: HTTP " + resp.status + " " + (await resp.text()).slice(0, 300));
    process.exitCode = 1;
    return;
  }
  const docId = await resp.json();
  // A template is only useful if other people can see it. Grist refuses an everyone@ grant at the
  // org level, so share each document. Applies to the document just imported; a re-run finds it
  // already present and leaves its sharing as it is.
  const shared = await fetch(base + "/docs/" + docId + "/access", {
    method: "PATCH",
    headers: { ...headers, "Content-Type": "application/json" },
    // The public "everyone" identity is a compile-time constant (EVERYONE_EMAIL in
    // app/common/UserAPI.ts), not an environment variable, so it is spelled out here too.
    body: JSON.stringify({ delta: { users: { "everyone@mai-mang.com": "viewers" } } }),
  });
  if (!shared.ok) {
    console.log("imported " + process.env.DOC_NAME + ", but could not share it publicly: HTTP " +
      shared.status + " " + (await shared.text()).slice(0, 300));
    return;
  }
  console.log("imported template and shared it publicly: " + process.env.DOC_NAME);
})();
' || say "  warning: could not import $file"
        docker compose exec -T grist rm -f /tmp/grist-template-import.grist >/dev/null 2>&1 || true
    done
}

say ""
import_template_docs

say ""
say "Done by this script:"
say "  - wrote .env, grist.env, lldap.env and $DATA_ROOT/authelia/configuration.yml"
say "  - created the LLDAP user grist-admin ($GRIST_ADMIN_EMAIL) and added it to lldap_admin"
say "  - created the LLDAP bind user svc-authelia and added it to lldap_strict_readonly"
say "  - completed /boot/login and removed the boot key"
say ""
say "You still need to do:"
say "  - open $URL and sign in with grist-admin (the LLDAP username, not the email; password: FIRST_USER_PASSWORD in lldap.env)"
say "  - change that password at http://127.0.0.1:$LLDAP_WEB_PORT (LLDAP, user grist-admin)"
say "  - add more people at the same page, and put them in lldap_admin if they need admin rights"
say "  - create a Grist API key under Account settings / Developer for MCP clients, and pass it as Authorization: Bearer <key>"
docker compose ps
