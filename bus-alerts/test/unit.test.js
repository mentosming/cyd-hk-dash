import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import test from 'node:test';
import { generateInstallationSecret, parseBearerSecret } from '../src/crypto.js';
import { formatHongKongHHmm, selectMatchingEta } from '../src/eta.js';
import { extractClientIp } from '../src/ip.js';
import { buildApnsPayload, buildFcmMessage, computeApnsExpirationEpochSeconds } from '../src/payload.js';
import { APNS_TOKEN_CACHE_TTL_MS, ApnsProvider } from '../src/providers/apns.js';
import { MAX_SERVICE_TYPE, MAX_STOP_SEQUENCE, normalizePositiveInt, validateAlertBody, validateScheduledAlertBody } from '../src/validation.js';

test('scheduled notify window accepts lead default and does not clip ETA to the arrival clock', () => {
  const omittedLead = validateScheduledAlertBody({
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    notifyFrom: '2026-12-09T07:00:00+08:00',
    notifyUntil: '2026-12-09T07:30:00+08:00',
  });
  assert.equal(omittedLead.ok, true);
  assert.equal(omittedLead.value.leadMinutes, 5);
  assert.equal(omittedLead.value.notifyUntilMs - omittedLead.value.notifyFromMs, 30 * 60_000);

  const exactEnd = validateScheduledAlertBody({
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    leadMinutes: 10,
    notifyFrom: '2026-12-09T07:00:00+08:00',
    notifyUntil: '2026-12-09T07:00:00+08:00',
  });
  assert.equal(exactEnd.ok, false);
  assert.equal(exactEnd.error, 'invalid_notify_window');

  const nowMs = Date.parse('2026-12-09T07:25:00+08:00');
  const etaMs = Date.parse('2026-12-09T07:35:00+08:00');
  const match = selectMatchingEta({
    alert: { route: '1A', direction: 'O', service_type: 1, stop_sequence: 4, lead_minutes: 10 },
    nowMs,
    responseBody: {
      data_timestamp: new Date(nowMs - 5000).toISOString(),
      data: [{
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta: '2026-12-09T07:35:00+08:00',
        rmk_en: '',
        rmk_tc: '',
        rmk_sc: '',
      }],
    },
  });
  assert.equal(match.etaMs, etaMs);

  const apnsExp = computeApnsExpirationEpochSeconds({
    etaMs,
    expiresAtMs: Date.parse('2026-12-09T07:30:00+08:00'),
    nowMs,
  });
  assert.equal(apnsExp, Math.floor(Date.parse('2026-12-09T07:30:00+08:00') / 1000));
});

test('parseBearerSecret enforces strict canonical 43-char base64url for 32 bytes', () => {
  const validSecret = generateInstallationSecret();
  assert.equal(validSecret.length, 43);

  const parsed = parseBearerSecret(`Bearer ${validSecret}`);
  assert.ok(parsed);
  assert.equal(parsed.bytes.length, 32);
  assert.equal(parsed.digestHex.length, 64);

  // Non-canonical trailing bits: flip last char to an alias that decodes to the same 32 bytes
  // 32 bytes = 256 bits; 43 base64url chars = 258 bits -> bottom 2 bits must be 00.
  const allZeros = Buffer.alloc(32, 0).toString('base64url'); // 43 'A's
  assert.ok(parseBearerSecret(`Bearer ${allZeros}`));
  const nonCanonical = `${allZeros.slice(0, 42)}B`; // 'B' has bottom bits 01 -> decodes to same 32 zero bytes
  assert.equal(Buffer.from(nonCanonical, 'base64url').length, 32);
  assert.equal(parseBearerSecret(`Bearer ${nonCanonical}`), null);

  // Reject wrong length, padding, wrong scheme, missing header
  assert.equal(parseBearerSecret(`Bearer ${validSecret}=`), null);
  assert.equal(parseBearerSecret(`Bearer ${validSecret.slice(0, 42)}`), null);
  assert.equal(parseBearerSecret(`Basic ${validSecret}`), null);
  assert.equal(parseBearerSecret(undefined), null);
});

