# Office Deployment — WorkAdventure self-host

Deployment-readiness review and runbook for hosting WorkAdventure for our office.

**Target (fixed):**

- **Scale:** small, **< 25 concurrent users**
- **Auth:** Google Workspace SSO via OpenID Connect (OIDC)
- **Phase 1 (do first):** get it running **locally** on the operator's machine for testing — Docker Compose, working end-to-end, SSO wired (with a documented `test-login`/anonymous fallback if SSO is awkward locally).
- **Phase 2 (later):** deploy to **AWS via Terraform** — a single small VM (EC2 + Docker Compose) sized for < 25 users. See [`terraform/`](../terraform/).

Everything below is grounded in this repo. File paths are cited so you can verify.

---

## 1. Architecture

WorkAdventure is a set of Node.js services behind a Traefik reverse proxy. The
**production** topology is defined in
[`contrib/docker/docker-compose.prod.yaml`](../contrib/docker/docker-compose.prod.yaml)
and is a **single-domain** install: every service is reached under one hostname
(`https://<DOMAIN>/…`) with Traefik terminating TLS.

| Service | Image | Role | Exposed path |
|---|---|---|---|
| `reverse-proxy` | `traefik:v3.6.1` | TLS termination, routing, Let's Encrypt ACME | `:80`, `:443`, `:50051` (gRPC) |
| `play` | `thecodingmachine/workadventure-play` | Front static files **+ pusher** (WebSocket/HTTP entry point, OIDC login) | `/`, `/ws/` |
| `back` | `thecodingmachine/workadventure-back` | Room state, bubbles, WebRTC signalling | `/api` |
| `map-storage` | `thecodingmachine/workadventure-map-storage` | Stores/serves maps, inline map editor | `/map-storage` |
| `uploader` | `thecodingmachine/workadventure-uploader` | File uploads for chat | `/uploader` |
| `icon` | `matthiasluedtke/iconserver` | Favicon fetcher for embedded iframes | `/icon` |
| `redis` | `redis:6` | Scripting-API variables, uploader storage | internal |

> Note: `play` bundles both the **front** (static game assets) and the **pusher**
> (the server that users' browsers connect to over WebSocket, and which drives the
> OIDC flow). There is no separate `front`/`pusher` container in production —
> see the single `play` service in `docker-compose.prod.yaml:31`.

### What is *not* in the default prod stack (and why it matters for us)

The production compose intentionally leaves these **out of scope** — they are
external services (`docs/others/self-hosting/install.md:79`):

- **Coturn** (TURN/STUN): relays WebRTC when a user's network blocks peer-to-peer.
  Without it, ~15% of users fail to connect audio/video
  (`docs/others/self-hosting/install.md:44`). **Needed for the AWS phase.**
- **LiveKit**: SFU for bubbles with **more than 4 users**. Below that, media is
  peer-to-peer mesh. The cutoff is `MAX_USERS_FOR_WEBRTC` (default **4** —
  `back/src/Enum/EnvironmentVariable.ts:74`, consumed in
  `back/src/Model/CommunicationManager.ts:135`). **Optional for us — see Sizing.**
- **Jitsi**: legacy large-room video, being replaced by LiveKit. We can skip it
  for a fresh install (`docs/others/self-hosting/install.md:48`).
- **Synapse (Matrix)**: persistent chat / offline messaging. Optional. Chat still
  works in-session without it; only cross-bubble/offline persistence needs it.

### < 25-user single-host topology

For the office we run the **entire prod compose on one VM**. WorkAdventure's own
services are light — the maintainers note a 2 vCPU / 4 GB box serves up to ~300
concurrent users for the *core* stack (`contrib/docker/README.md:11`). The heavy
part is always media relay (Coturn/LiveKit), not the app.

