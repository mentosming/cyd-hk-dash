import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { createApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { AlertStore, formatAlertDto } from '../src/db.js';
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

test('token rotation race: token_invalid for old claimed token does not disable newly rotated token', async (t) => {
  let nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const kmb = makeFakeKmb({
    stopEtaFn: () => makeFreshEtaResponse(nowMs, 2 * 60_000),
  });

  const oldToken = 'a'.repeat(64);
  const newToken = 'b'.repeat(64);
  let appRef = null;
  let targetInstallId = null;

  const providers = {
    ios: {
      async send({ token }) {
        assert.equal(token, oldToken);
        // Simulate client rotating push token while delivery with oldToken is in flight
        appRef.store.upsertInstallation({
          installId: targetInstallId,
          secretDigest: '0'.repeat(64),
          platform: 'ios',
          token: newToken,
          nowMs: nowMs + 500,
          maxInstallations: 1000,
        });
        nowMs += 1000;
        return { status: 'token_invalid', reason: 'BadDeviceToken' };
      },
    },
    android: { async send() { return { status: 'sent' }; } },
  };

  const config = loadConfig({ DB_PATH: ':memory:', PORT: '0' });
  const app = createApp({ config, kmbClient: kmb, providers, now: () => nowMs, autoStartPoller: false });
  appRef = app;
  t.after(() => app.close());

  targetInstallId = generateUuidV4();
  const alertId = generateUuidV4();
  app.store.upsertInstallation({
    installId: targetInstallId,
    secretDigest: '0'.repeat(64),
    platform: 'ios',
    token: oldToken,
    nowMs,
    maxInstallations: 1000,
  });
  app.store.createAlertTransactional({
    installId: targetInstallId,
    alertId,
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    requestedStopSequence: 4,
    stopSequence: 4,
    stopName: '尖沙咀碼頭',
    leadMinutes: 5,
    nowMs,
    expiresAtMs: nowMs + 60 * 60 * 1000,
    maxActivePerInstall: 5,
    maxGlobalActive: 1000,
  });

  await app.poller.runTick();

  const alertRow = app.store.getAlert(targetInstallId, alertId);
  assert.equal(alertRow.state, 'failed');
  assert.equal(alertRow.failure_reason, 'token_invalid');

  const installRow = app.store.getInstallation(targetInstallId);
  assert.equal(installRow.token, newToken);
  assert.equal(installRow.token_disabled, 0, 'New rotated token must remain enabled');
  assert.equal(installRow.token_disabled_reason, null);
});

test('bounded retention: prunes >7d terminal alerts and >90d abandoned installations in bounded batches on existing DB without removing armed/sending', async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'bus-alerts-retention-'));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));
  const dbPath = path.join(tmpDir, 'legacy.sqlite');

  const DAY_MS = 24 * 60 * 60 * 1000;
  const nowMs = Date.parse('2026-12-09T01:00:00.000Z');

  // Create a pre-existing legacy DB without the new retention indexes
  const legacyDb = new DatabaseSync(dbPath);
  legacyDb.exec(`
    CREATE TABLE installations (
      id TEXT PRIMARY KEY,
      secret_digest TEXT NOT NULL,
      platform TEXT NOT NULL CHECK(platform IN ('ios', 'android')),
      token TEXT NOT NULL,
      token_disabled INTEGER NOT NULL DEFAULT 0,
      token_disabled_reason TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE alerts (
      id TEXT NOT NULL,
      installation_id TEXT NOT NULL REFERENCES installations(id),
      stop_id TEXT NOT NULL,
      route TEXT NOT NULL,
      direction TEXT NOT NULL CHECK(direction IN ('O', 'I')),
      service_type INTEGER NOT NULL,
      requested_stop_sequence INTEGER,
      stop_sequence INTEGER NOT NULL,
      stop_name TEXT NOT NULL,
      lead_minutes INTEGER NOT NULL CHECK(lead_minutes IN (3, 5, 10)),
      state TEXT NOT NULL CHECK(state IN ('armed', 'sending', 'sent', 'cancelled', 'expired', 'failed')),
      created_at INTEGER NOT NULL,
      expires_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      last_polled_at INTEGER,
      next_retry_at INTEGER,
      attempts INTEGER NOT NULL DEFAULT 0,
      delivery_event_id TEXT,
      matched_eta_at TEXT,
      sent_at INTEGER,
      cancelled_at INTEGER,
      failure_reason TEXT,
      PRIMARY KEY (installation_id, id)
    );
  `);

  const activeInstallId = generateUuidV4();
  const abandonedOld1 = generateUuidV4();
  const abandonedOld2 = generateUuidV4();
  const abandonedOld3 = generateUuidV4();
  const recentUnusedInstall = generateUuidV4();
  const staleWithArmedInstall = generateUuidV4();

  const insertInstall = legacyDb.prepare(`
    INSERT INTO installations (id, secret_digest, platform, token, token_disabled, created_at, updated_at)
    VALUES (?, ?, 'ios', ?, 0, ?, ?)
  `);
  insertInstall.run(activeInstallId, '0'.repeat(64), 'a'.repeat(64), nowMs - 10 * DAY_MS, nowMs - 1 * DAY_MS);
  insertInstall.run(abandonedOld1, '0'.repeat(64), 'b'.repeat(64), nowMs - 100 * DAY_MS, nowMs - 95 * DAY_MS);
  insertInstall.run(abandonedOld2, '0'.repeat(64), 'c'.repeat(64), nowMs - 100 * DAY_MS, nowMs - 94 * DAY_MS);
  insertInstall.run(abandonedOld3, '0'.repeat(64), 'd'.repeat(64), nowMs - 100 * DAY_MS, nowMs - 93 * DAY_MS);
  insertInstall.run(recentUnusedInstall, '0'.repeat(64), 'e'.repeat(64), nowMs - 30 * DAY_MS, nowMs - 30 * DAY_MS);
  insertInstall.run(staleWithArmedInstall, '0'.repeat(64), 'f'.repeat(64), nowMs - 100 * DAY_MS, nowMs - 95 * DAY_MS);

  const insertAlert = legacyDb.prepare(`
    INSERT INTO alerts (
      id, installation_id, stop_id, route, direction, service_type,
      requested_stop_sequence, stop_sequence, stop_name, lead_minutes,
      state, created_at, expires_at, updated_at
    ) VALUES (?, ?, '0123456789ABCDEF', '1A', 'O', 1, 4, 4, '尖沙咀碼頭', 5, ?, ?, ?, ?)
  `);

  const oldSentId = generateUuidV4();
  const oldCancelledId = generateUuidV4();
  const oldFailedId = generateUuidV4();
  const recentSentId = generateUuidV4();
  const oldArmedId = generateUuidV4();

  insertAlert.run(oldSentId, activeInstallId, 'sent', nowMs - 10 * DAY_MS, nowMs - 9 * DAY_MS, nowMs - 10 * DAY_MS);
  insertAlert.run(oldCancelledId, activeInstallId, 'cancelled', nowMs - 9 * DAY_MS, nowMs - 8 * DAY_MS, nowMs - 9 * DAY_MS);
  insertAlert.run(oldFailedId, activeInstallId, 'failed', nowMs - 8 * DAY_MS, nowMs - 7 * DAY_MS, nowMs - 8 * DAY_MS);
  insertAlert.run(recentSentId, activeInstallId, 'sent', nowMs - 6 * DAY_MS, nowMs - 5 * DAY_MS, nowMs - 6 * DAY_MS);
  insertAlert.run(oldArmedId, staleWithArmedInstall, 'armed', nowMs - 10 * DAY_MS, nowMs + DAY_MS, nowMs - 10 * DAY_MS);
  legacyDb.close();

  const kmb = makeFakeKmb({
    stopEtaFn: () => ({ type: 'StopETA', data_timestamp: new Date(nowMs - 5000).toISOString(), data: [] }),
  });
  const config = loadConfig({
    DB_PATH: dbPath,
    PORT: '0',
    RETENTION_PRUNE_BATCH_SIZE: '2',
  });
  const app = createApp({
    config,
    kmbClient: kmb,
    providers: {
      ios: { async send() { return { status: 'sent' }; } },
      android: { async send() { return { status: 'sent' }; } },
    },
    now: () => nowMs,
    autoStartPoller: false,
  });
  t.after(() => app.close());

  // Verify non-destructive index creation on existing DB
  const indexes = app.store.db.prepare(
    "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN ('idx_alerts_state_updated', 'idx_installations_updated')",
  ).all().map((r) => r.name);
  assert.deepEqual(new Set(indexes), new Set(['idx_alerts_state_updated', 'idx_installations_updated']));

  // Add an old 'sending' alert directly to verify retention never deletes sending rows
  const oldSendingId = generateUuidV4();
  app.store.db.prepare(`
    INSERT INTO alerts (
      id, installation_id, stop_id, route, direction, service_type,
      requested_stop_sequence, stop_sequence, stop_name, lead_minutes,
      state, created_at, expires_at, updated_at
    ) VALUES (?, ?, '0123456789ABCDEF', '1A', 'O', 1, 4, 4, '尖沙咀碼頭', 5, 'sending', ?, ?, ?)
  `).run(oldSendingId, activeInstallId, nowMs - 10 * DAY_MS, nowMs + DAY_MS, nowMs - 10 * DAY_MS);

  // Tick 1: bounded batch size = 2 prunes at most 2 old terminal alerts and 2 abandoned installations
  const tick1 = await app.poller.runTick();
  assert.equal(tick1.prunedAlerts, 2);
  assert.equal(tick1.prunedInstallations, 2);

  assert.equal(app.store.getAlert(activeInstallId, oldSentId), null);
  assert.equal(app.store.getAlert(activeInstallId, oldCancelledId), null);
  assert.ok(app.store.getAlert(activeInstallId, oldFailedId), '3rd old terminal alert waits for next bounded batch');
  assert.ok(app.store.getAlert(activeInstallId, recentSentId), 'Recent (<7d) terminal alert preserved');
  assert.equal(app.store.getAlert(staleWithArmedInstall, oldArmedId)?.state, 'armed');
  assert.equal(app.store.getAlert(activeInstallId, oldSendingId)?.state, 'sending');
  assert.ok(app.store.getInstallation(staleWithArmedInstall), 'Installation with armed alert preserved');
  assert.ok(app.store.getInstallation(recentUnusedInstall), 'Recent (<90d) installation preserved');

  // Tick 2: finishes remaining 1 old terminal alert and 1 abandoned installation
  const tick2 = await app.poller.runTick();
  assert.equal(tick2.prunedAlerts, 1);
  assert.equal(tick2.prunedInstallations, 1);
  assert.equal(app.store.getAlert(activeInstallId, oldFailedId), null);
  assert.equal(app.store.getInstallation(abandonedOld3), null);
  assert.equal(app.store.getAlert(staleWithArmedInstall, oldArmedId)?.state, 'armed');
  assert.equal(app.store.getAlert(activeInstallId, oldSendingId)?.state, 'sending');
});