test('extractClientIp ignores forwarded headers unless peer is a configured trusted proxy', () => {
  const makeReq = (remoteAddress, xff) => ({
    socket: { remoteAddress },
    headers: xff ? { 'x-forwarded-for': xff } : {},
  });

  // No trusted proxies configured -> ignore X-Forwarded-For
  assert.equal(
    extractClientIp(makeReq('::ffff:127.0.0.1', '203.0.113.9'), new Set()),
    '127.0.0.1',
  );

  // Untrusted peer -> ignore X-Forwarded-For
  const trusted = new Set(['10.0.0.1', '10.0.0.2']);
  assert.equal(
    extractClientIp(makeReq('198.51.100.5', '203.0.113.9'), trusted),
    '198.51.100.5',
  );

  // Trusted peer -> pick rightmost untrusted hop (resistant to spoofed leftmost header)
  assert.equal(
    extractClientIp(makeReq('::ffff:10.0.0.1', '1.2.3.4, 203.0.113.42, 10.0.0.2'), trusted),
    '203.0.113.42',
  );

  // Malformed hop in XFF -> fall back safely to peer IP
  assert.equal(
    extractClientIp(makeReq('10.0.0.1', '203.0.113.42, not-an-ip'), trusted),
    '10.0.0.1',
  );
});

test('bounded numeral guards reject out-of-range API and KMB numerals', () => {
  assert.equal(normalizePositiveInt(1, MAX_SERVICE_TYPE), 1);
  assert.equal(normalizePositiveInt('12', MAX_STOP_SEQUENCE), 12);
  assert.equal(normalizePositiveInt(0, MAX_SERVICE_TYPE), null);
  assert.equal(normalizePositiveInt(-1, MAX_SERVICE_TYPE), null);
  assert.equal(normalizePositiveInt(MAX_SERVICE_TYPE + 1, MAX_SERVICE_TYPE), null);
  assert.equal(normalizePositiveInt(MAX_STOP_SEQUENCE + 1, MAX_STOP_SEQUENCE), null);
  assert.equal(normalizePositiveInt(1.5, MAX_SERVICE_TYPE), null);
  assert.equal(normalizePositiveInt('01', MAX_SERVICE_TYPE), null);
  assert.equal(normalizePositiveInt('99999999999999999999', MAX_STOP_SEQUENCE), null);

  const badSvc = validateAlertBody({
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: MAX_SERVICE_TYPE + 1,
    leadMinutes: 5,
  });
  assert.equal(badSvc.ok, false);
  assert.equal(badSvc.error, 'invalid_service_type');

  const badSeq = validateAlertBody({
    stopId: '0123456789ABCDEF',
    route: '1A',
    direction: 'O',
    serviceType: 1,
    stopSequence: MAX_STOP_SEQUENCE + 1,
    leadMinutes: 5,
  });
  assert.equal(badSeq.ok, false);
  assert.equal(badSeq.error, 'invalid_stop_sequence');
});

test('selectMatchingEta rejects stale, future, null, naive, scheduled+nonnull, and mismatched ETAs', () => {
  const nowMs = Date.parse('2026-12-09T01:00:00.000Z'); // 09:00 HKT
  const alert = {
    route: '1A',
    direction: 'O',
    service_type: 1,
    stop_sequence: 4,
    lead_minutes: 5,
  };

  // Known real-world KMB /stop-eta payload shape with mixed items
  const responseBody = {
    type: 'StopETA',
    version: '1.0',
    generated_timestamp: '2026-12-09T09:00:00+08:00',
    data: [
      // Stale data_timestamp (> 120s old)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:02:00+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:57:59+08:00',
      },
      // Future data_timestamp (> 30s ahead)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:02:00+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T09:00:31+08:00',
      },
      // Scheduled bus WITH non-null valid ETA timestamp (English)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:01:30+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: 'Scheduled Bus',
        data_timestamp: '2026-12-09T08:59:50+08:00',
      },
      // Scheduled bus WITH non-null valid ETA timestamp (Traditional Chinese)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:01:45+08:00',
        rmk_tc: '原定班次',
        rmk_sc: '原定班次',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:50+08:00',
      },
      // Null ETA
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: null,
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:50+08:00',
      },
      // Naive (no offset) ETA
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:02:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:50+08:00',
      },
      // Mismatched seq
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 5,
        eta_seq: 1,
        eta: '2026-12-09T09:01:00+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:50+08:00',
      },
      // Past/now ETA (eta == now, excluded by strict (now, now + lead])
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:00:00+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:50+08:00',
      },
      // Valid later ETA (09:05:00+08:00, exact boundary)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: '1',
        seq: '4',
        eta_seq: 2,
        eta: '2026-12-09T09:05:00+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:55+08:00',
      },
      // Valid earliest ETA (09:03:00+08:00)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 1,
        eta: '2026-12-09T09:03:00+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:55+08:00',
      },
      // Beyond lead window (09:05:01+08:00)
      {
        co: 'KMB',
        route: '1A',
        dir: 'O',
        service_type: 1,
        seq: 4,
        eta_seq: 3,
        eta: '2026-12-09T09:05:01+08:00',
        rmk_tc: '',
        rmk_sc: '',
        rmk_en: '',
        data_timestamp: '2026-12-09T08:59:55+08:00',
      },
    ],
  };

  const match = selectMatchingEta({ alert, responseBody, nowMs });
  assert.ok(match);
  assert.equal(match.etaIso, '2026-12-09T01:03:00.000Z');
  assert.equal(formatHongKongHHmm(match.etaMs), '09:03');
});

