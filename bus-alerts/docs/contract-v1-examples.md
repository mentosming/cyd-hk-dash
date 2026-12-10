# Bus Alerts Contract v1 — Exact Examples for Mobile Clients

Version: `v1`

Deep-link scheme: `hkcardash` (configurable via `APP_URL_SCHEME`)

Bundle ID: `com.kmai.hkcardash`

Security & Operational Defaults:
- Terminate HTTPS at a reverse proxy in staging/production (`HOST=127.0.0.1` by default; `X-Forwarded-For` is ignored unless the peer IP is in `TRUSTED_PROXY_IPS`).
- All write endpoints require `Authorization: Bearer <43-char canonical base64url of 32 random bytes>`, `Content-Type: application/json`, and request bodies `<= 16384` bytes (`MAX_BODY_BYTES`). Responses include `Cache-Control: no-store` and `X-Content-Type-Options: nosniff`.
- Concurrency cap: `128` in-flight HTTP requests (`503 server_busy` when exceeded).
- Normal poll cadence: `POLL_INTERVAL_MS=15000` (15s regular polling interval; arming an alert does not bypass the poll cadence).
- Terminal retention: terminal alerts (`sent`, `cancelled`, `expired`, `failed`) are retained for `7 days` (`TERMINAL_ALERT_RETENTION_MS`) for idempotency/dedupe and `GET` lookup before bounded batch pruning; inactive installations with no remaining alerts are pruned after `90 days` (`INACTIVE_INSTALLATION_RETENTION_MS`).

---

## 1. Health Check

```http
GET /healthz
```

`200 OK`
```json
{
  "ok": true,
  "service": "bus-alerts",
  "version": "1",
  "time": "2026-12-09T01:00:00.000Z"
}
```

---

## 2. Register or Rotate Installation Token

`installId` is a client-generated UUID. `Authorization` carries `Bearer <43-char canonical base64url of 32 random bytes>`.

```http
PUT /v1/installations/550e8400-e29b-41d4-a716-446655440000
Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
Content-Type: application/json

{
  "platform": "ios",
  "token": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
}
```

`201 Created` (initial) / `200 OK` (rotation):
```json
{
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "platform": "ios",
  "tokenStatus": "active",
  "updatedAt": "2026-12-09T01:00:00.000Z"
}
```

### Limits & Error Responses

- Initial registration rate limit: `20` requests per `10 minutes` per client IP (`429 rate_limited` with `Retry-After`).
- Token rotation rate limit: `30` requests per `1 minute` per installation (`429 rate_limited` with `Retry-After`).
- Global installation cap: `50000` (`503 capacity_exceeded`).
- `409 Conflict` (attempting to change `platform` for an existing `installId`): `{ "error": "platform_mismatch" }`.

---

## 3. Arm One-Shot Alert (Idempotent)

`alertId` is a UUIDv4 generated once per arm attempt and reused on retry until a definitive response.

```http
PUT /v1/installations/550e8400-e29b-41d4-a716-446655440000/alerts/11111111-1111-4111-8111-111111111111
Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
Content-Type: application/json

{
  "stopId": "0123456789ABCDEF",
  "route": "1A",
  "direction": "O",
  "serviceType": 1,
  "stopSequence": 4,
  "leadMinutes": 5
}
```

`201 Created` (new) / `200 OK` (exact same-body replay; terminal IDs return current state and never rearm):
```json
{
  "id": "11111111-1111-4111-8111-111111111111",
  "state": "armed",
  "expiresAt": "2026-12-09T02:00:00.000Z",
  "stopId": "0123456789ABCDEF",
  "route": "1A",
  "direction": "O",
  "serviceType": 1,
  "stopSequence": 4,
  "leadMinutes": 5,
  "stopName": "尖沙咀碼頭"
}
```

### Error Responses

- `409 Conflict` (same `alertId` with different body):
  ```json
  { "error": "alert_id_conflict", "state": "armed" }
  ```
- `409 Conflict` (installation push token disabled after permanent provider rejection; rotate token first):
  ```json
  { "error": "token_disabled" }
  ```
