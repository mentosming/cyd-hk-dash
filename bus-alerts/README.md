# bus-alerts — 香港有格 One-Shot KMB Arrival Alert Service (Phase B)

Standalone Node 24 ESM backend service using built-in modules only (`node:http`, `node:https`, `node:http2`, `node:crypto`, `node:sqlite`, `node:test`). Zero external npm dependencies.

## Quick Start

```bash
cd bus-alerts
cp .env.example .env
# Edit .env with local/staging credentials (never commit .env or key files)
npm test
npm start
```

Requires **Node.js >= 24.0.0**.

## Architecture & Guarantees

- **Loopback HTTP by default (`127.0.0.1:8787`)**: Terminate HTTPS at a reverse proxy (Caddy/nginx/Cloudflare Tunnel) in staging and production. Never commit `.env` or provider key files.
- **Trusted Reverse Proxy Rules**: When `TRUSTED_PROXY_IPS` is unset or the peer socket IP is not listed, all `X-Forwarded-For` / `Forwarded` headers are ignored. When the peer IP is trusted, the rightmost untrusted valid IP hop in `X-Forwarded-For` is used for initial-registration IP rate limiting.
- **Auth & Request Hardening**: Every installation authenticates with `Authorization: Bearer <secret>`, strictly validated as a canonical 43-character base64url encoding of 32 random bytes. Only the SHA-256 digest is stored and compared via `crypto.timingSafeEqual`. Endpoints enforce `Content-Type: application/json`, `MAX_BODY_BYTES=16384`, `MAX_CONCURRENT_REQUESTS=128` (`503 server_busy`), `Cache-Control: no-store`, and `X-Content-Type-Options: nosniff`.
- **Rate Limits & Capacity Caps**:
  - Initial registration: `REG_IP_RATE_LIMIT_MAX=20` per `REG_IP_RATE_LIMIT_WINDOW_MS=600000` (10 minutes) per client IP.
  - Per-installation writes (token rotation & alert arming): `INSTALL_RATE_LIMIT_MAX=30` per `INSTALL_RATE_LIMIT_WINDOW_MS=60000` (1 minute).
  - Active & global caps: `MAX_ACTIVE_ALERTS_PER_INSTALL=5` (`429 max_active_alerts`), `MAX_GLOBAL_ACTIVE_ALERTS=10000`, `MAX_INSTALLATIONS=50000`, and `MAX_DISTINCT_ARMED_STOPS=50` (defaults to `MAX_STOPS_PER_TICK`, returning `503 capacity_exceeded` when reached).
- **SQLite Persistence (`node:sqlite`, WAL + `synchronous=FULL`) & Terminal Retention**:
  - Atomic `armed -> sending` claim before any push network call guarantees at-most-one delivery.
  - On process restart, any legacy `sending` row transitions to `failed` (`delivery_unknown_restart`) with no resend.
  - Ambiguous push transport timeouts/errors transition to `failed` (`delivery_unknown`) with no resend.
  - Definite temporary provider rejections (`429`/`500`/`503`) retry with the same stable `delivery_event_id` only while `retryAt < etaAt && retryAt < expiresAt`.
  - Expiry only expires `armed` rows and never wipes an in-flight `sending` row.
  - Terminal alerts (`sent`, `cancelled`, `expired`, `failed`) are retained for idempotency/dedupe for `TERMINAL_ALERT_RETENTION_MS` (default `7` days) and pruned in bounded batches (`RETENTION_PRUNE_BATCH_SIZE=200`); inactive installations with no remaining alert rows are pruned after `INACTIVE_INSTALLATION_RETENTION_MS` (default `90` days). `armed` and `sending` rows are never pruned.