test('failing stop is marked polled in finally (no starvation) and ETA eligibility is rechecked immediately before send', async (t) => {
  let nowMs = Date.parse('2026-12-09T01:00:00.000Z');
  const stopBad = 'AAAAAAAAAAAAAAAA';
  const stopGood = 'BBBBBBBBBBBBBBBB';

  const kmb = makeFakeKmb({
    stopEtaFn: (stopId) => {
      if (stopId === stopBad) {
        throw new Error('upstream_timeout');
      }
      return makeFreshEtaResponse(nowMs, 30_000);
    },
  });

  const deliveredIds = [];
  const providers = {
    ios: {
      async send({ alert }) {
        deliveredIds.push(alert.id);
        // Advance clock past ETA while delivering the first alert at stopGood
        nowMs += 45_000;
        return { status: 'sent' };
      },
    },
    android: { async send() { return { status: 'sent' }; } },
  };

  const config = loadConfig({
    DB_PATH: ':memory:',
    PORT: '0',
    MAX_STOPS_PER_TICK: '1',
    MAX_UPSTREAM_CONCURRENCY: '1',
  });
  const app = createApp({ config, kmbClient: kmb, providers, now: () => nowMs, autoStartPoller: false });
  t.after(() => app.close());

  const badAlert = seedInstallAndAlert(app, { nowMs, stopId: stopBad });
  const goodAlert1 = seedInstallAndAlert(app, { nowMs: nowMs + 1, stopId: stopGood });
  const goodAlert2 = seedInstallAndAlert(app, { nowMs: nowMs + 2, stopId: stopGood });

  // Tick 1: picks stopBad (created earliest), fails, and marks stopBad polled in finally
  const t1 = await app.poller.runTick();
  assert.equal(t1.stopsPolled, 0);
  assert.deepEqual(kmb.etaCalls, [stopBad]);
  assert.ok(app.store.getAlert(badAlert.installId, badAlert.alertId).last_polled_at > 0);

  // Tick 2: stopBad is NOT starving stopGood; stopGood is polled.
  // goodAlert1 is delivered (advancing clock by 45s past the 30s ETA), so goodAlert2 must NOT be sent late.
  nowMs += 1000;
  const t2 = await app.poller.runTick();
  assert.equal(t2.stopsPolled, 1);
  assert.equal(t2.sent, 1);
  assert.deepEqual(kmb.etaCalls, [stopBad, stopGood]);
  assert.deepEqual(deliveredIds, [goodAlert1.alertId]);
  assert.equal(app.store.getAlert(goodAlert1.installId, goodAlert1.alertId).state, 'sent');
  assert.equal(app.store.getAlert(goodAlert2.installId, goodAlert2.alertId).state, 'armed');
});

