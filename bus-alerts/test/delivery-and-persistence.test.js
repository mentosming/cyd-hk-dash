import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { createApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { generateInstallationSecret, generateUuidV4 } from '../src/crypto.js';

function makeFakeKmb({ stopEtaFn }) {
  const etaCalls = [];
  return {
    etaCalls,
    async validateAndResolveStop({ stopSequence }) {
      return { ok: true, stopSequence: stopSequence ?? 4, stopName: '尖沙咀碼頭' };
    },
    async getStopEta(stopId) {
      etaCalls.push(stopId);
      return stopEtaFn(stopId);
    },
  };
}

function makeFreshEtaResponse(nowMs, etaOffsetMs, extraItems = []) {
  return {
    type: 'StopETA',
    version: '1.0',
    data_timestamp: new Date(nowMs - 5000).toISOString(),
    data: [
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: new Date(nowMs + etaOffsetMs).toISOString(),
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: new Date(nowMs - 5000).toISOString(),
      },
      ...extraItems,
    ],
  };
}

function seedInstallAndAlert(app, { platform = 'ios', nowMs, leadMinutes = 5, stopId = '0123456789ABCDEF' }) {
  const installId = generateUuidV4();
  const alertId = generateUuidV4();
  const secret = generateInstallationSecret();
  const token = platform === 'ios' ? 'c'.repeat(64) : 'fcm_registration_token_sample_1234567890';

  app.store.upsertInstallation({
    installId,
    secretDigest: '0'.repeat(64),
    platform,
    token,
    nowMs,
    maxInstallations: 1000,
  });

  app.store.createAlertTransactional({
    installId,
    alertId,
    stopId,
    route: '1A',
    direction: 'O',
    serviceType: 1,
    requestedStopSequence: 4,
    stopSequence: 4,
    stopName: '尖沙咀碼頭',
    leadMinutes,
    nowMs,
    expiresAtMs: nowMs + 60 * 60 * 1000,
    maxActivePerInstall: 5,
    maxGlobalActive: 1000,
  });

  return { installId, alertId, secret, token };
}

test('live concurrency: two simultaneous poll ticks deliver at-most-once and group same station into 1 KMB call per tick', async (t) => {
  let nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const kmb = makeFakeKmb({
    stopEtaFn: () => makeFreshEtaResponse(nowMs, 2 * 60_000),
  });

  const sentEvents = [];
  const providers = {
    ios: {
      async send({ alert }) {
        await new Promise((r) => setTimeout(r, 20));
        sentEvents.push({ alertId: alert.id, eventId: alert.delivery_event_id });
        return { status: 'sent' };
      },
    },
    android: { async send() { return { status: 'sent' }; } },
  };

  const config = loadConfig({ DB_PATH: ':memory:', PORT: '0' });
  const app = createApp({ config, kmbClient: kmb, providers, now: () => nowMs, autoStartPoller: false });
  t.after(() => app.close());

  // Two alerts at the SAME stop, already within lead time on enqueue
  const a1 = seedInstallAndAlert(app, { nowMs, leadMinutes: 5 });
  const a2 = seedInstallAndAlert(app, { nowMs, leadMinutes: 5 });

  // Run two ticks concurrently to test atomic armed -> sending claim
  await Promise.all([app.poller.runTick(), app.poller.runTick()]);

  assert.equal(sentEvents.length, 2, 'Each alert must be delivered at most once');
  const deliveredIds = new Set(sentEvents.map((e) => e.alertId));
  assert.deepEqual(deliveredIds, new Set([a1.alertId, a2.alertId]));

  // Each tick polled the shared stop only ONCE (2 ticks -> 2 total KMB calls, not 4)
  assert.equal(kmb.etaCalls.length, 2);

  assert.equal(app.store.getAlert(a1.installId, a1.alertId).state, 'sent');
  assert.equal(app.store.getAlert(a2.installId, a2.alertId).state, 'sent');
});

