import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import { createApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { generateInstallationSecret, generateUuidV4 } from '../src/crypto.js';

function startStubKmbServer(handler) {
  return new Promise((resolve) => {
    const server = http.createServer(handler);
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({
        server,
        baseUrl: `http://127.0.0.1:${addr.port}`,
        close: () => new Promise((r) => server.close(() => r())),
      });
    });
  });
}

async function apiRequest(baseUrl, method, path, { secret, body, headers = {} } = {}) {
  const reqHeaders = { ...headers };
  if (secret) reqHeaders.authorization = `Bearer ${secret}`;
  let rawBody;
  if (body !== undefined) {
    if (!reqHeaders['content-type']) reqHeaders['content-type'] = 'application/json';
    rawBody = typeof body === 'string' ? body : JSON.stringify(body);
  }

  const res = await fetch(`${baseUrl}${path}`, {
    method,
    headers: reqHeaders,
    body: rawBody,
  });
  const text = await res.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch {
    // ignore
  }
  return { status: res.status, headers: res.headers, json, text };
}

test('API lifecycle: auth, rotation, validation, idempotency, cap 429, cancel 409, and KMB outage resilience', async (t) => {
  let kmbDown = false;
  const kmbStub = await startStubKmbServer((req, res) => {
    if (kmbDown) {
      res.writeHead(503, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: 'upstream_down' }));
      return;
    }
    if (req.url === '/v1/transport/kmb/route-stop/1A/outbound/1') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({
        data: [
          { route: '1A', bound: 'O', service_type: '1', seq: '4', stop: '0123456789ABCDEF' },
          { route: '1A', bound: 'O', service_type: '1', seq: '5', stop: '1123456789ABCDEF' },
        ],
      }));
      return;
    }
    if (req.url === '/v1/transport/kmb/route-stop/281A/outbound/1') {
      // Loop route visiting same stop at seq 2 and seq 12
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({
        data: [
          { route: '281A', bound: 'O', service_type: '1', seq: '2', stop: 'AAAABBBBCCCCDDDD' },
          { route: '281A', bound: 'O', service_type: '1', seq: '12', stop: 'AAAABBBBCCCCDDDD' },
        ],
      }));
      return;
    }
    if (req.url === '/v1/transport/kmb/stop/0123456789ABCDEF') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: { stop: '0123456789ABCDEF', name_tc: '尖沙咀碼頭', name_en: 'STAR FERRY' } }));
      return;
    }
    if (req.url === '/v1/transport/kmb/stop/1123456789ABCDEF') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: { stop: '1123456789ABCDEF', name_tc: '彌敦道', name_en: 'NATHAN ROAD' } }));
      return;
    }
    if (req.url === '/v1/transport/kmb/stop/AAAABBBBCCCCDDDD') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: { stop: 'AAAABBBBCCCCDDDD', name_tc: '九龍站', name_en: 'KOWLOON STATION' } }));
      return;
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ data: [] }));
  });
  t.after(() => kmbStub.close());

  let fakeNow = Date.parse('2026-12-09T01:00:00.000Z');
  const config = loadConfig({
    HOST: '127.0.0.1',
    PORT: '0',
    DB_PATH: ':memory:',
    KMB_BASE_URL: kmbStub.baseUrl,
    REG_IP_RATE_LIMIT_MAX: '5',
    INSTALL_RATE_LIMIT_MAX: '50',
    MAX_BODY_BYTES: '1024',
  });

  const app = createApp({
    config,
    now: () => fakeNow,
    autoStartPoller: false,
    providers: {
      ios: { send: async () => ({ status: 'sent' }) },
      android: { send: async () => ({ status: 'sent' }) },
    },
  });
  const bound = await app.start();
  t.after(() => app.close());
  const baseUrl = `http://${bound.host}:${bound.port}`;

  // 1. Health responds without secrets
  const health = await apiRequest(baseUrl, 'GET', '/healthz');
  assert.equal(health.status, 200);
  assert.equal(health.json.ok, true);
  assert.equal(health.json.apns, undefined);
  assert.equal(health.json.fcm, undefined);

  // 2. Register installation + token rotation + wrong secret rejected
  const installId = generateUuidV4();
  const secret = generateInstallationSecret();
  const wrongSecret = generateInstallationSecret();
  const iosToken1 = 'a'.repeat(64);
  const iosToken2 = 'b'.repeat(64);

  const reg1 = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret,
    body: { platform: 'ios', token: iosToken1 },
  });
  assert.equal(reg1.status, 201);
  assert.equal(reg1.json.id, installId);
  assert.equal(reg1.json.token, undefined);

  const regWrong = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret: wrongSecret,
    body: { platform: 'ios', token: iosToken2 },
  });
  assert.equal(regWrong.status, 401);

  const regRotate = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret,
    body: { platform: 'ios', token: iosToken2 },
  });
  assert.equal(regRotate.status, 200);

  // 3. Content-Type & payload size guards
  const wrongCt = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret,
    headers: { 'content-type': 'text/plain' },
    body: '{}',
  });
  assert.equal(wrongCt.status, 415);

  const tooBig = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret,
    body: { platform: 'ios', token: 'a'.repeat(2048) },
  });
  assert.equal(tooBig.status, 413);

  // 4. Alert arming, idempotent replay (200), conflict (409), cross-install blocked (401)
  const alertId = generateUuidV4();
  const alertBody = {
    stopId: '0123456789abcdef',
    route: '1a',
    direction: 'O',
    serviceType: 1,
    leadMinutes: 5,
  };

  const arm1 = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${alertId}`, {
    secret,
    body: alertBody,
  });
  assert.equal(arm1.status, 201);
  assert.equal(arm1.json.state, 'armed');
  assert.equal(arm1.json.stopId, '0123456789ABCDEF');
  assert.equal(arm1.json.route, '1A');
  assert.equal(arm1.json.stopSequence, 4);
  assert.equal(arm1.json.stopName, '尖沙咀碼頭');

  // Same body replay -> 200
  const replay = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${alertId}`, {
    secret,
    body: alertBody,
  });
  assert.equal(replay.status, 200);
  assert.equal(replay.json.id, alertId);

  // Different body same alertId -> 409
  const conflict = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${alertId}`, {
    secret,
    body: { ...alertBody, leadMinutes: 10 },
  });
  assert.equal(conflict.status, 409);

  // Another installation cannot access by ID alone
  const otherGet = await apiRequest(baseUrl, 'GET', `/v1/installations/${installId}/alerts/${alertId}`, {
    secret: wrongSecret,
  });
  assert.equal(otherGet.status, 401);

  // 5. Validation: invalid pair (422) and ambiguous missing stopSequence (422)
  const invalidPair = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: 'FFFFFFFFFFFFFFFF', route: '1A', direction: 'O', serviceType: 1, leadMinutes: 5 },
  });
  assert.equal(invalidPair.status, 422);
  assert.equal(invalidPair.json.error, 'invalid_route_stop');

  const ambiguous = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: 'AAAABBBBCCCCDDDD', route: '281A', direction: 'O', serviceType: 1, leadMinutes: 5 },
  });
  assert.equal(ambiguous.status, 422);
  assert.equal(ambiguous.json.error, 'ambiguous_stop_sequence');
  assert.deepEqual(ambiguous.json.candidateSequences, [2, 12]);

  // Explicit stopSequence resolves loop route
  const resolvedLoop = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: 'AAAABBBBCCCCDDDD', route: '281A', direction: 'O', serviceType: 1, stopSequence: 12, leadMinutes: 5 },
  });
  assert.equal(resolvedLoop.status, 201);
  assert.equal(resolvedLoop.json.stopSequence, 12);

  // 6. Cap of 5 active alerts -> 6th returns 429 { error: "max_active_alerts" }
  // We already have 2 active alerts; arm 3 more
  for (let i = 0; i < 3; i += 1) {
    const res = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
      secret,
      body: alertBody,
    });
    assert.equal(res.status, 201);
  }
  const sixth = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: alertBody,
  });
  assert.equal(sixth.status, 429);
  assert.deepEqual(sixth.json, { error: 'max_active_alerts' });

  // 7. KMB outage returns 503 on uncached route-stop, while GET & DELETE still succeed cleanly
  kmbDown = true;
  const del1 = await apiRequest(baseUrl, 'DELETE', `/v1/installations/${installId}/alerts/${alertId}`, { secret });
  assert.equal(del1.status, 200);
  assert.equal(del1.json.state, 'cancelled');

  // Idempotent repeat DELETE -> 200 cancelled
  const del2 = await apiRequest(baseUrl, 'DELETE', `/v1/installations/${installId}/alerts/${alertId}`, { secret });
  assert.equal(del2.status, 200);
  assert.equal(del2.json.state, 'cancelled');

  // Terminal ID never rearms on PUT replay (returns 200 with terminal state 'cancelled')
  const replayCancelled = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${alertId}`, {
    secret,
    body: alertBody,
  });
  assert.equal(replayCancelled.status, 200);
  assert.equal(replayCancelled.json.state, 'cancelled');

  // GET works during KMB outage
  const getDuringOutage = await apiRequest(baseUrl, 'GET', `/v1/installations/${installId}/alerts/${alertId}`, { secret });
  assert.equal(getDuringOutage.status, 200);
  assert.equal(getDuringOutage.json.state, 'cancelled');

  // Uncached route fails closed with 503 instead of arming unverifiable data
  const uncachedDuringOutage = await apiRequest(
    baseUrl,
    'PUT',
    `/v1/installations/${installId}/alerts/${generateUuidV4()}`,
    {
      secret,
      body: { stopId: '1123456789ABCDEF', route: '999', direction: 'O', serviceType: 1, leadMinutes: 3 },
    },
  );
  assert.equal(uncachedDuringOutage.status, 503);
  assert.equal(uncachedDuringOutage.json.error, 'upstream_unavailable');

  // 8. Cancel explicit terminal states (sent, expired, failed) returns 409
  const sentAlertId = resolvedLoop.json.id;
  app.store.claimAlertForDelivery({
    installId,
    alertId: sentAlertId,
    deliveryEventId: generateUuidV4(),
    matchedEtaIso: '2026-12-09T01:03:00.000Z',
    nowMs: fakeNow,
  });
  // DELETE while sending -> 409 alert_in_flight
  const delSending = await apiRequest(baseUrl, 'DELETE', `/v1/installations/${installId}/alerts/${sentAlertId}`, { secret });
  assert.equal(delSending.status, 409);
  assert.equal(delSending.json.state, 'sending');

  // Mark sent, then DELETE -> 409 alert_terminal
  app.store.markAlertSent(installId, sentAlertId, fakeNow + 1000);
  const delSent = await apiRequest(baseUrl, 'DELETE', `/v1/installations/${installId}/alerts/${sentAlertId}`, { secret });
  assert.equal(delSent.status, 409);
  assert.equal(delSent.json.state, 'sent');
});