```
                    ┌──────────────────────── one VM ─────────────────────────┐
   Browser ──443──▶ │ Traefik ─┬─▶ play (front+pusher) ─┬─▶ back ─▶ redis      │
   (WebRTC P2P      │          ├─▶ map-storage           └─▶ map-storage        │
    or via TURN)    │          ├─▶ uploader                                     │
                    │          └─▶ icon                                         │
                    │ coturn (TURN/STUN, host network) ◀── WebRTC relay ────────│
                    └──────────────────────────────────────────────────────────┘
                          │
   Google Workspace ◀─────┘  (OIDC: authorize + token + userinfo)
```

---

## 2. Phase 1 — Local run on the operator's machine

Goal: a working end-to-end instance on `localhost`, then wire Google SSO (or fall
back to the built-in anonymous/test login).

There are two ways to run locally. **Pick 1a for the fastest path to "it works".**

### 1a. Quick local run (dev compose, mock SSO) — recommended first

The repo's default [`docker-compose.yaml`](../docker-compose.yaml) is a **development**
stack (source-mounted, `npm run dev`, hot reload) that ships with a **mock OIDC
server** (`oidc-server-mock`, `docker-compose.yaml:382`) and self-signed
`*.workadventure.localhost` routing. This is the fastest way to see the product
and to exercise the SSO code path **without touching Google**.

```bash
# from the repo root
cp .env.template .env          # dev defaults are fine to start
docker compose up -d           # first run pulls images + builds; give it a few minutes
docker compose logs -f play    # wait for the pusher/front to come up
```

Then browse to **http://play.workadventure.localhost** (Traefik aliases the
`*.workadventure.localhost` hostnames — `docker-compose.yaml:22-32`; they resolve
to `127.0.0.1` on most systems, otherwise add them to `/etc/hosts`).

- **Mock SSO test users** (from `docker-compose.yaml:416`): `User1` / `pwd`
  (tagged `admin`) and `User2` / `pwd` (tagged `member`). The dev stack points
  `OPENID_CLIENT_ISSUER` at the mock server (`docker-compose.yaml:83`), so the
  full authorization-code + PKCE flow runs locally.
- **Anonymous / test-login fallback:** the dev stack leaves `DISABLE_ANONYMOUS`
  empty, so you can also just enter as a guest — no IdP needed. This is the
  documented fallback if SSO is awkward locally.

> This dev stack is for testing only. It mounts source, runs unminified dev
> builds, and uses hard-coded secrets. **Do not expose it.**

### 1b. Local run of the *production* stack (rehearse the real deploy)

To validate the exact artifact we ship to AWS, run the prod compose locally with
`DOMAIN=workadventure.localhost`. This confirms our `.env` before Phase 2.

```bash
mkdir -p ~/wa-local && cd ~/wa-local
cp <repo>/contrib/docker/docker-compose.prod.yaml docker-compose.yaml
cp <repo>/contrib/docker/.env.prod.template .env
```

Minimum edits to `.env` to boot (`contrib/docker/README.md:74`):

```bash
VERSION=v1.31.0                 # pin a real release tag, NOT "master" (see §5)
SECRET_KEY=$(openssl rand -hex 32)
DOMAIN=workadventure.localhost
ACME_EMAIL=it@ourcompany.com    # ignored locally; required by the compose var
HTTP_PORT=80
HTTPS_PORT=443
# map-storage needs at least one auth strategy (default is Basic):
MAP_STORAGE_AUTHENTICATION_USER=admin
MAP_STORAGE_AUTHENTICATION_PASSWORD=$(openssl rand -hex 16)
START_ROOM_URL=/_/global/workadventure.github.io/map-starter-kit/office.tmj
```

> TLS locally: Traefik in the prod compose forces an HTTP→HTTPS redirect and tries
> to issue a Let's Encrypt cert (`docker-compose.prod.yaml:11,16-18`). Against
> `*.localhost` that will fail, so the browser sees a self-signed/invalid cert —
> click through it. This is expected locally; real certs come in Phase 2 with a
> public DNS name. If the redirect is annoying, use stack **1a** for day-to-day
> local testing and reserve **1b** for a final pre-flight of the `.env`.

Bring it up and verify:

```bash
docker compose up -d
docker compose ps            # every container should be "running"/"healthy"
docker compose logs -f play
```

