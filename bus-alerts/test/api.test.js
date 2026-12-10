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

test('unconfigured push providers reject new arm with 503 push_unavailable without leaking credentials; reads/cancels/replays remain stable', async (t) => {
  let kmbCalls = 0;
  const kmbStub = await startStubKmbServer((req, res) => {
    kmbCalls += 1;
    if (req.url === '/v1/transport/kmb/route-stop/1A/outbound/1') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({
        data: [{ route: '1A', bound: 'O', service_type: '1', seq: '4', stop: '0123456789ABCDEF' }],
      }));
      return;
    }
    if (req.url === '/v1/transport/kmb/stop/0123456789ABCDEF') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: { stop: '0123456789ABCDEF', name_tc: '尖沙咀碼頭', name_en: 'STAR FERRY' } }));
      return;
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ data: [] }));
  });
  t.after(() => kmbStub.close());

  const fakeNow = Date.parse('2026-12-09T01:00:00.000Z');
  // Default providers constructed without APNs/FCM credentials -> isConfigured() === false
  const config = loadConfig({
    HOST: '127.0.0.1',
    PORT: '0',
    DB_PATH: ':memory:',
    KMB_BASE_URL: kmbStub.baseUrl,
  });

  const app = createApp({
    config,
    now: () => fakeNow,
    autoStartPoller: false,
  });
  const bound = await app.start();
  t.after(() => app.close());
  const baseUrl = `http://${bound.host}:${bound.port}`;

  const iosInstallId = generateUuidV4();
  const iosSecret = generateInstallationSecret();
  const androidInstallId = generateUuidV4();
  const androidSecret = generateInstallationSecret();

  const regIos = await apiRequest(baseUrl, 'PUT', `/v1/installations/${iosInstallId}`, {
    secret: iosSecret,
    body: { platform: 'ios', token: 'a'.repeat(64) },
  });
  assert.equal(regIos.status, 201);

  const regAndroid = await apiRequest(baseUrl, 'PUT', `/v1/installations/${androidInstallId}`, {
    secret: androidSecret,
    body: { platform: 'android', token: 'fcm_token_sample_1234567890abcdef' },
  });
  assert.equal(regAndroid.status, 201);

  const alertBody = {
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    leadMinutes: 5,
  };

  const iosArm = await apiRequest(baseUrl, 'PUT', `/v1/installations/${iosInstallId}/alerts/${generateUuidV4()}`, {
    secret: iosSecret,
    body: alertBody,
  });
  assert.equal(iosArm.status, 503);
  assert.deepEqual(iosArm.json, { error: 'push_unavailable' });
  assert.doesNotMatch(iosArm.text, /privateKey|teamId|keyId|clientEmail|projectId/i);

  const androidArm = await apiRequest(baseUrl, 'PUT', `/v1/installations/${androidInstallId}/alerts/${generateUuidV4()}`, {
    secret: androidSecret,
    body: alertBody,
  });
  assert.equal(androidArm.status, 503);
  assert.deepEqual(androidArm.json, { error: 'push_unavailable' });
  assert.equal(kmbCalls, 0, 'Unconfigured push must reject before calling KMB upstream');

  // Pre-existing alert remains readable, idempotently replayable, and cancellable
  const existingAlertId = generateUuidV4();
  app.store.createAlertTransactional({
    installId: iosInstallId,
    alertId: existingAlertId,
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    requestedStopSequence: null,
    stopSequence: 4,
    stopName: '尖沙咀碼頭',
    leadMinutes: 5,
    nowMs: fakeNow,
    expiresAtMs: fakeNow + 60 * 60 * 1000,
    maxActivePerInstall: 5,
    maxGlobalActive: 100,
  });

  const getExisting = await apiRequest(baseUrl, 'GET', `/v1/installations/${iosInstallId}/alerts/${existingAlertId}`, {
    secret: iosSecret,
  });
  assert.equal(getExisting.status, 200);
  assert.equal(getExisting.json.state, 'armed');

  const replayExisting = await apiRequest(baseUrl, 'PUT', `/v1/installations/${iosInstallId}/alerts/${existingAlertId}`, {
    secret: iosSecret,
    body: alertBody,
  });
  assert.equal(replayExisting.status, 200);
  assert.equal(replayExisting.json.id, existingAlertId);

  const cancelExisting = await apiRequest(baseUrl, 'DELETE', `/v1/installations/${iosInstallId}/alerts/${existingAlertId}`, {
    secret: iosSecret,
  });
  assert.equal(cancelExisting.status, 200);
  assert.equal(cancelExisting.json.state, 'cancelled');

  // Partial config: injected provider without isConfigured remains supported while unconfigured platform rejects
  const partialApp = createApp({
    config,
    now: () => fakeNow,
    autoStartPoller: false,
    providers: {
      ios: { isConfigured: () => false, send: async () => ({ status: 'sent' }) },
      android: { send: async () => ({ status: 'sent' }) },
    },
  });
  const partialBound = await partialApp.start();
  t.after(() => partialApp.close());
  const partialBaseUrl = `http://${partialBound.host}:${partialBound.port}`;

  await apiRequest(partialBaseUrl, 'PUT', `/v1/installations/${iosInstallId}`, {
    secret: iosSecret,
    body: { platform: 'ios', token: 'a'.repeat(64) },
  });
  await apiRequest(partialBaseUrl, 'PUT', `/v1/installations/${androidInstallId}`, {
    secret: androidSecret,
    body: { platform: 'android', token: 'fcm_token_sample_1234567890abcdef' },
  });

  const partialIosArm = await apiRequest(partialBaseUrl, 'PUT', `/v1/installations/${iosInstallId}/alerts/${generateUuidV4()}`, {
    secret: iosSecret,
    body: alertBody,
  });
  assert.equal(partialIosArm.status, 503);
  assert.deepEqual(partialIosArm.json, { error: 'push_unavailable' });

  const partialAndroidArm = await apiRequest(partialBaseUrl, 'PUT', `/v1/installations/${androidInstallId}/alerts/${generateUuidV4()}`, {
    secret: androidSecret,
    body: alertBody,
  });
  assert.equal(partialAndroidArm.status, 201);
});

