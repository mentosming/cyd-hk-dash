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

- **Loopback HTTP by default (`127.0.0.1:8787`)**: Terminate HTTPS at a reverse proxy (Caddy/nginx/Cloudflare Tunnel) in staging and production.
- **Trusted Reverse Proxy Rules**: When `TRUSTED_PROXY_IPS` is unset or the peer socket IP is not listed, all `X-Forwarded-For` / `Forwarded` headers are ignored. When the peer IP is trusted, the rightmost untrusted valid IP hop in `X-Forwarded-For` is used for initial-registration IP rate limiting.
- **Auth**: Every installation authenticates with `Authorization: Bearer <secret>`, strictly validated as a canonical 43-character base64url encoding of 32 random bytes. Only the SHA-256 digest is stored and compared via `crypto.timingSafeEqual`.
- **SQLite Persistence (`node:sqlite`, WAL + `synchronous=FULL`)**:
  - Atomic `armed -> sending` claim before any push network call guarantees at-most-one delivery.
  - On process restart, any legacy `sending` row transitions to `failed` (`delivery_unknown_restart`) with no resend.
  - Ambiguous push transport timeouts transition to `failed` (`delivery_unknown`) with no resend.
  - Definite temporary provider rejections (`429`/`500`/`503`) retry with the same stable `delivery_event_id` only while `retryAt < etaAt && retryAt < expiresAt`.
  - Expiry only expires `armed` rows and never wipes an in-flight `sending` row.
- **KMB Upstream Validation & Polling**:
  - Arms alerts only after verifying `(stopId, route, direction, serviceType, stopSequence?)` against cached KMB `/route-stop` and resolving authoritative Traditional Chinese `name_tc` via cached `/stop`. Returns `422` for invalid pairs or ambiguous missing `stopSequence`, and `503` if KMB is unavailable.
  - Polls each distinct `stopId` at most once per tick under a bounded concurrency and per-tick stop budget.
  - Matches only fresh (`[now - 120s, now + 30s]`), offset-aware ISO-8601 actual ETAs in `(now, now + leadMinutes]`, rejecting null ETAs and scheduled operator remarks (`Scheduled Bus`, `原定班次`, `預定班次`, `预定班次`) even when carrying a timestamp.
- **Push Providers**:
  - **APNs (`src/providers/apns.js`)**: Official HTTP/2, raw IEEE-P1363 ES256 JWT cached for 45 minutes, `apns-push-type: alert`, `apns-priority: 10`, short `apns-expiration`. Environment (`sandbox` vs `production`) and bundle ID (`com.kmai.hkcardash`) come strictly from server config.
  - **FCM v1 (`src/providers/fcm.js`)**: Service account RS256 OAuth2 token exchange, data-only `HIGH` priority messages with short `android.ttl` and all-string `message.data`. Disables Android tokens on `UNREGISTERED` only.

## Configuration

See [.env.example](.env.example) for all environment variables and defaults.

| Variable | Default | Purpose |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8787` | Bind address |
| `DB_PATH` | `./data/bus-alerts.sqlite` | SQLite database path |
| `TRUSTED_PROXY_IPS` | *(empty)* | Comma-separated trusted reverse proxy peer IPs |
| `APP_URL_SCHEME` | `hkcardash` | Deep-link URL scheme |
| `APNS_ENV` | `sandbox` | `sandbox` (`api.sandbox.push.apple.com`) or `production` (`api.push.apple.com`) |
| `APNS_BUNDLE_ID` | `com.kmai.hkcardash` | APNs `apns-topic` |
| `FCM_ENV` | `staging` | Distinct `staging` or `production` Firebase project config |

## Mobile Client Contract

Exact versioned v1 HTTP requests/responses, APNs/FCM payloads, and deep-link examples are in [docs/contract-v1-examples.md](docs/contract-v1-examples.md).