- **KMB Upstream Validation & Normal Poll Cadence**:
  - Arms alerts only after verifying platform push availability (`503 push_unavailable` if the installation's platform provider is not configured), verifying `(stopId, route, direction, serviceType, stopSequence?)` against cached KMB `/route-stop` (without long negative caching of temporarily empty route lists), and resolving authoritative Traditional Chinese `name_tc` via cached `/stop`. Returns `422` for invalid pairs or ambiguous missing `stopSequence`, and `503 upstream_unavailable` if KMB is unavailable.
  - Runs on the normal poll cadence (`POLL_INTERVAL_MS=15000`, no immediate poll bypass on arm), polling each distinct `stopId` at most once per tick under bounded concurrency (`MAX_UPSTREAM_CONCURRENCY=4`) and per-tick stop budget (`MAX_STOPS_PER_TICK=50`), validated at startup so all armed stops fit within the 3-minute minimum lead window.
  - Matches only fresh (`[now - 120s, now + 30s]`), offset-aware ISO-8601 actual ETAs in `(now, now + leadMinutes]` (falling back to top-level `generated_timestamp` when `data_timestamp` is absent), rejecting null ETAs and scheduled operator remarks (`Scheduled Bus`, `原定班次`, `預定班次`, `预定班次`) even when carrying a timestamp. The lead window is not clipped to a notify window.
  - **Scheduled KMB notify window** (`PUT /v1/installations/{installId}/scheduled-alerts/{alertId}`): optional `notify_from` plus `expires_at` as the exclusive `notifyUntil`. Dispatch, claim, retry, and pre-send all stay inside `[notifyFrom, notifyUntil)`, and APNs expiration and FCM TTL also stop at `notifyUntil`. The push payload's `expiresAt` (the tap deadline) is the later of `notifyUntil` and ETA + grace, so a push sent just before the window end still opens the stop. `leadMinutes` defaults to 5. Immediate `PUT /alerts/{alertId}` is unchanged. `GET` and `DELETE` stay on `/alerts/{alertId}`. MTR and other operators are not scheduled in this phase. Existing databases gain nullable `notify_from` in a startup transaction after `PRAGMA table_info`.
- **Push Providers & Graceful Shutdown**:
  - **APNs (`src/providers/apns.js`)**: Official HTTP/2 with persistent session reuse, raw IEEE-P1363 ES256 JWT cached for 45 minutes, `apns-push-type: alert`, `apns-priority: 10`, and short `apns-expiration` honoring `min(stored alert expiresAt, eta + grace)`. Environment (`sandbox` vs `production`) and bundle ID (`com.kmai.hkcardash`) come strictly from server config.
  - **FCM v1 (`src/providers/fcm.js`)**: Service account RS256 OAuth2 token exchange, data-only `HIGH` priority messages with short `android.ttl` and all-string `message.data`. Disables Android tokens on `UNREGISTERED` only.
  - On shutdown (`SIGINT`/`SIGTERM`), the HTTP server stops accepting requests, any active poller tick drains to completion, push providers (including APNs HTTP/2 sessions) close cleanly, and SQLite closes last.

## Configuration

See [.env.example](.env.example) for all environment variables and defaults.

| Variable | Default | Purpose |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8787` | Loopback bind address (terminate HTTPS at reverse proxy) |
| `DB_PATH` | `./data/bus-alerts.sqlite` | SQLite database path |
| `TRUSTED_PROXY_IPS` | *(empty)* | Comma-separated trusted reverse proxy peer IPs |
| `APP_URL_SCHEME` | `hkcardash` | Deep-link URL scheme |
| `POLL_INTERVAL_MS` | `15000` | Normal KMB poll cadence (ms) |
| `ALERT_TTL_MS` | `3600000` | Armed alert lifetime (60 minutes) |
| `MAX_ACTIVE_ALERTS_PER_INSTALL` | `5` | Max concurrent `armed`/`sending` alerts per installation |
| `MAX_GLOBAL_ACTIVE_ALERTS` | `10000` | Global active alert cap |
| `MAX_INSTALLATIONS` | `50000` | Maximum stored installations |
| `MAX_STOPS_PER_TICK` / `MAX_DISTINCT_ARMED_STOPS` | `50` / `50` | Per-tick polled stop budget and distinct armed stop cap |
| `MAX_UPSTREAM_CONCURRENCY` | `4` | Max concurrent KMB `/stop-eta` requests |
| `MAX_CONCURRENT_REQUESTS` / `MAX_BODY_BYTES` | `128` / `16384` | HTTP concurrency cap and JSON body size limit |
| `REG_IP_RATE_LIMIT_MAX` / `_WINDOW_MS` | `20` / `600000` | Initial registration IP rate limit (20 / 10m) |
| `INSTALL_RATE_LIMIT_MAX` / `_WINDOW_MS` | `30` / `60000` | Per-installation write rate limit (30 / 1m) |
| `TERMINAL_ALERT_RETENTION_MS` | `604800000` | Terminal alert retention before batch pruning (7 days) |
| `INACTIVE_INSTALLATION_RETENTION_MS` | `7776000000` | Inactive installation retention before pruning (90 days) |
| `RETENTION_PRUNE_BATCH_SIZE` | `200` | Max rows pruned per retention pass |
| `APNS_ENV` | `sandbox` | `sandbox` (`api.sandbox.push.apple.com`) or `production` (`api.push.apple.com`) |
| `APNS_BUNDLE_ID` | `com.kmai.hkcardash` | APNs `apns-topic` |
| `FCM_ENV` | `staging` | Distinct `staging` or `production` Firebase project config |

## Mobile Client Contract

Exact versioned v1 HTTP requests/responses, APNs/FCM payloads, and deep-link examples are in [docs/contract-v1-examples.md](docs/contract-v1-examples.md).