**Verify checklist:**

1. `https://workadventure.localhost/` loads the game and you can walk around.
2. Two browser tabs (or two people) can see each other and start audio/video in a bubble.
3. `https://workadventure.localhost/map-storage/` prompts for the Basic-auth
   credentials you set (`contrib/docker/README.md:161`).

### 1c. Wiring Google Workspace SSO

WorkAdventure speaks standard **OIDC Authorization Code flow with PKCE**
(`docs/others/self-hosting/openid.md:5`). Google Workspace is a compliant provider,
so this is a config-only exercise.

**Step 1 — Create the OAuth client in Google Cloud Console** (in a project owned
by our Workspace org):

1. *APIs & Services → OAuth consent screen*: set **User type = Internal**. This is
   how we restrict access to **our domain** — an Internal app only authenticates
   users in our Workspace organization. (WorkAdventure has no native `hd`/hosted-
   domain filter — the authorization request is built in
   `play/src/pusher/services/OpenIDClient.ts:98` and does not send `hd` — so the
   **Internal consent screen is our domain restriction**.)
2. *Credentials → Create credentials → OAuth client ID → Web application*.
3. **Authorized redirect URI** — this must **exactly** match what the pusher
   sends. The pusher derives it as the raw string `PUSHER_URL + "/openid-callback"`
   with no normalization (`play/src/pusher/enums/EnvironmentVariable.ts:63`), and
   Google does exact-string matching on redirect URIs.

   ⚠️ **Trailing-slash gotcha (grounded, will bite you):** the stock prod compose
   sets `PUSHER_URL=https://${DOMAIN}/` **with a trailing slash**
   (`docker-compose.prod.yaml:40`). Concatenated with `/openid-callback` that
   yields `https://<domain>//openid-callback` — a **double slash** — which Google
   will reject as a mismatch. **Fix:** override `PUSHER_URL` to drop the trailing
   slash so the redirect URI is clean. Add to your `.env` and reference it, or edit
   the `play` service line, so `PUSHER_URL=https://<domain>` (no trailing `/`).
   Then register:
   - **Local (1b):** `https://workadventure.localhost/openid-callback`
   - **AWS (Phase 2):** `https://<our-domain>/openid-callback`
   - (If you keep the stock trailing slash instead, you must register the literal
     double-slash `https://<our-domain>//openid-callback` — cleaner to fix the var.)
   - Add `https://<domain>/logout-callback` too if you set an OIDC logout redirect
     (`EnvironmentVariable.ts:64`; same trailing-slash rule applies).
4. Note the generated **Client ID** and **Client secret**.

**Step 2 — Set these in `.env`:**

```bash
OPENID_CLIENT_ISSUER=https://accounts.google.com
OPENID_CLIENT_ID=<client-id>.apps.googleusercontent.com
OPENID_CLIENT_SECRET=<client-secret>
# Google's userinfo exposes 'email', 'name', 'given_name', etc.
# 'email' and 'openid' are REQUIRED or the pusher throws (OpenIDClient.ts:76):
OPENID_SCOPE=openid email profile
# Google has no 'preferred_username'/'username' claim, so pick one that exists:
OPENID_USERNAME_CLAIM=name          # or 'email'
OPENID_PROMPT=select_account        # nicer Google UX (or 'login' to force re-auth)
# Require login (no guests) once SSO works:
DISABLE_ANONYMOUS=true
OPID_WOKA_NAME_POLICY=allow_override_opid   # prefill name from Google, user may edit
```

`OPENID_CLIENT_ISSUER=https://accounts.google.com` works because the pusher does
OIDC discovery against it (`OpenIDClient.ts:33`), reading Google's
`.well-known/openid-configuration`.

**Step 3 — restrict the map editor to staff** (optional but recommended). With
OIDC + the `email` scope you can allowlist editors
(`contrib/docker/.env.prod.template`, `docs/.../env-variables.md:104`):

```bash
MAP_EDITOR_ALLOW_ALL_USERS=false
MAP_EDITOR_ALLOWED_USERS=alice@ourcompany.com,bob@ourcompany.com
```

