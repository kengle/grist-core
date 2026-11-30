# deploy/ — Grist with Caddy, Authelia (LLDAP backed), and the built-in MCP bridge

One image runs two processes: the Grist server and `apps/mcp-bridge` on `127.0.0.1:8765`.
Caddy is the only public entry; Authelia does single sign-on with forward auth against LLDAP;
`/mcp*` goes straight to the bridge, which forwards `Authorization: Bearer <Grist API key>` to Grist and leaves permissions to Grist.

The compose project is fixed to `grist`, and the four containers are named `grist`, `grist-lldap`,
`grist-authelia`, `grist-caddy`. Caddy's local CA lives in the `grist-caddy-data` volume, whose name is
pinned so a project rename never rotates the CA.

Prerequisites: Docker + Compose, a host name that resolves to this machine (a DNS A record, or
Caddy's self-signed CA you trust), and a free port 443, unless you set `PUBLIC_PORT` to something else.

## Edition: community only

This deployment builds and runs the community edition, on purpose. Three things enforce it:

| Where | Setting | Effect |
|---|---|---|
| `compose.yml` | no `additional_contexts` for `grist` | Dockerfile's `ext` stage stays the empty scratch stub, so no extension code is compiled |
| `grist.env` | `GRIST_SERVER_EDITION=community` | `getCreate()` returns `CoreCreate`, not `EnterpriseCreate` |
| `grist.env` | `GRIST_EXT_FULL_EDITION_BASE_URL=` (empty) | disables the "switch to full edition" download; leaving it unset would fall back to grist-static.com |

Never set `GRIST_FORCE_ENABLE_ENTERPRISE`, and never pass `--build-context=ext=...`. Both would
re-enable the full edition.

`BUILD_PYODIDE_SANDBOX=0` in `compose.yml` also skips the pyodide package download, since this
deployment uses the gvisor sandbox (`GRIST_SANDBOX_FLAVOR=gvisor`).

If you build locally rather than through compose, note that `yarn install`'s postinstall downloads the
full edition into `ext/` by default. Run `yarn run set-community-edition` once (it writes
`grist-edition` and removes `ext/`), or export `GRIST_EDITION=community`, before building.

## Build mirrors: every source is domestic

All build inputs go through mainland mirrors. Override any of them in `deploy/.env` without touching
`compose.yml` or the `Dockerfile`:

| Variable | Default | Covers |
|---|---|---|
| `DOCKER_HUB_MIRROR` | `docker.1panel.live` | base images, runtime images, gvisor, lldap, authelia, caddy |
| `NPM_REGISTRY` | `https://registry.npmmirror.com` | yarn and npm packages, including lockfile tarball URLs |
| `PIP_INDEX` | `https://pypi.tuna.tsinghua.edu.cn/simple` | python packages for the data-engine sandbox |
| `APT_MIRROR` | `mirrors.tuna.tsinghua.edu.cn` | debian packages in the runtime image |

`compose.yml` applies the first one to every `image:` and passes all four to the `grist` build as
`--build-arg`, so a plain `./deploy.sh` needs no extra flags.

`deploy.sh` pulls the six images it needs one at a time, with three attempts each, before Compose
starts. BuildKit asks for all base-image metadata at once and the registry mirrors answer that burst
with 403 Forbidden; pulling sequentially first sidesteps it, and images already present are skipped.

Notes on the choices:

- The registry mirror has to carry `gristlabs/gvisor-unprivileged`, which the DaoCloud mirror refuses
  (it enforces an allowlist). Verify that image separately before switching mirrors, and keep in mind
  these proxies come and go: `dockerproxy.net` worked during testing and then started timing out.
- The yarn and npm steps rewrite registry hosts inside `yarn.lock`, `package.json` and
  `package-lock.json`, not just pass `--registry`. Several dependencies are pinned to absolute tarball
  URLs (for example the `ip` replacement), and those would otherwise still hit npmjs. The `package.json`
  rewrite is required because a lock entry key must keep matching its spec under `--frozen-lockfile`.
- `ext/` is never downloaded in this path, so the grist-static.com extension endpoint is unused.

```sh
GRIST_SITE_DOMAIN=g.example.org ./deploy.sh        # PUBLIC_PORT defaults to 443
```

`deploy.sh` runs `init.sh` (secrets and configuration, never overwriting), starts LLDAP, creates the
bind account with `bootstrap.sh`, then starts everything else. With a prebuilt image, set
`GRIST_IMAGE=your/image:tag` to skip the local build; otherwise the image is built from the repository root.

`deploy.sh` also finishes Grist's first-run setup: `init.sh` fixes a `GRIST_BOOT_KEY` and an
`GRIST_SITE_DOMAIN` and `GRIST_ADMIN_EMAIL`, and `deploy.sh` posts them to
`/boot/login`. Caddy lets `/boot*` through without forward auth, the boot key being the gate.

Once that call succeeds, `deploy.sh` deletes the boot key and restarts Grist. It has to clear both
halves: the `GRIST_BOOT_KEY` environment variable, and the key Grist generates for itself into the
activation row (`ActivationsManager.current`). Leaving either in place keeps a login bypass alive at
`/boot`, which Caddy serves to anyone. Re-running `deploy.sh` after that finds no key and skips the
step. To get the boot key back, add `GRIST_BOOT_KEY=<any long secret>` to `grist.env` and run
`docker compose up -d grist`.

After that, `deploy.sh` makes sure an org with the domain `templates` exists, because `grist.env`
sets `GRIST_TEMPLATE_ORG=templates`. Grist reads that value from the environment, so it does not care
whether the org exists yet, but the templates page does: until the org exists, the page has nothing to
list. The org starts empty, so `/p/templates` reads "no templates" until someone adds documents and
shares them publicly. The org-level `everyone@` grant is refused by Grist, so public sharing has to be
set per document. A re-run finds the org and skips creating it.

Any `*.grist` file placed in `deploy/` is then imported into that org, named after the file, and
skipped if a document of that name is already there. The import goes through `POST /api/docs` as a
multipart upload, using the install-admin identity on the container's loopback.

Each newly imported document is then shared with `everyone@getgrist.com` as a viewer, so anyone who
reaches it can read it. A re-run leaves an existing document's sharing alone, so a template someone
deliberately made private stays that way.

The share is per document because Grist refuses an `everyone@` grant on an org ("This user cannot
share with everyone at top level"), and a workspace-level grant does not help either. Note what that
does and does not buy: `/api/templates/`, which the templates page calls, still answers 403 for anyone
who is not a member of the templates org, so the gallery is browsable by the org's members only. Add
people to that org as viewers if they should see it there.

Accounts: LLDAP's own `admin` user is the directory administrator, not a Grist user - do not reuse the
name for a person. `bootstrap.sh` creates `grist-admin` with the email you passed as `GRIST_ADMIN_EMAIL`; its
password is `FIRST_USER_PASSWORD` in `lldap.env`. Grist's install-admin gate compares the request user's
login email with `GRIST_ADMIN_EMAIL` (`InstallAdmin.ts:72-75`), so the first person to sign in must use
exactly that email.

First login: sign in at the app as `grist-admin` (the LLDAP username; its email is `GRIST_ADMIN_EMAIL`). Manage people at `http://127.0.0.1:17170` with `admin` (password `LLDAP_LDAP_USER_PASS` in `lldap.env`),
create your own account and the bind account `svc-authelia` (password `SVC_AUTHELIA_PASSWORD`), put
`svc-authelia` in `lldap_strict_readonly` and yourself in `lldap_admin`. Authelia binds as `svc-authelia`,
so it can read users and groups but change nothing.

MCP clients: create an API key under Account settings / Developer / API Key in Grist, then configure the client with `https://<GRIST_SITE_DOMAIN>/mcp` and:

```json
{
  "headers": {
    "Authorization": "!printf 'Bearer %s' \"$(cat /path/to/grist-api-key)\""
  }
}
```

The key has the same permissions as the account that created it and does not expire. Treat it like a password.

All persistent data sits under `DATA_ROOT` (default `./state`): `state/grist` (documents and
`home.sqlite3`), `state/lldap` (directory), `state/authelia` (its database and keys). Back up with one
archive, `tar -czf backup.tgz -C . state`; point `DATA_ROOT` elsewhere to move it. Restoring the three
directories separately is unsafe: `home.sqlite3`, `users.db` and the documents must come from the same
batch. Keep `.env`, `grist.env`, `lldap.env` out of git (they hold secrets).

Upgrading: `git fetch upstream && git checkout upmain && git merge --ff-only upstream/main
git checkout main && git merge upmain && git push origin main upmain`, then `docker compose up -d --build`;
`deploy/` holds configuration only.

Traps we hit - keep them in mind:
- Changing a user's email means updating `logins.email` in `home.sqlite3`, not `aliases` (that table is for
  document URLs). Any other email is a new user with no access.
- The sandbox runs under gvisor by default: `sandbox/run.sh` checks `runsc` and builds the engine
  checkpoint on first start, which takes tens of seconds longer than `unsandboxed`.
- `GRIST_IGNORE_SESSION=true` makes the identity come from `Remote-Email` only; Grist's `/logout` does not clear its cookie (`FlexServer.ts:2951-2969`), so trusting the cookie leaves you on `@Guest`. This requires Caddy to run `forward_auth` on every page path.
- Grist's first-run gate blocks `/auth/login`, so with forward auth nobody can ever get in
  (`FlexServer.ts:766-787`; `InstallAdmin.ts:33-36`). `init.sh` sets `GRIST_IN_SERVICE=true`, which skips
  that gate.
- Caddy sends an HTML request with no Grist session cookie (`grist_core`, `gristSessions.ts:18`) to
  `/auth/login?next={uri}`, so signing in at Authelia is the only human step. The matcher must exclude
  `/auth*` - redirecting it would loop - and every asset path (`/v/*`, `/assets*`, `/api*`, `/mcp*`,
  `/boot*`, `/authelia*`, `/.well-known*`, forms and download paths), or the app's own requests would be
  redirected. The cookie test needs wildcards: `not header Cookie *grist_core*`.

Details: `DEPLOYMENT.md` (what runs here, step by step) and `LAN-DEPLOY.md` (two ways to reach a LAN).
Client-side setup (hosts entry, trusting Caddy's root CA): see `DEPLOYMENT.md`, section 客户端访问准备.
Managing people (LLDAP UI and GraphQL): see `DEPLOYMENT.md`, section 怎么管人.
To clean up: `docker compose down -v`. No variables needed; `init.sh` is what checks them.