test('polling config derivation/validation and transactional distinct-stop capacity without per-arm immediate wake', async (t) => {
  // Cannot guarantee 3-minute lead window when pollIntervalMs + kmbTimeoutMs > 180_000
  assert.throws(
    () => loadConfig({ POLL_INTERVAL_MS: '178000', KMB_TIMEOUT_MS: '5000' }),
    /minimum lead window/i,
  );
  // Explicit MAX_STOPS_PER_TICK exceeding pollable capacity fails configuration
  assert.throws(
    () => loadConfig({
      POLL_INTERVAL_MS: '15000',
      KMB_TIMEOUT_MS: '30000',
      MAX_UPSTREAM_CONCURRENCY: '1',
      MAX_STOPS_PER_TICK: '10',
    }),
    /exceeds pollable capacity/i,
  );
  // Omitted MAX_STOPS_PER_TICK derives cap safely within 3-minute lead window
  const derived = loadConfig({
    POLL_INTERVAL_MS: '15000',
    KMB_TIMEOUT_MS: '30000',
    MAX_UPSTREAM_CONCURRENCY: '1',
  });
  assert.equal(derived.maxStopsPerTick, 5);
  assert.equal(derived.maxDistinctArmedStops, 5);
  // MAX_DISTINCT_ARMED_STOPS cannot exceed one tick budget
  assert.throws(
    () => loadConfig({ MAX_STOPS_PER_TICK: '2', MAX_DISTINCT_ARMED_STOPS: '3' }),
    /cannot exceed MAX_STOPS_PER_TICK/i,
  );

  let stopEtaRequests = 0;
  const kmbStub = await startStubKmbServer((req, res) => {
    if (req.url.startsWith('/v1/transport/kmb/stop-eta/')) {
      stopEtaRequests += 1;
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: [] }));
      return;
    }
    if (req.url === '/v1/transport/kmb/route-stop/1A/outbound/1') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({
        data: [
          { route: '1A', bound: 'O', service_type: '1', seq: '1', stop: '0000000000000001' },
          { route: '1A', bound: 'O', service_type: '1', seq: '2', stop: '0000000000000002' },
          { route: '1A', bound: 'O', service_type: '1', seq: '3', stop: '0000000000000003' },
        ],
      }));
      return;
    }
    if (req.url.startsWith('/v1/transport/kmb/stop/')) {
      const stopId = req.url.split('/').pop();
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: { stop: stopId, name_tc: `站${stopId.slice(-1)}`, name_en: `STOP ${stopId.slice(-1)}` } }));
      return;
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ data: [] }));
  });
  t.after(() => kmbStub.close());

  const fakeNow = Date.parse('2026-12-09T01:00:00.000Z');
  const config = loadConfig({
    HOST: '127.0.0.1',
    PORT: '0',
    DB_PATH: ':memory:',
    KMB_BASE_URL: kmbStub.baseUrl,
    POLL_INTERVAL_MS: '60000',
    MAX_STOPS_PER_TICK: '2',
  });

  const app = createApp({
    config,
    now: () => fakeNow,
    autoStartPoller: true,
    providers: {
      ios: { send: async () => ({ status: 'sent' }) },
      android: { send: async () => ({ status: 'sent' }) },
    },
  });
  const bound = await app.start();
  t.after(() => app.close());
  const baseUrl = `http://${bound.host}:${bound.port}`;

  const installId = generateUuidV4();
  const secret = generateInstallationSecret();
  await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret,
    body: { platform: 'ios', token: 'a'.repeat(64) },
  });

  const armStop1 = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: '0000000000000001', route: '1A', direction: 'O', serviceType: 1, leadMinutes: 3 },
  });
  assert.equal(armStop1.status, 201);

  const armStop2 = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: '0000000000000002', route: '1A', direction: 'O', serviceType: 1, leadMinutes: 3 },
  });
  assert.equal(armStop2.status, 201);

  // Second alert on already-armed stop 1 does not consume a new distinct stop slot
  const armStop1Again = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: '0000000000000001', route: '1A', direction: 'O', serviceType: 1, leadMinutes: 5 },
  });
  assert.equal(armStop1Again.status, 201);

  // Third distinct stop exceeds configured pollable capacity (2) -> 503 capacity_exceeded
  const armStop3 = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: '0000000000000003', route: '1A', direction: 'O', serviceType: 1, leadMinutes: 3 },
  });
  assert.equal(armStop3.status, 503);
  assert.deepEqual(armStop3.json, { error: 'capacity_exceeded' });

  // Cancelling stop 2 frees its distinct stop slot for stop 3
  const cancelStop2 = await apiRequest(baseUrl, 'DELETE', `/v1/installations/${installId}/alerts/${armStop2.json.id}`, {
    secret,
  });
  assert.equal(cancelStop2.status, 200);

  const armStop3AfterCancel = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: { stopId: '0000000000000003', route: '1A', direction: 'O', serviceType: 1, leadMinutes: 3 },
  });
  assert.equal(armStop3AfterCancel.status, 201);

  // Arming must not trigger immediate per-arm wake polling before pollIntervalMs
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(stopEtaRequests, 0, 'Arming alerts must not trigger immediate per-arm wake polling');
});

