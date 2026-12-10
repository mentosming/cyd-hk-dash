import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';
import http2 from 'node:http2';
import test from 'node:test';
import {
  buildFcmMessage,
  computeApnsExpirationEpochSeconds,
  PUSH_ETA_GRACE_SECONDS,
} from '../src/payload.js';
import { ApnsProvider } from '../src/providers/apns.js';

const TEST_KEY_PAIR = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const TEST_PRIVATE_KEY_PEM = TEST_KEY_PAIR.privateKey.export({ type: 'pkcs8', format: 'pem' });

function makeApnsConfig(overrides = {}) {
  return {
    env: 'sandbox',
    endpoint: 'http://127.0.0.1:0',
    bundleId: 'com.kmai.hkcardash',
    teamId: 'TEAM123456',
    keyId: 'KEY1234567',
    privateKey: TEST_PRIVATE_KEY_PEM,
    timeoutMs: 1000,
    ...overrides,
  };
}

function makeAlert(overrides = {}) {
  const baseNowMs = Date.parse('2026-12-09T01:00:00.000Z');
  return {
    id: '11111111-1111-4111-8111-111111111111',
    delivery_event_id: '22222222-2222-4222-8222-222222222222',
    route: '1A',
    stop_id: '0123456789ABCDEF',
    direction: 'O',
    service_type: 1,
    stop_sequence: 4,
    stop_name: '尖沙咀碼頭',
    expires_at: baseNowMs + 30 * 60 * 1000,
    ...overrides,
  };
}

class FakeHttp2Stream extends EventEmitter {
  constructor(headers) {
    super();
    this.headers = headers;
    this.closed = false;
    this.destroyed = false;
    this.closeCode = null;
    this.body = null;
  }

  end(buf) {
    this.body = buf;
    this.emit('request_ended', buf);
  }

  close(code) {
    this.closed = true;
    this.closeCode = code;
    this.emit('close');
  }

  destroy() {
    this.destroyed = true;
    this.closed = true;
    this.emit('close');
  }
}

class FakeHttp2Session extends EventEmitter {
  constructor(onRequest) {
    super();
    this.onRequest = onRequest;
    this.closed = false;
    this.destroyed = false;
    this.streams = [];
  }

  request(headers) {
    const stream = new FakeHttp2Stream(headers);
    this.streams.push(stream);
    stream.once('request_ended', (body) => {
      this.onRequest(stream, headers, body, this);
    });
    return stream;
  }

  close(cb) {
    this.closed = true;
    queueMicrotask(() => {
      this.emit('close');
      if (typeof cb === 'function') cb();
    });
  }

  destroy() {
    this.destroyed = true;
    this.closed = true;
    queueMicrotask(() => {
      this.emit('close');
    });
  }
}