**Step 4 — restart and test:** `docker compose up -d` then open `/` — you should be
bounced to Google, and after consent land back in the map. If a Google login
loops or 400s, it is almost always a **redirect-URI mismatch** — recheck it byte
for byte against Step 1.3.

**Fallback:** if you don't want to register a Google client just to test locally,
leave the `OPENID_*` vars empty and keep `DISABLE_ANONYMOUS=false`. Users enter a
name and play as guests. Or use dev stack **1a** with its bundled mock IdP. Switch
to real Google SSO only for the AWS deploy.

---

## 3. Sizing for < 25 concurrent users

The app tier is cheap; media relay is what scales. For our office:

| Resource | Recommendation | Rationale |
|---|---|---|
| **vCPU** | 2 | Core stack (traefik+play+back+map-storage+redis+icon+uploader) is light; maintainers cite 2 vCPU / 4 GB → ~300 users for the *core* (`contrib/docker/README.md:11`). |
| **RAM** | 4 GB (2 GB is a hard floor) | Seven Node/Redis/Traefik containers. 4 GB leaves headroom for co-located Coturn. |
| **Disk** | 20–30 GB SSD | OS + Docker images (~2–3 GB) + `redisdata`/`map-storage-data` volumes (`docker-compose.prod.yaml:330`) + Let's Encrypt state. Maps are small. |
| **Bandwidth** | see below | Dominated by video; scales with concurrent talkers, not total users. |

**AWS pick:** **`t3.medium`** (2 vCPU / 4 GB) as the default; `t3.small` (2 GB) is a
tolerable minimum if we co-locate nothing heavy. This is the Terraform default in
Phase 2 (overridable via `instance_type`).

### WebRTC / video math

- Media is **peer-to-peer mesh up to `MAX_USERS_FOR_WEBRTC` (4) per bubble**
  (`back/src/Model/CommunicationManager.ts:135`). In mesh, **each participant**
  up/downloads one stream per peer. Default recommended video bitrate is
  ~600 kbit/s, screen-share ~1000 kbit/s
  (`contrib/docker/.env.prod.template` `PEER_VIDEO_RECOMMENDED_BANDWIDTH=600`).
  A 4-person bubble ≈ each user sends ~1.8 Mbit/s (3 peers) and receives ~1.8
  Mbit/s. **This traffic is peer-to-peer and does not hit the server** unless it
  is relayed through Coturn.
- **Bubbles > 4 users** require **LiveKit**, which the office can add later. For
  <25 people who mostly meet in small clusters, P2P mesh (bubbles ≤4) covers the
  common case; keep `MAX_PER_GROUP=4` unless/until LiveKit is deployed
  (raising it without LiveKit degrades quality — noted in `.env.prod.template`).
- **Coturn bandwidth:** for users whose networks block P2P, their streams relay
  through Coturn on the VM. Worst case (all ~25 users behind strict NAT, all on
  camera) is the sizing ceiling: budget ~2 Mbit/s per relayed stream in each
  direction. Realistically a fraction relay; a 100–250 Mbit/s VM NIC is ample for
  <25 users. AWS `t3.medium` sustains well beyond this.

---

## 4. TLS, domain, WebRTC/TURN (Coturn) — for the AWS phase

Not needed locally; **required** for the public office deployment.

### TLS + domain

- **A public DNS A-record is mandatory.** WebRTC-over-TURNS requires a valid HTTPS
  cert, which can only be issued for a domain name, not a bare IP
  (`contrib/docker/README.md:17`). Point e.g. `work.ourcompany.com` at the VM's
  Elastic IP.
- Traefik auto-issues Let's Encrypt certs via the **HTTP-01 challenge**
  (`docker-compose.prod.yaml:16-18`), storing them in
  `${DATA_DIR}/letsencrypt/acme.json`. This just works once ports 80/443 are open
  and DNS resolves. Set `ACME_EMAIL` for renewal warnings.

### Coturn (TURN/STUN)