test('scheduled KMB window sends the first qualifying ETA inside the notify window and not before it', async (t) => {
  let nowMs = Date.parse('2026-12-09T06:59:00+08:00');
  const notifyFromMs = Date.parse('2026-12-09T07:00:00+08:00');
  const notifyUntilMs = Date.parse('2026-12-09T07:30:00+08:00');
  const etaMs = Date.parse('2026-12-09T07:35:00+08:00');
  const sends = [];

  const kmb = makeFakeKmb({
    stopEtaFn: () => ({
      type: 'StopETA',
      data_timestamp: new Date(nowMs - 5000).toISOString(),
      data: [{
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta: new Date(etaMs).toISOString(),
        rmk_en: '',
        rmk_tc: '',
        rmk_sc: '',
        data_timestamp: new Date(nowMs - 5000).toISOString(),
      }],
    }),
  });

  const providers = {
    ios: {
      async send({ alert }) {
        sends.push(alert.delivery_event_id);
        if (sends.length === 1) return { status: 'retryable', reason: 'temporary_rejection' };
        return { status: 'sent' };
      },
    },
    android: { async send() { return { status: 'sent' }; } },
  };

  const config = loadConfig({
    DB_PATH: ':memory:',
    PORT: '0',
    RETRY_BASE_DELAY_MS: '1000',
    RETRY_MAX_DELAY_MS: '1000',
  });
  const app = createApp({ config, kmbClient: kmb, providers, now: () => nowMs, autoStartPoller: false });
  t.after(() => app.close());

  const installId = generateUuidV4();
  const alertId = generateUuidV4();
  app.store.upsertInstallation({
    installId,
    secretDigest: '0'.repeat(64),
    platform: 'ios',
    token: 'c'.repeat(64),
    nowMs,
    maxInstallations: 1000,
  });
  const created = app.store.createAlertTransactional({
    installId,
    alertId,
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    requestedStopSequence: 4,
    stopSequence: 4,
    stopName: '尖沙咀碼頭',
    leadMinutes: 10,
    notifyFromMs,
    nowMs,
    expiresAtMs: notifyUntilMs,
    maxActivePerInstall: 5,
    maxGlobalActive: 1000,
  });
  assert.equal(created.status, 'created');

  await app.poller.runTick();
  assert.equal(kmb.etaCalls.length, 0);
  assert.equal(sends.length, 0);
  assert.equal(app.store.getAlert(installId, alertId).state, 'armed');

  nowMs = Date.parse('2026-12-09T07:25:00+08:00');
  await app.poller.runTick();
  assert.equal(kmb.etaCalls.length, 1);
  assert.equal(sends.length, 1);
  assert.equal(app.store.getAlert(installId, alertId).state, 'armed');

  nowMs += 1000;
  await app.poller.runTick();
  assert.equal(sends.length, 2);
  assert.equal(sends[0], sends[1]);
  assert.equal(app.store.getAlert(installId, alertId).state, 'sent');

  await app.poller.runTick();
  assert.equal(sends.length, 2);
  assert.equal(kmb.etaCalls.length, 2);
});