test('temporary rejection retries with stable event ID before ETA/expiry; ambiguous timeout fails with no resend', async (t) => {
  let nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const kmb = makeFakeKmb({
    stopEtaFn: () => makeFreshEtaResponse(nowMs, 3 * 60_000),
  });

  const attempts = [];
  let mode = 'retryable';
  const providers = {
    ios: {
      async send({ alert }) {
        attempts.push({ alertId: alert.id, eventId: alert.delivery_event_id });
        if (mode === 'retryable') {
          mode = 'sent';
          return { status: 'retryable', retryAfterMs: 5000, reason: 'ServiceUnavailable' };
        }
        if (mode === 'ambiguous') {
          return { status: 'ambiguous', reason: 'apns_timeout' };
        }
        return { status: 'sent' };
      },
    },
    android: { async send() { return { status: 'sent' }; } },
  };

  const config = loadConfig({ DB_PATH: ':memory:', PORT: '0', RETRY_BASE_DELAY_MS: '5000' });
  const app = createApp({ config, kmbClient: kmb, providers, now: () => nowMs, autoStartPoller: false });
  t.after(() => app.close());

  const a1 = seedInstallAndAlert(app, { nowMs });

  // Tick 1: temporary rejection -> back to armed with next_retry_at
  await app.poller.runTick();
  const afterFail1 = app.store.getAlert(a1.installId, a1.alertId);
  assert.equal(afterFail1.state, 'armed');
  assert.equal(afterFail1.attempts, 1);
  assert.ok(afterFail1.delivery_event_id);
  assert.equal(afterFail1.next_retry_at, nowMs + 5000);

  // Tick before retryAt: must NOT send yet
  nowMs += 2000;
  await app.poller.runTick();
  assert.equal(attempts.length, 1);

  // Tick at retryAt: retries with SAME stable delivery_event_id and succeeds
  nowMs += 4000;
  await app.poller.runTick();
  assert.equal(attempts.length, 2);
  assert.equal(attempts[0].eventId, attempts[1].eventId, 'Retry must preserve stable event ID');
  assert.equal(app.store.getAlert(a1.installId, a1.alertId).state, 'sent');

  // Ambiguous timeout -> failed (delivery_unknown), NEVER retried
  mode = 'ambiguous';
  const a2 = seedInstallAndAlert(app, { nowMs });
  await app.poller.runTick();
  const afterTimeout = app.store.getAlert(a2.installId, a2.alertId);
  assert.equal(afterTimeout.state, 'failed');
  assert.equal(afterTimeout.failure_reason, 'delivery_unknown');

  nowMs += 10_000;
  await app.poller.runTick();
  assert.equal(attempts.filter((x) => x.alertId === a2.alertId).length, 1, 'No resend after ambiguous timeout');
});

test('FCM UNREGISTERED disables token while non-UNREGISTERED errors do not; expiry never wipes sending row', async (t) => {
  let nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const kmb = makeFakeKmb({
    stopEtaFn: () => makeFreshEtaResponse(nowMs, 2 * 60_000),
  });

  let fcmResponse = { status: 'token_invalid', reason: 'UNREGISTERED' };
  const providers = {
    ios: { async send() { return { status: 'sent' }; } },
    android: { async send() { return fcmResponse; } },
  };

  const config = loadConfig({ DB_PATH: ':memory:', PORT: '0' });
  const app = createApp({ config, kmbClient: kmb, providers, now: () => nowMs, autoStartPoller: false });
  t.after(() => app.close());

  const a1 = seedInstallAndAlert(app, { platform: 'android', nowMs });
  await app.poller.runTick();
  assert.equal(app.store.getAlert(a1.installId, a1.alertId).state, 'failed');
  assert.equal(app.store.getInstallation(a1.installId).token_disabled, 1);

  // Permanent non-UNREGISTERED error must NOT disable token
  fcmResponse = { status: 'permanent_error', reason: 'INVALID_ARGUMENT' };
  const a2 = seedInstallAndAlert(app, { platform: 'android', nowMs });
  await app.poller.runTick();
  assert.equal(app.store.getAlert(a2.installId, a2.alertId).state, 'failed');
  assert.equal(app.store.getInstallation(a2.installId).token_disabled, 0);

  // Expiry never wipes an in-flight 'sending' row
  const a3 = seedInstallAndAlert(app, { platform: 'ios', nowMs });
  app.store.claimAlertForDelivery({
    installId: a3.installId,
    alertId: a3.alertId,
    deliveryEventId: generateUuidV4(),
    matchedEtaIso: new Date(nowMs + 60_000).toISOString(),
    nowMs,
  });
  app.store.expireArmedAlerts(nowMs + 2 * 60 * 60 * 1000);
  assert.equal(app.store.getAlert(a3.installId, a3.alertId).state, 'sending');
});

test('process restart persistence: recovers legacy sending -> failed delivery_unknown_restart and preserves SQLite state', async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'bus-alerts-test-'));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));
  const dbPath = path.join(tmpDir, 'alerts.sqlite');

  const nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const config = loadConfig({ DB_PATH: dbPath, PORT: '0' });

  // Process 1: create armed + sending alerts, then close abruptly without completing send
  const app1 = createApp({ config, now: () => nowMs, autoStartPoller: false });
  const armed = seedInstallAndAlert(app1, { nowMs });
  const stuckSending = seedInstallAndAlert(app1, { nowMs });
  app1.store.claimAlertForDelivery({
    installId: stuckSending.installId,
    alertId: stuckSending.alertId,
    deliveryEventId: generateUuidV4(),
    matchedEtaIso: new Date(nowMs + 60_000).toISOString(),
    nowMs,
  });
  assert.equal(app1.store.getAlert(stuckSending.installId, stuckSending.alertId).state, 'sending');
  await app1.close();

  // Process 2: reopen same SQLite file
  const app2 = createApp({ config, now: () => nowMs + 10_000, autoStartPoller: false });
  t.after(() => app2.close());

  assert.equal(app2.recoveredInFlight, 1);
  const recoveredRow = app2.store.getAlert(stuckSending.installId, stuckSending.alertId);
  assert.equal(recoveredRow.state, 'failed');
  assert.equal(recoveredRow.failure_reason, 'delivery_unknown_restart');

  const persistedArmed = app2.store.getAlert(armed.installId, armed.alertId);
  assert.equal(persistedArmed.state, 'armed');
  assert.equal(persistedArmed.stop_name, '尖沙咀碼頭');
});