test('scheduled alert contract: window replay, exact end, and legacy immediate path', async (t) => {
  let routeStopCalls = 0;
  const kmbStub = await startStubKmbServer((req, res) => {
    if (req.url.startsWith('/v1/transport/kmb/route-stop/')) routeStopCalls += 1;
    if (req.url === '/v1/transport/kmb/route-stop/1A/outbound/1') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({
        data: [{ route: '1A', bound: 'O', service_type: '1', seq: '4', stop: '0123456789ABCDEF' }],
      }));
      return;
    }
    if (req.url === '/v1/transport/kmb/stop/0123456789ABCDEF') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ data: { stop: '0123456789ABCDEF', name_tc: '尖沙咀碼頭', name_en: 'STAR FERRY' } }));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  t.after(() => kmbStub.close());

  let fakeNow = Date.parse('2026-12-09T06:40:00+08:00');
  const config = loadConfig({
    HOST: '127.0.0.1',
    PORT: '0',
    DB_PATH: ':memory:',
    KMB_BASE_URL: kmbStub.baseUrl,
    INSTALL_RATE_LIMIT_MAX: '50',
  });
  const app = createApp({
    config,
    now: () => fakeNow,
    autoStartPoller: false,
    providers: {
      ios: { send: async () => ({ status: 'sent' }), isConfigured: () => true },
      android: { send: async () => ({ status: 'sent' }), isConfigured: () => true },
    },
  });
  const bound = await app.start();
  t.after(() => app.close());
  const baseUrl = `http://${bound.host}:${bound.port}`;

  const installId = generateUuidV4();
  const secret = generateInstallationSecret();
  const reg = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}`, {
    secret,
    body: { platform: 'ios', token: 'd'.repeat(64) },
  });
  assert.equal(reg.status, 201);

  const alertId = generateUuidV4();
  const windowBody = {
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    stopSequence: 4,
    leadMinutes: 10,
    notifyFrom: '2026-12-09T07:00:00+08:00',
    notifyUntil: '2026-12-09T07:30:00+08:00',
  };
  const created = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/scheduled-alerts/${alertId}`, {
    secret,
    body: windowBody,
  });
  assert.equal(created.status, 201);
  assert.equal(created.json.leadMinutes, 10);
  assert.equal(created.json.expiresAt, created.json.notifyUntil);
  assert.equal(created.json.notifyFrom, '2026-12-08T23:00:00.000Z');
  assert.equal(created.json.notifyUntil, '2026-12-08T23:30:00.000Z');
  assert.equal(routeStopCalls, 1);

  const omittedLeadId = generateUuidV4();
  const defaultLead = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/scheduled-alerts/${omittedLeadId}`, {
    secret,
    body: {
      stopId: '0123456789ABCDEF',
      route: '1A',
      direction: 'O',
      serviceType: 1,
      stopSequence: 4,
      notifyFrom: '2026-12-09T07:00:00+08:00',
      notifyUntil: '2026-12-09T07:30:00+08:00',
    },
  });
  assert.equal(defaultLead.status, 201);
  assert.equal(defaultLead.json.leadMinutes, 5);

  const legacy = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: {
      stopId: '0123456789ABCDEF',
      route: '1A',
      direction: 'O',
      serviceType: 1,
      stopSequence: 4,
      leadMinutes: 5,
    },
  });
  assert.equal(legacy.status, 201);
  assert.equal(legacy.json.notifyFrom, undefined);
  assert.equal(legacy.json.notifyUntil, undefined);

  const misrouted = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/alerts/${generateUuidV4()}`, {
    secret,
    body: windowBody,
  });
  assert.equal(misrouted.status, 400);
  assert.equal(misrouted.json.error, 'scheduled_fields_not_allowed');

  for (const bounds of [
    { notifyUntil: '2026-12-10T07:01:00+08:00' },
    { notifyFrom: '2026-12-16T07:00:00+08:00', notifyUntil: '2026-12-16T07:30:00+08:00' },
  ]) {
    const tooFar = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/scheduled-alerts/${generateUuidV4()}`, {
      secret,
      body: { ...windowBody, ...bounds },
    });
    assert.equal(tooFar.status, 422);
    assert.equal(tooFar.json.error, 'notify_window_too_far');
  }
  assert.equal(routeStopCalls, 1);

  const conflict = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/scheduled-alerts/${alertId}`, {
    secret,
    body: { ...windowBody, notifyUntil: '2026-12-09T07:31:00+08:00' },
  });
  assert.equal(conflict.status, 409);
  assert.equal(conflict.json.error, 'alert_id_conflict');

  app.store.expireArmedAlerts(Date.parse('2026-12-09T07:30:00+08:00'));
  const expiredRow = app.store.getAlert(installId, alertId);
  assert.equal(expiredRow.state, 'expired');

  fakeNow = Date.parse('2026-12-09T08:00:00+08:00');
  const callsBeforeReplay = routeStopCalls;
  const replay = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/scheduled-alerts/${alertId}`, {
    secret,
    body: windowBody,
  });
  assert.equal(replay.status, 200);
  assert.equal(replay.json.state, 'expired');
  assert.equal(routeStopCalls, callsBeforeReplay);

  const closed = await apiRequest(baseUrl, 'PUT', `/v1/installations/${installId}/scheduled-alerts/${generateUuidV4()}`, {
    secret,
    body: {
      ...windowBody,
      notifyFrom: '2026-12-09T07:00:00+08:00',
      notifyUntil: '2026-12-09T08:00:00+08:00',
    },
  });
  assert.equal(closed.status, 422);
  assert.equal(closed.json.error, 'notify_window_closed');
  assert.equal(routeStopCalls, callsBeforeReplay);

  const fetched = await apiRequest(baseUrl, 'GET', `/v1/installations/${installId}/alerts/${alertId}`, { secret });
  assert.equal(fetched.status, 200);
  assert.equal(fetched.json.state, 'expired');
  const scheduledGet = await apiRequest(baseUrl, 'GET', `/v1/installations/${installId}/scheduled-alerts/${alertId}`, { secret });
  assert.equal(scheduledGet.status, 405);
});