test('scheduled alert already inside the lead at window start sends then', async (t) => {
  const nowMs = Date.parse('2026-12-09T07:00:00+08:00');
  const etaMs = Date.parse('2026-12-09T07:05:00+08:00');
  const sends = [];
  const kmb = makeFakeKmb({
    stopEtaFn: () => ({
      data_timestamp: new Date(nowMs - 1000).toISOString(),
      data: [{
        route: '1A', dir: 'O', service_type: 1, seq: 4,
        eta: new Date(etaMs).toISOString(),
        rmk_en: '', rmk_tc: '', rmk_sc: '',
        data_timestamp: new Date(nowMs - 1000).toISOString(),
      }],
    }),
  });
  const app = createApp({
    config: loadConfig({ DB_PATH: ':memory:', PORT: '0' }),
    kmbClient: kmb,
    providers: {
      ios: { async send() { sends.push(1); return { status: 'sent' }; } },
      android: { async send() { return { status: 'sent' }; } },
    },
    now: () => nowMs,
    autoStartPoller: false,
  });
  t.after(() => app.close());
  const installId = generateUuidV4();
  const alertId = generateUuidV4();
  app.store.upsertInstallation({
    installId,
    secretDigest: '0'.repeat(64),
    platform: 'ios',
    token: 'c'.repeat(64),
    nowMs,
    maxInstallations: 10,
  });
  app.store.createAlertTransactional({
    installId,
    alertId,
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    requestedStopSequence: 4,
    stopSequence: 4,
    stopName: '尖沙咀碼頭',
    leadMinutes: 10,
    notifyFromMs: nowMs,
    nowMs,
    expiresAtMs: Date.parse('2026-12-09T07:30:00+08:00'),
    maxActivePerInstall: 5,
    maxGlobalActive: 10,
  });
  await app.poller.runTick();
  assert.equal(sends.length, 1);
  assert.equal(app.store.getAlert(installId, alertId).state, 'sent');
});