Co-locate a Coturn container on the same VM for the office (simplest for <25).
Configure in `.env` (`contrib/docker/.env.prod.template` Turn/Stun section):

```bash
TURN_SERVER=turn:work.ourcompany.com:3478,turns:work.ourcompany.com:5349
STUN_SERVER=stun:stun.l.google.com:19302   # public STUN is fine
# Prefer a static secret over user/pass (credentials aren't shipped to the browser):
TURN_STATIC_AUTH_SECRET=$(openssl rand -hex 32)
```

> **Upgrade note (v1.27.3+):** `TURN_STATIC_AUTH_SECRET` now lives on the **play**
> service, not `back` (`UPGRADE.md`). The prod compose already places it correctly
> (`docker-compose.prod.yaml:45`).

### Ports / AWS security-group rules

| Port | Proto | Source | Purpose |
|---|---|---|---|
| 22 | TCP | **admin IP/CIDR only** | SSH |
| 80 | TCP | 0.0.0.0/0 | HTTP (ACME challenge + redirect to 443) |
| 443 | TCP | 0.0.0.0/0 | HTTPS (app + WebSocket) |
| 3478 | TCP+UDP | 0.0.0.0/0 | Coturn TURN/STUN (if co-located) |
| 5349 | TCP+UDP | 0.0.0.0/0 | Coturn TURN over TLS (TURNS) |
| 49152–65535 | UDP | 0.0.0.0/0 | Coturn media relay range (narrow this to a smaller configured range, e.g. 49160–49200, and match Coturn's `--min-port/--max-port`) |
| 50051 | TCP | **restricted / omit** | Room API gRPC — only open if we use the Room API; else leave closed (`docker-compose.prod.yaml:25`). |

The Terraform in Phase 2 encodes exactly these rules, with SSH and the Room API
gated behind variables.

---

## 5. Ops

### Version pinning (do this first, always)

Set `VERSION` to a real release tag, **never leave it at `master`**
(`contrib/docker/README.md:117`). `master` drifts and will eventually need env/
container changes the pinned compose file doesn't have. The compose file and the
`VERSION` must come from the **same** release tag. Browse tags at
<https://github.com/workadventure/workadventure/releases>.

### Backups

Persistent state lives in two Docker volumes (`docker-compose.prod.yaml:330`) plus
the ACME store:

- `map-storage-data` — **the maps** (the thing you can't recreate). Back this up.
- `redisdata` — Scripting-API variables; nice to keep, not catastrophic to lose.
- `${DATA_DIR}/letsencrypt/acme.json` — certs; regenerated automatically if lost.

Simple nightly backup (cron on the VM):

```bash
docker run --rm -v wa_map-storage-data:/data -v /backup:/backup alpine \
  tar czf /backup/maps-$(date +%F).tgz -C /data .
```

(Volume name is prefixed by the compose project directory — check `docker volume ls`.)

### Upgrades

Follow `UPGRADE.md` + `contrib/docker/README.md:219`:

```bash
# download the docker-compose.prod.yaml for the new tag, replace it, then:
# edit .env -> VERSION=<new-tag>, read that release's upgrade notes, then:
docker compose up -d --force-recreate
```

Read the release notes each time — upgrades occasionally add a required env var.
Roughly monthly cadence (`docs/others/self-hosting/install.md:17`).

### Monitoring

- **Health:** `docker compose ps` (all containers `running`); `docker compose logs -f`.
- **Metrics:** set `PROMETHEUS_AUTHORIZATION_TOKEN` to expose `/metrics` (Bearer-auth)
  for Prometheus scraping (`.env.prod.template` Prometheus section). Optional for us.
- **Security notices:** set `ENABLE_TELEMETRY=true` + `SECURITY_EMAIL=` to be
  emailed if our version has a known CVE (`.env.prod.template`).

### Gotchas

- **WebSocket stickiness:** the `/ws/` route uses a sticky affinity cookie
  (`docker-compose.prod.yaml:149`). Irrelevant with one `play` replica, but don't
  strip it if we ever scale out.
- **Map-editor auth:** access to `/map-storage/` is a single Basic-auth
  credential hard-coded in `.env` (`contrib/docker/README.md:165`) — keep it
  secret; it is *not* tied to Google SSO.
- **`START_ROOM_URL`** must point at a real map or users land on a 404. The
  template default is the public `map-starter-kit` office map; replace with our
  own uploaded map once we have one.
- **Anonymous access:** don't flip `DISABLE_ANONYMOUS=true` until SSO is verified
  working, or you'll lock everyone (including yourself) out. The `POST /anonymLogin`
  endpoint returns **403** once anonymous is disabled
  (`play/src/pusher/controllers/AuthenticateController.ts:522`).
- **Periodic re-auth with Google:** on every reconnect the pusher re-validates the
  user's OIDC access token against the provider's userinfo endpoint (`/me` →
  `AuthenticateController.ts:235`). Google access tokens expire after ~1 hour, so
  long-idle sessions may be asked to re-authenticate. This is inherent to WA's
  token re-check, not a misconfiguration.
- **No email-domain check in WA:** the self-hosted build authenticates *any* user
  the IdP accepts — there is no email-domain or `hd` filter in the callback
  (`AuthenticateController.ts:296`). The **Internal** Google consent screen is what
  keeps it to our org; don't rely on WA to enforce the domain.

---

## 6. Risks / open questions

1. **Group meetings > 4 people.** Without LiveKit, bubbles are capped at 4 for
   good quality. If the office regularly does all-hands or 5+ person huddles in-
   world, we need to stand up LiveKit (separate concern; heavier box or separate
   host). **Decision needed:** is ≤4-person mesh acceptable for v1?
2. **Coturn on the same VM vs. separate.** Co-locating is simplest for <25 users
   and is what the Terraform assumes. If relayed video load is higher than
   expected, split Coturn onto its own instance. Low risk at our scale.
3. **Single VM = single point of failure.** Acceptable for an internal office
   tool; no HA in this design. Backups (above) cover data loss; a VM outage means
   downtime until restart/restore.
4. **`OPENID_USERNAME_CLAIM` choice.** Google has no `username`/`preferred_username`
   claim; we set `name` (or `email`). Confirm which reads best in-world after a
   test login.
5. **Chat persistence.** Synapse/Matrix is omitted. In-session chat works;
   offline/cross-bubble history does not. **Decision needed:** do we want
   persistent chat (adds a Synapse deploy)?
6. **Map authoring workflow.** Maps are uploaded to `map-storage` (Basic auth) or
   built with the inline editor (gated by `MAP_EDITOR_ALLOWED_USERS`). Decide who
   owns the office map and how it's version-controlled.
7. **VERSION to pin.** Confirm the exact release tag to deploy; this doc uses
   `v1.31.0` as a placeholder in examples — verify against the releases page and
   pin the same tag in both `.env` and the downloaded `docker-compose.prod.yaml`.

---

## Appendix — file map (where things live in this repo)

- Production stack: [`contrib/docker/docker-compose.prod.yaml`](../contrib/docker/docker-compose.prod.yaml)
- Production env template: [`contrib/docker/.env.prod.template`](../contrib/docker/.env.prod.template)
- Prod install guide: [`contrib/docker/README.md`](../contrib/docker/README.md)
- Dev stack (+ mock OIDC): [`docker-compose.yaml`](../docker-compose.yaml)
- Self-hosting docs: [`docs/others/self-hosting/`](others/self-hosting/) —
  `install.md`, `openid.md`, `env-variables.md`, `recording.md`, `matrix.md`
- OIDC redirect/callback + claims: `play/src/pusher/enums/EnvironmentVariable.ts:63`,
  `play/src/pusher/services/OpenIDClient.ts`
- WebRTC/LiveKit cutoff: `back/src/Enum/EnvironmentVariable.ts:74`,
  `back/src/Model/CommunicationManager.ts:135`
- TURN migration note: [`UPGRADE.md`](../UPGRADE.md)
- **Phase 2 AWS Terraform:** [`terraform/`](../terraform/)
</content>
</invoke>