- `422 Unprocessable Entity` (loop route with omitted `stopSequence`):
  ```json
  {
    "error": "ambiguous_stop_sequence",
    "message": "stopSequence is required because this stop appears multiple times on the route.",
    "candidateSequences": [2, 12]
  }
  ```
- `429 Too Many Requests` (per-installation write rate limit: default `30` requests / `1 minute`):
  ```json
  { "error": "rate_limited", "retryAfterSeconds": 15 }
  ```
- `429 Too Many Requests` (more than `5` active alerts for installation):
  ```json
  { "error": "max_active_alerts" }
  ```
- `503 Service Unavailable` (push provider for installation's platform is not configured/available):
  ```json
  { "error": "push_unavailable" }
  ```
- `503 Service Unavailable` (global active alert cap `10000` or distinct armed stop cap `50` reached):
  ```json
  { "error": "capacity_exceeded" }
  ```
- `503 Service Unavailable` (KMB metadata upstream unavailable):
  ```json
  { "error": "upstream_unavailable" }
  ```

---

## 3.1 Arm a scheduled notify window (KMB only)

Creation uses a distinct path so a legacy server returns `404` and cannot store the request as an immediate alert.

`notifyFrom` is inclusive and `notifyUntil` is exclusive. Both are offset-aware ISO-8601. The window is when the notification may be sent, not when the bus arrives. `leadMinutes` is optional and defaults to `5` (`3`, `5`, or `10`). The first fresh real-time ETA in `(now, now + leadMinutes]` is sent once if `now` is inside `[notifyFrom, notifyUntil)`. An ETA already inside that lead at `notifyFrom` sends at the window start. Example: window `07:00`–`07:30` Hong Kong time, `leadMinutes: 10`, and ETA `07:35` sends at or after `07:25` while still before `07:30`.

`GET` and `DELETE` stay on `/alerts/{alertId}`. The alert record's `expiresAt` equals `notifyUntil`. The push payload's `expiresAt` is different: it is the tap deadline, set to the later of `notifyUntil` and ETA + 2 minutes (see section 5). In the example above, a push sent at `07:29` for a `07:35` ETA carries `expiresAt` `07:37`, while APNs expiration and FCM TTL still end at `07:30`.

```http
PUT /v1/installations/550e8400-e29b-41d4-a716-446655440000/scheduled-alerts/22222222-2222-4222-8222-222222222222
Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
Content-Type: application/json

{
  "stopId": "0123456789ABCDEF",
  "route": "1A",
  "direction": "O",
  "serviceType": 1,
  "stopSequence": 4,
  "leadMinutes": 10,
  "notifyFrom": "2026-12-09T07:00:00+08:00",
  "notifyUntil": "2026-12-09T07:30:00+08:00"
}
```

`201 Created` (new) / `200 OK` (exact same window replay, including after the row is `expired`):

```json
{
  "id": "22222222-2222-4222-8222-222222222222",
  "state": "armed",
  "expiresAt": "2026-12-08T23:30:00.000Z",
  "notifyFrom": "2026-12-08T23:00:00.000Z",
  "notifyUntil": "2026-12-08T23:30:00.000Z",
  "stopId": "0123456789ABCDEF",
  "route": "1A",
  "direction": "O",
  "serviceType": 1,
  "stopSequence": 4,
  "leadMinutes": 10,
  "stopName": "尖沙咀碼頭"
}
```

- `422` `{ "error": "notify_window_closed" }` when a new window's `notifyUntil` is not strictly after the server clock, including an exact end. Checked before KMB metadata and again after that lookup, before insert.
- `400` `{ "error": "invalid_notify_window" }` when either timestamp is missing, not offset-aware, or `notifyFrom` is not before `notifyUntil`.
- Same `alertId` with a different trip or window: `409 alert_id_conflict`. Immediate `PUT /alerts/{alertId}` rejects window fields with `400 scheduled_fields_not_allowed`.
- For a new alert, the window lasts up to 24 hours and must end within the next seven days. Otherwise the server returns `422 notify_window_too_far`.

---

## 4. Query or Cancel Alert

```http
GET /v1/installations/550e8400-e29b-41d4-a716-446655440000/alerts/11111111-1111-4111-8111-111111111111
Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
```

```http
DELETE /v1/installations/550e8400-e29b-41d4-a716-446655440000/alerts/11111111-1111-4111-8111-111111111111
Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
```

- `DELETE` on `armed` or `cancelled` -> `200 OK` with `"state": "cancelled"` (dedupe row preserved).
- `DELETE` while `sending` -> `409 Conflict` `{ "error": "alert_in_flight", "state": "sending", "alert": { ... } }`.
- `DELETE` on `sent` / `expired` / `failed` -> `409 Conflict` `{ "error": "alert_terminal", "state": "sent", "alert": { ... } }`.

---

## 5. Push Notification Payloads & Deep Link

### Deep Link Format

```text
hkcardash://bus/stop?stopId=0123456789ABCDEF&route=1A&direction=O&serviceType=1&stopSequence=4&alertId=11111111-1111-4111-8111-111111111111
```

### Expiry Fields

- Payload `expiresAt` is the tap and deep-link deadline that clients check. For an immediate alert it equals the alert record's `expiresAt`. For a scheduled alert it is the later of `notifyUntil` and ETA + 2 minutes, so a push sent just before the window end can still be opened after it.
- APNs `apns-expiration` and FCM `android.ttl` control delivery only. Both stop at the earliest of the alert record's `expiresAt` (`notifyUntil` for a scheduled alert), ETA + 2 minutes, and 15 minutes from the send.

### iOS APNs HTTP/2

Headers:
- `apns-push-type: alert`
- `apns-priority: 10`
- `apns-topic: com.kmai.hkcardash`
- `apns-id: <stable delivery_event_id UUID>`
- `apns-expiration: <short epoch seconds>`

Body:
```json
{
  "aps": {
    "alert": {
      "title": "九巴 1A 號即將到站",
      "body": "1A 預計 09:15 到達 尖沙咀碼頭"
    },
    "sound": "default"
  },
  "version": "1",
  "type": "bus_arrival_alert",
  "alertId": "11111111-1111-4111-8111-111111111111",
  "route": "1A",
  "stopId": "0123456789ABCDEF",
  "direction": "O",
  "serviceType": 1,
  "stopSequence": 4,
  "stopName": "尖沙咀碼頭",
  "etaAt": "2026-12-09T01:15:00.000Z",
  "etaLocalHHmm": "09:15",
  "expiresAt": "2026-12-09T02:00:00.000Z",
  "deepLink": "hkcardash://bus/stop?stopId=0123456789ABCDEF&route=1A&direction=O&serviceType=1&stopSequence=4&alertId=11111111-1111-4111-8111-111111111111"
}
```

### Android FCM HTTP v1 (Data-Only High Priority)

Every value in `message.data` is a scalar string. Android validates `expiresAt` and `etaAt` before posting the local notification and on tap.

```json
{
  "message": {
    "token": "<fcm-device-registration-token>",
    "android": {
      "priority": "HIGH",
      "ttl": "360s"
    },
    "data": {
      "version": "1",
      "type": "bus_arrival_alert",
      "alertId": "11111111-1111-4111-8111-111111111111",
      "eventId": "22222222-2222-4222-8222-222222222222",
      "route": "1A",
      "stopId": "0123456789ABCDEF",
      "direction": "O",
      "serviceType": "1",
      "stopSequence": "4",
      "stopName": "尖沙咀碼頭",
      "etaAt": "2026-12-09T01:15:00.000Z",
      "etaLocalHHmm": "09:15",
      "expiresAt": "2026-12-09T02:00:00.000Z",
      "title": "九巴 1A 號即將到站",
      "body": "1A 預計 09:15 到達 尖沙咀碼頭",
      "deepLink": "hkcardash://bus/stop?stopId=0123456789ABCDEF&route=1A&direction=O&serviceType=1&stopSequence=4&alertId=11111111-1111-4111-8111-111111111111"
    }
  }
}
```