test('legacy database gains nullable notify_from without rewriting existing immediate alerts', async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'bus-alerts-notify-from-'));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));
  const dbPath = path.join(tmpDir, 'legacy.sqlite');
  const nowMs = Date.parse('2026-12-09T01:00:00.000Z');

  const legacyDb = new DatabaseSync(dbPath);
  legacyDb.exec(`
    CREATE TABLE installations (
      id TEXT PRIMARY KEY,
      secret_digest TEXT NOT NULL,
      platform TEXT NOT NULL CHECK(platform IN ('ios', 'android')),
      token TEXT NOT NULL,
      token_disabled INTEGER NOT NULL DEFAULT 0,
      token_disabled_reason TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE alerts (
      id TEXT NOT NULL,
      installation_id TEXT NOT NULL REFERENCES installations(id),
      stop_id TEXT NOT NULL,
      route TEXT NOT NULL,
      direction TEXT NOT NULL CHECK(direction IN ('O', 'I')),
      service_type INTEGER NOT NULL,
      requested_stop_sequence INTEGER,
      stop_sequence INTEGER NOT NULL,
      stop_name TEXT NOT NULL,
      lead_minutes INTEGER NOT NULL CHECK(lead_minutes IN (3, 5, 10)),
      state TEXT NOT NULL CHECK(state IN ('armed', 'sending', 'sent', 'cancelled', 'expired', 'failed')),
      created_at INTEGER NOT NULL,
      expires_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      last_polled_at INTEGER,
      next_retry_at INTEGER,
      attempts INTEGER NOT NULL DEFAULT 0,
      delivery_event_id TEXT,
      matched_eta_at TEXT,
      sent_at INTEGER,
      cancelled_at INTEGER,
      failure_reason TEXT,
      PRIMARY KEY (installation_id, id)
    );
  `);
  const installId = generateUuidV4();
  const alertId = generateUuidV4();
  legacyDb.prepare(`
    INSERT INTO installations (id, secret_digest, platform, token, token_disabled, created_at, updated_at)
    VALUES (?, ?, 'ios', ?, 0, ?, ?)
  `).run(installId, '0'.repeat(64), 'c'.repeat(64), nowMs, nowMs);
  legacyDb.prepare(`
    INSERT INTO alerts (
      id, installation_id, stop_id, route, direction, service_type,
      requested_stop_sequence, stop_sequence, stop_name, lead_minutes,
      state, created_at, expires_at, updated_at
    ) VALUES (?, ?, '0123456789ABCDEF', '1A', 'O', 1, 4, 4, '尖沙咀碼頭', 5, 'armed', ?, ?, ?)
  `).run(alertId, installId, nowMs, nowMs + 60 * 60 * 1000, nowMs);
  legacyDb.close();

  const first = new AlertStore(dbPath);
  const second = new AlertStore(dbPath);
  t.after(() => {
    first.close();
    second.close();
  });

  const cols = second.db.prepare('PRAGMA table_info(alerts)').all().map((col) => col.name);
  assert.ok(cols.includes('notify_from'));
  const row = second.getAlert(installId, alertId);
  assert.equal(row.notify_from, null);
  assert.equal(row.state, 'armed');
  const dto = formatAlertDto(row);
  assert.equal(dto.notifyFrom, undefined);
  assert.equal(dto.expiresAt, new Date(row.expires_at).toISOString());
});