test('ApnsProvider signs raw ES256 JWT, caches for 45m, and ignores env outside server config', () => {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const provider = new ApnsProvider({
    env: 'sandbox',
    endpoint: 'https://api.sandbox.push.apple.com',
    bundleId: 'com.kmai.hkcardash',
    teamId: 'TEAM123456',
    keyId: 'KEY1234567',
    privateKey: privateKey.export({ type: 'pkcs8', format: 'pem' }),
    timeoutMs: 5000,
  });

  const t0 = 1_700_000_000_000;
  const jwt1 = provider.getAuthJwt(t0);
  const jwt2 = provider.getAuthJwt(t0 + APNS_TOKEN_CACHE_TTL_MS - 1000);
  assert.equal(jwt1, jwt2, 'JWT must be cached for 45 minutes');

  // Verify raw 64-byte IEEE-P1363 ES256 signature
  const [hB64, cB64, sB64] = jwt1.split('.');
  const sigBuf = Buffer.from(sB64, 'base64url');
  assert.equal(sigBuf.length, 64, 'ES256 JWS signature must be raw 64-byte IEEE-P1363');
  const verified = crypto.verify(
    'sha256',
    Buffer.from(`${hB64}.${cB64}`, 'utf8'),
    { key: publicKey, dsaEncoding: 'ieee-p1363' },
    sigBuf,
  );
  assert.equal(verified, true);

  const header = JSON.parse(Buffer.from(hB64, 'base64url').toString('utf8'));
  const claims = JSON.parse(Buffer.from(cB64, 'base64url').toString('utf8'));
  assert.deepEqual(header, { alg: 'ES256', kid: 'KEY1234567' });
  assert.equal(claims.iss, 'TEAM123456');

  // After 45 minutes, a fresh JWT is minted
  const jwt3 = provider.getAuthJwt(t0 + APNS_TOKEN_CACHE_TTL_MS + 1000);
  assert.notEqual(jwt3, jwt1);
});

test('notification payloads include Traditional Chinese name_tc, Asia/Hong_Kong HH:mm, exact deep link, and all-string FCM data', () => {
  const etaMs = Date.parse('2026-12-09T01:15:00.000Z'); // 09:15 HKT
  const nowMs = Date.parse('2026-12-09T01:11:00.000Z');
  const alert = {
    id: '11111111-1111-4111-8111-111111111111',
    delivery_event_id: '22222222-2222-4222-8222-222222222222',
    route: '1A',
    stop_id: '0123456789ABCDEF',
    direction: 'O',
    service_type: 1,
    stop_sequence: 4,
    stop_name: '尖沙咀碼頭',
    expires_at: Date.parse('2026-12-09T02:00:00.000Z'),
  };

  const apns = buildApnsPayload({ alert, etaMs, appUrlScheme: 'hkcardash' });
  assert.equal(apns.aps.alert.body, '1A 預計 09:15 到達 尖沙咀碼頭');
  assert.equal(apns.stopName, '尖沙咀碼頭');
  assert.equal(apns.etaAt, '2026-12-09T01:15:00.000Z');
  assert.equal(apns.expiresAt, '2026-12-09T02:00:00.000Z');
  assert.equal(
    apns.deepLink,
    'hkcardash://bus/stop?stopId=0123456789ABCDEF&route=1A&direction=O&serviceType=1&stopSequence=4&alertId=11111111-1111-4111-8111-111111111111',
  );

  const fcm = buildFcmMessage({
    alert,
    token: 'fake_fcm_token_value_1234567890',
    etaMs,
    nowMs,
    appUrlScheme: 'hkcardash',
  });
  assert.equal(fcm.message.notification, undefined, 'FCM v1 must be data-only');
  assert.equal(fcm.message.android.priority, 'HIGH');
  assert.match(fcm.message.android.ttl, /^\d+s$/);
  for (const [k, v] of Object.entries(fcm.message.data)) {
    assert.equal(typeof v, 'string', `FCM data.${k} must be a scalar string`);
  }
  assert.equal(fcm.message.data.stopName, '尖沙咀碼頭');
  assert.equal(fcm.message.data.body, '1A 預計 09:15 到達 尖沙咀碼頭');
  assert.equal(fcm.message.data.deepLink, apns.deepLink);
});