async function startLocalH2Server(onStream) {
  const server = http2.createServer();
  const serverSessions = new Set();
  let sessionCount = 0;

  server.on('session', (session) => {
    sessionCount += 1;
    serverSessions.add(session);
    session.on('close', () => serverSessions.delete(session));
  });

  server.on('stream', (stream, headers) => {
    const chunks = [];
    stream.on('data', (chunk) => chunks.push(chunk));
    stream.on('end', () => {
      onStream(stream, headers, Buffer.concat(chunks));
    });
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  return {
    endpoint: `http://127.0.0.1:${port}`,
    getSessionCount: () => sessionCount,
    async close() {
      for (const session of serverSessions) {
        if (!session.destroyed) {
          session.destroy();
        }
      }
      await new Promise((resolve) => server.close(resolve));
    },
  };
}

test('ApnsProvider reuses one live local HTTP/2 session across pushes and closes cleanly', async () => {
  const received = [];
  const localServer = await startLocalH2Server((stream, headers) => {
    received.push({
      path: headers[':path'],
      auth: headers.authorization,
      apnsId: headers['apns-id'],
      apnsTopic: headers['apns-topic'],
      apnsExpiration: headers['apns-expiration'],
    });
    stream.respond({ ':status': 200 });
    stream.end();
  });

  let connectCalls = 0;
  let fakeNowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const provider = new ApnsProvider(
    makeApnsConfig({ endpoint: localServer.endpoint }),
    {
      now: () => fakeNowMs,
      http2Connect: (endpoint) => {
        assert.equal(endpoint, localServer.endpoint);
        connectCalls += 1;
        return http2.connect(endpoint);
      },
    },
  );

  try {
    const alert1 = makeAlert({ delivery_event_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' });
    const alert2 = makeAlert({ delivery_event_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' });
    const etaMs = fakeNowMs + 4 * 60 * 1000;

    const r1 = await provider.send({ alert: alert1, token: 'dev_token_1', etaMs, nowMs: fakeNowMs });
    fakeNowMs += 2000;
    const r2 = await provider.send({ alert: alert2, token: 'dev_token_2', etaMs, nowMs: fakeNowMs });

    assert.deepEqual(r1, { status: 'sent' });
    assert.deepEqual(r2, { status: 'sent' });
    assert.equal(connectCalls, 1, 'must reuse a single HTTP/2 client session across pushes');
    assert.equal(localServer.getSessionCount(), 1, 'server must observe only one HTTP/2 session');
    assert.equal(received.length, 2);
    assert.equal(received[0].apnsId, alert1.delivery_event_id);
    assert.equal(received[1].apnsId, alert2.delivery_event_id);
    assert.equal(received[0].auth, received[1].auth, 'must reuse cached JWT within 45m window');
    assert.equal(received[0].apnsTopic, 'com.kmai.hkcardash');
  } finally {
    await provider.close();
    await localServer.close();
  }
});

test('ApnsProvider handles local HTTP/2 GOAWAY safely and reconnects on next push', async () => {
  let reqIndex = 0;
  const localServer = await startLocalH2Server((stream) => {
    reqIndex += 1;
    stream.respond({ ':status': 200 });
    stream.end();
    if (reqIndex === 1) {
      // Gracefully ask the client to stop opening new streams on session 1.
      stream.session.goaway(http2.constants.NGHTTP2_NO_ERROR);
    }
  });

  let connectCalls = 0;
  let resolveFirstGoaway;
  const firstGoawaySeen = new Promise((resolve) => {
    resolveFirstGoaway = resolve;
  });

  const fakeNowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const provider = new ApnsProvider(
    makeApnsConfig({ endpoint: localServer.endpoint }),
    {
      now: () => fakeNowMs,
      http2Connect: (endpoint) => {
        connectCalls += 1;
        const session = http2.connect(endpoint);
        if (connectCalls === 1) {
          session.once('goaway', () => resolveFirstGoaway());
        }
        return session;
      },
    },
  );

  try {
    const etaMs = fakeNowMs + 5 * 60 * 1000;
    const r1 = await provider.send({ alert: makeAlert(), token: 'dev_token_1', etaMs, nowMs: fakeNowMs });
    assert.deepEqual(r1, { status: 'sent' });

    await firstGoawaySeen;

    const r2 = await provider.send({
      alert: makeAlert({ delivery_event_id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc' }),
      token: 'dev_token_2',
      etaMs,
      nowMs: fakeNowMs + 1000,
    });
    assert.deepEqual(r2, { status: 'sent' });
    assert.equal(connectCalls, 2, 'must reconnect with a fresh HTTP/2 session after GOAWAY');
    assert.equal(localServer.getSessionCount(), 2);
  } finally {
    await provider.close();
    await localServer.close();
  }
});

test('ApnsProvider settles session error/close as ambiguous without resend and reconnects on next push', async () => {
  let connectCalls = 0;
  let totalRequests = 0;
  const sessions = [];

  const provider = new ApnsProvider(makeApnsConfig(), {
    http2Connect: () => {
      connectCalls += 1;
      const callNum = connectCalls;
      const session = new FakeHttp2Session((stream, _headers, _body, sess) => {
        totalRequests += 1;
        if (callNum === 1) {
          // Simulate mid-flight transport error on session 1.
          queueMicrotask(() => sess.emit('error', new Error('ECONNRESET')));
          return;
        }
        queueMicrotask(() => {
          stream.emit('response', { ':status': 200 });
          stream.emit('end');
        });
      });
      sessions.push(session);
      return session;
    },
  });

  try {
    const nowMs = Date.parse('2026-12-09T01:00:00.000Z');
    const etaMs = nowMs + 5 * 60 * 1000;

    const r1 = await provider.send({ alert: makeAlert(), token: 'dev_token_1', etaMs, nowMs });
    assert.equal(r1.status, 'ambiguous');
    assert.equal(totalRequests, 1, 'must NOT resend on uncertain transport error');
    assert.equal(connectCalls, 1);

    // Next push must reconnect to a new session and succeed.
    const r2 = await provider.send({ alert: makeAlert(), token: 'dev_token_1', etaMs, nowMs: nowMs + 1000 });
    assert.deepEqual(r2, { status: 'sent' });
    assert.equal(connectCalls, 2);

    // Idle session close between pushes must also trigger clean reconnect on next push.
    sessions[1].closed = true;
    sessions[1].emit('close');

    const r3 = await provider.send({ alert: makeAlert(), token: 'dev_token_1', etaMs, nowMs: nowMs + 2000 });
    assert.deepEqual(r3, { status: 'sent' });
    assert.equal(connectCalls, 3);
  } finally {
    await provider.close();
  }
});

test('ApnsProvider settles stream timeout as ambiguous without resend, retires session for next push, and drains old peer safely', async () => {
  const nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const etaMs = nowMs + 5 * 60 * 1000;

  // Case 1: Single timed-out stream retires the session without resend; next push opens a fresh session.
  let connectCalls = 0;
  let requestCount = 0;
  let firstStream = null;
  const sessions = [];

  const provider = new ApnsProvider(makeApnsConfig({ timeoutMs: 30 }), {
    http2Connect: () => {
      connectCalls += 1;
      const session = new FakeHttp2Session((stream) => {
        requestCount += 1;
        if (requestCount === 1) {
          firstStream = stream;
          // Intentionally never respond to trigger stream timeout.
          return;
        }
        queueMicrotask(() => {
          stream.emit('response', { ':status': 200 });
          stream.emit('end');
        });
      });
      sessions.push(session);
      return session;
    },
  });

  try {
    const r1 = await provider.send({ alert: makeAlert(), token: 'dev_token_1', etaMs, nowMs });
    assert.deepEqual(r1, { status: 'ambiguous', reason: 'apns_timeout' });
    assert.equal(requestCount, 1, 'must NOT resend after stream timeout');
    assert.equal(firstStream.closed, true, 'timed-out stream must be cancelled');
    assert.equal(firstStream.closeCode, http2.constants.NGHTTP2_CANCEL);
    assert.equal(sessions[0].closed, true, 'idle timed-out session must close gracefully');
    assert.equal(sessions[0].destroyed, false, 'timed-out session must not be destroyed');

    const r2 = await provider.send({ alert: makeAlert(), token: 'dev_token_2', etaMs, nowMs: nowMs + 100 });
    assert.deepEqual(r2, { status: 'sent' });
    assert.equal(connectCalls, 2, 'next push after timeout must open a fresh HTTP/2 session');
    assert.equal(requestCount, 2, 'must not resend the timed-out notification');
  } finally {
    await provider.close();
  }

  // Case 2: Concurrent in-flight peer on the timed-out session drains safely while next push uses a new session.
  let peerConnectCalls = 0;
  let peerRequestCount = 0;
  const peerSessions = [];
  const oldSessionStreams = [];

  const provider2 = new ApnsProvider(makeApnsConfig({ timeoutMs: 1000 }), {
    http2Connect: () => {
      peerConnectCalls += 1;
      const session = new FakeHttp2Session((stream, _headers, _body, sess) => {
        peerRequestCount += 1;
        if (sess === peerSessions[0]) {
          oldSessionStreams.push(stream);
          return;
        }
        queueMicrotask(() => {
          stream.emit('response', { ':status': 200 });
          stream.emit('end');
        });
      });
      peerSessions.push(session);
      return session;
    },
  });

  try {
    const p1 = provider2.send({ alert: makeAlert(), token: 'dev_token_1', etaMs, nowMs });
    const p2 = provider2.send({ alert: makeAlert(), token: 'dev_token_2', etaMs, nowMs });
    assert.equal(peerConnectCalls, 1);
    assert.equal(oldSessionStreams.length, 2);

    // Trigger timeout on stream 1 while peer stream 2 is still in flight on session 1.
    oldSessionStreams[0].emit('timeout');
    const r1 = await p1;
    assert.deepEqual(r1, { status: 'ambiguous', reason: 'apns_timeout' });
    assert.equal(oldSessionStreams[0].closed, true);
    assert.equal(oldSessionStreams[0].closeCode, http2.constants.NGHTTP2_CANCEL);
    assert.equal(peerSessions[0].closed, false, 'old session must stay open until concurrent peer drains');
    assert.equal(peerSessions[0].destroyed, false, 'concurrent peer must not be destroyed early');

    // Next independent push opens a second session while old session is still draining.
    const r3 = await provider2.send({ alert: makeAlert(), token: 'dev_token_3', etaMs, nowMs: nowMs + 100 });
    assert.deepEqual(r3, { status: 'sent' });
    assert.equal(peerConnectCalls, 2, 'next push must open a second session');
    assert.equal(peerRequestCount, 3, 'timed-out push must not be resent');

    // Concurrent peer on old session finishes cleanly and triggers graceful close of session 1.
    oldSessionStreams[1].emit('response', { ':status': 200 });
    oldSessionStreams[1].emit('end');
    const r2 = await p2;
    assert.deepEqual(r2, { status: 'sent' });
    assert.equal(peerSessions[0].closed, true, 'drained old session must close once last peer finishes');
    assert.equal(peerSessions[0].destroyed, false);

    // Let old session close event fire and verify it does not clear the new active session.
    await new Promise((resolve) => queueMicrotask(resolve));
    const r4 = await provider2.send({ alert: makeAlert(), token: 'dev_token_4', etaMs, nowMs: nowMs + 200 });
    assert.deepEqual(r4, { status: 'sent' });
    assert.equal(peerConnectCalls, 2, 'old session close must not clear the new active session');
  } finally {
    await provider2.close();
  }
});

test('ApnsProvider clears cached JWT on ExpiredProviderToken and retries once with fresh JWT and stable apns-id', async () => {
  let fakeNowMs = Date.parse('2026-12-09T01:00:00.000Z');
  let connectCalls = 0;
  const seenHeaders = [];

  const provider = new ApnsProvider(makeApnsConfig(), {
    now: () => fakeNowMs,
    http2Connect: () => {
      connectCalls += 1;
      return new FakeHttp2Session((stream, headers) => {
        seenHeaders.push({ ...headers });
        if (seenHeaders.length === 1) {
          fakeNowMs += 10_000;
          queueMicrotask(() => {
            stream.emit('response', { ':status': 403 });
            stream.emit('data', Buffer.from(JSON.stringify({ reason: 'ExpiredProviderToken' })));
            stream.emit('end');
          });
          return;
        }
        queueMicrotask(() => {
          stream.emit('response', { ':status': 200 });
          stream.emit('end');
        });
      });
    },
  });

  try {
    // Pre-populate cached JWT at t0.
    const staleJwt = provider.getAuthJwt(fakeNowMs);
    const alert = makeAlert({
      delivery_event_id: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
      expires_at: fakeNowMs + 10 * 60 * 1000,
    });
    const etaMs = fakeNowMs + 5 * 60 * 1000;

    const result = await provider.send({ alert, token: 'dev_token_1', etaMs, nowMs: fakeNowMs });
    assert.deepEqual(result, { status: 'sent' });
    assert.equal(connectCalls, 1, 'auth retry reuses the live HTTP/2 session');
    assert.equal(seenHeaders.length, 2, 'must retry once with a fresh JWT');
    assert.equal(seenHeaders[0].authorization, `bearer ${staleJwt}`);
    assert.notEqual(seenHeaders[1].authorization, `bearer ${staleJwt}`, 'retry must mint a fresh JWT');
    assert.equal(seenHeaders[0]['apns-id'], alert.delivery_event_id);
    assert.equal(seenHeaders[1]['apns-id'], alert.delivery_event_id, 'retry must preserve stable apns-id');
    assert.equal(provider.cachedJwt, seenHeaders[1].authorization.slice('bearer '.length));
  } finally {
    await provider.close();
  }
});

test('ApnsProvider bounds InvalidProviderToken retry to once and skips retry past ETA or expiry', async () => {
  // Case 1: Persistent InvalidProviderToken -> at most 1 retry (2 total requests), returns permanent_error.
  let fakeNowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const seenCase1 = [];
  const provider1 = new ApnsProvider(makeApnsConfig(), {
    now: () => fakeNowMs,
    http2Connect: () => new FakeHttp2Session((stream, headers) => {
      seenCase1.push({ ...headers });
      fakeNowMs += 2000;
      queueMicrotask(() => {
        stream.emit('response', { ':status': 403 });
        stream.emit('data', Buffer.from(JSON.stringify({ reason: 'InvalidProviderToken' })));
        stream.emit('end');
      });
    }),
  });

  try {
    const alert = makeAlert({
      delivery_event_id: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
      expires_at: fakeNowMs + 10 * 60 * 1000,
    });
    const res = await provider1.send({
      alert,
      token: 'dev_token_1',
      etaMs: fakeNowMs + 5 * 60 * 1000,
      nowMs: fakeNowMs,
    });
    assert.deepEqual(res, { status: 'permanent_error', reason: 'InvalidProviderToken' });
    assert.equal(seenCase1.length, 2, 'retry must be bounded to 1 fresh-JWT retry');
    assert.notEqual(seenCase1[0].authorization, seenCase1[1].authorization);
    assert.equal(seenCase1[0]['apns-id'], seenCase1[1]['apns-id']);
    assert.equal(provider1.cachedJwt, null, 'rejected JWT must be cleared from cache');
  } finally {
    await provider1.close();
  }

  // Case 2: ExpiredProviderToken when clock reaches/passes ETA -> clears JWT cache, does NOT retry.
  let clock2 = Date.parse('2026-12-09T01:00:00.000Z');
  let requestsCase2 = 0;
  const provider2 = new ApnsProvider(makeApnsConfig(), {
    now: () => clock2,
    http2Connect: () => new FakeHttp2Session((stream) => {
      requestsCase2 += 1;
      // Advance clock past ETA while the first attempt is in flight.
      clock2 += 60_000;
      queueMicrotask(() => {
        stream.emit('response', { ':status': 403 });
        stream.emit('data', Buffer.from(JSON.stringify({ reason: 'ExpiredProviderToken' })));
        stream.emit('end');
      });
    }),
  });

  try {
    provider2.getAuthJwt(clock2);
    const alert = makeAlert({ expires_at: clock2 + 10 * 60 * 1000 });
    const res = await provider2.send({
      alert,
      token: 'dev_token_2',
      etaMs: clock2 + 30_000,
      nowMs: clock2,
    });
    assert.deepEqual(res, { status: 'permanent_error', reason: 'ExpiredProviderToken' });
    assert.equal(requestsCase2, 1, 'must NOT retry once ETA has passed');
    assert.equal(provider2.cachedJwt, null, 'must still invalidate cached JWT');
  } finally {
    await provider2.close();
  }

  // Case 3: ExpiredProviderToken when clock reaches/passes job expires_at -> clears JWT cache, does NOT retry.
  let clock3 = Date.parse('2026-12-09T01:00:00.000Z');
  let requestsCase3 = 0;
  const provider3 = new ApnsProvider(makeApnsConfig(), {
    now: () => clock3,
    http2Connect: () => new FakeHttp2Session((stream) => {
      requestsCase3 += 1;
      clock3 += 20_000;
      queueMicrotask(() => {
        stream.emit('response', { ':status': 403 });
        stream.emit('data', Buffer.from(JSON.stringify({ reason: 'ExpiredProviderToken' })));
        stream.emit('end');
      });
    }),
  });

  try {
    provider3.getAuthJwt(clock3);
    const alert = makeAlert({ expires_at: clock3 + 15_000 });
    const res = await provider3.send({
      alert,
      token: 'dev_token_3',
      etaMs: clock3 + 5 * 60 * 1000,
      nowMs: clock3,
    });
    assert.deepEqual(res, { status: 'permanent_error', reason: 'ExpiredProviderToken' });
    assert.equal(requestsCase3, 1, 'must NOT retry once alert expires_at has passed');
    assert.equal(provider3.cachedJwt, null, 'must still invalidate cached JWT');
  } finally {
    await provider3.close();
  }
});

test('APNs expiration and FCM TTL honor actual expiry without a 30s floor past min(job expiry, ETA + grace)', async () => {
  const nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const nowSec = Math.floor(nowMs / 1000);

  // Job expiry 10s ahead (< 30s): must honor 10s, not bump to 30s.
  const tightJobExpSec = computeApnsExpirationEpochSeconds({
    etaMs: nowMs + 5 * 60 * 1000,
    expiresAtMs: nowMs + 10_000,
    nowMs,
  });
  assert.equal(tightJobExpSec, nowSec + 10);

  // ETA + short grace is 8s ahead (< 30s): must honor 8s, not bump to 30s.
  const etaMsNearGrace = nowMs - (PUSH_ETA_GRACE_SECONDS - 8) * 1000;
  const tightEtaGraceSec = computeApnsExpirationEpochSeconds({
    etaMs: etaMsNearGrace,
    expiresAtMs: nowMs + 30 * 60 * 1000,
    nowMs,
  });
  assert.equal(tightEtaGraceSec, nowSec + 8);

  // Already expired: must return 0 (do not store), never a future timestamp.
  const expiredSec = computeApnsExpirationEpochSeconds({
    etaMs: nowMs + 5 * 60 * 1000,
    expiresAtMs: nowMs - 5_000,
    nowMs,
  });
  assert.equal(expiredSec, 0);

  // Verify FCM TTL honors the same actual expiry ceiling without a 30s floor.
  const tightAlert = makeAlert({ expires_at: nowMs + 10_000 });
  const fcmTight = buildFcmMessage({
    alert: tightAlert,
    token: 'fake_fcm_token',
    etaMs: nowMs + 5 * 60 * 1000,
    nowMs,
    appUrlScheme: 'hkcardash',
  });
  assert.equal(fcmTight.message.android.ttl, '10s');

  const expiredAlert = makeAlert({ expires_at: nowMs - 5_000 });
  const fcmExpired = buildFcmMessage({
    alert: expiredAlert,
    token: 'fake_fcm_token',
    etaMs: nowMs + 5 * 60 * 1000,
    nowMs,
    appUrlScheme: 'hkcardash',
  });
  assert.equal(fcmExpired.message.android.ttl, '0s');

  // Verify ApnsProvider sends the exact honored apns-expiration header.
  let sentExpirationHeader = null;
  const provider = new ApnsProvider(makeApnsConfig(), {
    now: () => nowMs,
    http2Connect: () => new FakeHttp2Session((stream, headers) => {
      sentExpirationHeader = headers['apns-expiration'];
      queueMicrotask(() => {
        stream.emit('response', { ':status': 200 });
        stream.emit('end');
      });
    }),
  });

  try {
    const res = await provider.send({
      alert: tightAlert,
      token: 'dev_token_tight',
      etaMs: nowMs + 5 * 60 * 1000,
      nowMs,
    });
    assert.deepEqual(res, { status: 'sent' });
    assert.equal(sentExpirationHeader, String(nowSec + 10));
  } finally {
    await provider.close();
  }
});

test('scheduled push stays tappable until ETA + grace while APNs expiration and FCM TTL stop at window end; immediate payload unchanged', async () => {
  const notifyFromMs = Date.parse('2026-12-09T07:00:00+08:00');
  const notifyUntilMs = Date.parse('2026-12-09T07:30:00+08:00');
  const etaMs = Date.parse('2026-12-09T07:35:00+08:00');
  const sendNowMs = Date.parse('2026-12-09T07:29:00+08:00');
  const tapAtMs = Date.parse('2026-12-09T07:31:00+08:00');
  const tapExpiryMs = Date.parse('2026-12-09T07:37:00+08:00');
  const windowEndSec = Math.floor(notifyUntilMs / 1000);
  assert.equal(etaMs + PUSH_ETA_GRACE_SECONDS * 1000, tapExpiryMs, 'shared 2 minute ETA grace');

  const scheduled = makeAlert({ notify_from: notifyFromMs, expires_at: notifyUntilMs, lead_minutes: 10 });
  const immediate = makeAlert({ notify_from: null, expires_at: notifyUntilMs, lead_minutes: 10 });

  // FCM: data expiresAt is the tap deadline; android.ttl still ends at the window end.
  const fcmScheduled = buildFcmMessage({
    alert: scheduled,
    token: 'fake_fcm_token',
    etaMs,
    nowMs: sendNowMs,
    appUrlScheme: 'hkcardash',
  });
  assert.equal(fcmScheduled.message.data.expiresAt, new Date(tapExpiryMs).toISOString());
  assert.ok(Date.parse(fcmScheduled.message.data.expiresAt) > tapAtMs, 'tap at 07:31 must still open the stop');
  assert.equal(fcmScheduled.message.data.etaAt, new Date(etaMs).toISOString());
  assert.equal(fcmScheduled.message.android.ttl, '60s');

  const fcmImmediate = buildFcmMessage({
    alert: immediate,
    token: 'fake_fcm_token',
    etaMs,
    nowMs: sendNowMs,
    appUrlScheme: 'hkcardash',
  });
  assert.equal(fcmImmediate.message.data.expiresAt, new Date(notifyUntilMs).toISOString());
  assert.equal(fcmImmediate.message.android.ttl, '60s');

  // Scheduled send whose ETA + grace falls before the window end keeps the window end.
  const earlyNowMs = Date.parse('2026-12-09T07:05:00+08:00');
  const earlyEtaMs = Date.parse('2026-12-09T07:10:00+08:00');
  const fcmEarly = buildFcmMessage({
    alert: scheduled,
    token: 'fake_fcm_token',
    etaMs: earlyEtaMs,
    nowMs: earlyNowMs,
    appUrlScheme: 'hkcardash',
  });
  assert.equal(fcmEarly.message.data.expiresAt, new Date(notifyUntilMs).toISOString());
  assert.equal(fcmEarly.message.android.ttl, `${5 * 60 + PUSH_ETA_GRACE_SECONDS}s`);

  // APNs: body expiresAt is the tap deadline; apns-expiration stays at the window end.
  const sent = [];
  const provider = new ApnsProvider(makeApnsConfig(), {
    now: () => sendNowMs,
    http2Connect: () => new FakeHttp2Session((stream, headers, body) => {
      sent.push({
        expiration: headers['apns-expiration'],
        payload: JSON.parse(body.toString('utf8')),
      });
      queueMicrotask(() => {
        stream.emit('response', { ':status': 200 });
        stream.emit('end');
      });
    }),
  });

  try {
    assert.deepEqual(
      await provider.send({ alert: scheduled, token: 'dev_token_scheduled', etaMs, nowMs: sendNowMs }),
      { status: 'sent' },
    );
    assert.deepEqual(
      await provider.send({ alert: immediate, token: 'dev_token_immediate', etaMs, nowMs: sendNowMs }),
      { status: 'sent' },
    );
  } finally {
    await provider.close();
  }

  assert.equal(sent.length, 2);
  assert.equal(sent[0].payload.expiresAt, new Date(tapExpiryMs).toISOString());
  assert.equal(sent[0].payload.etaAt, new Date(etaMs).toISOString());
  assert.equal(Number(sent[0].expiration), windowEndSec);
  assert.ok(Number(sent[0].expiration) <= windowEndSec);
  assert.equal(sent[1].payload.expiresAt, new Date(notifyUntilMs).toISOString());
  assert.equal(Number(sent[1].expiration), windowEndSec);
});
