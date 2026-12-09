import fs from 'node:fs';
import path from 'node:path';
import { normalizeIp } from './ip.js';

export const MIN_LEAD_WINDOW_MS = 3 * 60 * 1000;
const DEFAULT_MAX_STOPS_PER_TICK = 50;
const DEFAULT_TERMINAL_ALERT_RETENTION_MS = 7 * 24 * 60 * 60 * 1000;
const DEFAULT_INACTIVE_INSTALLATION_RETENTION_MS = 90 * 24 * 60 * 60 * 1000;
const DEFAULT_RETENTION_PRUNE_BATCH_SIZE = 200;

function hasEnvValue(raw) {
  return raw !== undefined && raw !== null && raw !== '';
}

function parseBoundedInt(raw, fallback, min, max, name) {
  if (!hasEnvValue(raw)) return fallback;
  const n = Number(raw);
  if (!Number.isSafeInteger(n) || n < min || n > max) {
    throw new Error(`Invalid integer config ${name}: expected [${min}, ${max}]`);
  }
  return n;
}

function parseTrustedProxies(raw) {
  const set = new Set();
  if (!raw || typeof raw !== 'string') return set;
  for (const part of raw.split(',')) {
    const normalized = normalizeIp(part);
    if (normalized) set.add(normalized);
  }
  return set;
}

function readOptionalFile(filePath) {
  if (!filePath) return null;
  return fs.readFileSync(path.resolve(filePath), 'utf8');
}

function loadFcmCredentials(env) {
  let projectId = env.FCM_PROJECT_ID?.trim() || null;
  let clientEmail = env.FCM_CLIENT_EMAIL?.trim() || null;
  let privateKey = env.FCM_PRIVATE_KEY ? env.FCM_PRIVATE_KEY.replace(/\\n/g, '\n') : null;

  const saJsonRaw = env.FCM_SERVICE_ACCOUNT_JSON?.trim() || readOptionalFile(env.FCM_SERVICE_ACCOUNT_PATH?.trim());
  if (saJsonRaw) {
    const parsed = JSON.parse(saJsonRaw);
    projectId = projectId || parsed.project_id || null;
    clientEmail = clientEmail || parsed.client_email || null;
    privateKey = privateKey || parsed.private_key || null;
  }

  return { projectId, clientEmail, privateKey };
}

export function loadConfig(env = process.env) {
  const apnsEnv = (env.APNS_ENV || 'sandbox').trim().toLowerCase();
  if (apnsEnv !== 'sandbox' && apnsEnv !== 'production') {
    throw new Error(`Invalid APNS_ENV "${apnsEnv}": must be "sandbox" or "production"`);
  }

  const fcmEnv = (env.FCM_ENV || 'staging').trim().toLowerCase();
  if (fcmEnv !== 'staging' && fcmEnv !== 'production') {
    throw new Error(`Invalid FCM_ENV "${fcmEnv}": must be "staging" or "production"`);
  }

  const apnsPrivateKey = env.APNS_PRIVATE_KEY
    ? env.APNS_PRIVATE_KEY.replace(/\\n/g, '\n')
    : readOptionalFile(env.APNS_PRIVATE_KEY_PATH?.trim());

  const fcmCreds = loadFcmCredentials(env);

  const appUrlScheme = (env.APP_URL_SCHEME || 'hkcardash').trim().toLowerCase();
  if (!/^[a-z][a-z0-9+.-]{0,31}$/.test(appUrlScheme)) {
    throw new Error(`Invalid APP_URL_SCHEME "${appUrlScheme}"`);
  }

  const kmbTimeoutMs = parseBoundedInt(env.KMB_TIMEOUT_MS, 5000, 100, 30000, 'KMB_TIMEOUT_MS');
  const pollIntervalMs = parseBoundedInt(env.POLL_INTERVAL_MS, 15000, 50, 300000, 'POLL_INTERVAL_MS');
  const maxUpstreamConcurrency = parseBoundedInt(env.MAX_UPSTREAM_CONCURRENCY, 4, 1, 32, 'MAX_UPSTREAM_CONCURRENCY');

  const availableTickFetchBudgetMs = MIN_LEAD_WINDOW_MS - pollIntervalMs;
  if (availableTickFetchBudgetMs < kmbTimeoutMs) {
    throw new Error(
      `Invalid polling config: POLL_INTERVAL_MS (${pollIntervalMs}) + KMB_TIMEOUT_MS (${kmbTimeoutMs}) exceeds minimum lead window (${MIN_LEAD_WINDOW_MS}ms)`,
    );
  }

  const derivedMaxPollableStops = Math.floor(availableTickFetchBudgetMs / kmbTimeoutMs) * maxUpstreamConcurrency;
  const maxStopsPerTick = hasEnvValue(env.MAX_STOPS_PER_TICK)
    ? parseBoundedInt(env.MAX_STOPS_PER_TICK, DEFAULT_MAX_STOPS_PER_TICK, 1, 1000, 'MAX_STOPS_PER_TICK')
    : Math.min(DEFAULT_MAX_STOPS_PER_TICK, derivedMaxPollableStops);

  if (maxStopsPerTick > derivedMaxPollableStops) {
    throw new Error(
      `Invalid polling config: MAX_STOPS_PER_TICK (${maxStopsPerTick}) exceeds pollable capacity (${derivedMaxPollableStops}) for minimum lead window (${MIN_LEAD_WINDOW_MS}ms)`,
    );
  }

  const maxDistinctArmedStops = hasEnvValue(env.MAX_DISTINCT_ARMED_STOPS)
    ? parseBoundedInt(env.MAX_DISTINCT_ARMED_STOPS, maxStopsPerTick, 1, 1000, 'MAX_DISTINCT_ARMED_STOPS')
    : maxStopsPerTick;

  if (maxDistinctArmedStops > maxStopsPerTick) {
    throw new Error(
      `Invalid polling config: MAX_DISTINCT_ARMED_STOPS (${maxDistinctArmedStops}) cannot exceed MAX_STOPS_PER_TICK (${maxStopsPerTick})`,
    );
  }

  return Object.freeze({
    host: (env.HOST || '127.0.0.1').trim(),
    port: parseBoundedInt(env.PORT, 8787, 0, 65535, 'PORT'),
    dbPath: (env.DB_PATH || './data/bus-alerts.sqlite').trim(),
    trustedProxyIps: parseTrustedProxies(env.TRUSTED_PROXY_IPS),
    appUrlScheme,

    kmbBaseUrl: (env.KMB_BASE_URL || 'https://data.etabus.gov.hk').trim().replace(/\/+$/, ''),
    kmbTimeoutMs,
    kmbMaxResponseBytes: parseBoundedInt(env.KMB_MAX_RESPONSE_BYTES, 2 * 1024 * 1024, 1024, 16 * 1024 * 1024, 'KMB_MAX_RESPONSE_BYTES'),
    routeStopCacheTtlMs: parseBoundedInt(env.ROUTE_STOP_CACHE_TTL_MS, 6 * 60 * 60 * 1000, 1000, 7 * 24 * 60 * 60 * 1000, 'ROUTE_STOP_CACHE_TTL_MS'),
    stopCacheTtlMs: parseBoundedInt(env.STOP_CACHE_TTL_MS, 24 * 60 * 60 * 1000, 1000, 7 * 24 * 60 * 60 * 1000, 'STOP_CACHE_TTL_MS'),

    pollIntervalMs,
    alertTtlMs: parseBoundedInt(env.ALERT_TTL_MS, 60 * 60 * 1000, 60 * 1000, 2 * 60 * 60 * 1000, 'ALERT_TTL_MS'),
    maxActiveAlertsPerInstall: parseBoundedInt(env.MAX_ACTIVE_ALERTS_PER_INSTALL, 5, 1, 50, 'MAX_ACTIVE_ALERTS_PER_INSTALL'),
    maxGlobalActiveAlerts: parseBoundedInt(env.MAX_GLOBAL_ACTIVE_ALERTS, 10000, 1, 1_000_000, 'MAX_GLOBAL_ACTIVE_ALERTS'),
    maxInstallations: parseBoundedInt(env.MAX_INSTALLATIONS, 50000, 1, 5_000_000, 'MAX_INSTALLATIONS'),
    maxConcurrentRequests: parseBoundedInt(env.MAX_CONCURRENT_REQUESTS, 128, 1, 4096, 'MAX_CONCURRENT_REQUESTS'),
    maxBodyBytes: parseBoundedInt(env.MAX_BODY_BYTES, 16384, 256, 1024 * 1024, 'MAX_BODY_BYTES'),
    maxStopsPerTick,
    maxDistinctArmedStops,
    maxUpstreamConcurrency,
    terminalAlertRetentionMs: parseBoundedInt(
      env.TERMINAL_ALERT_RETENTION_MS,
      DEFAULT_TERMINAL_ALERT_RETENTION_MS,
      60 * 1000,
      365 * 24 * 60 * 60 * 1000,
      'TERMINAL_ALERT_RETENTION_MS',
    ),
    inactiveInstallationRetentionMs: parseBoundedInt(
      env.INACTIVE_INSTALLATION_RETENTION_MS,
      DEFAULT_INACTIVE_INSTALLATION_RETENTION_MS,
      60 * 1000,
      3650 * 24 * 60 * 60 * 1000,
      'INACTIVE_INSTALLATION_RETENTION_MS',
    ),
    retentionPruneBatchSize: parseBoundedInt(
      env.RETENTION_PRUNE_BATCH_SIZE,
      DEFAULT_RETENTION_PRUNE_BATCH_SIZE,
      1,
      5000,
      'RETENTION_PRUNE_BATCH_SIZE',
    ),

    regIpRateLimitMax: parseBoundedInt(env.REG_IP_RATE_LIMIT_MAX, 20, 1, 10000, 'REG_IP_RATE_LIMIT_MAX'),
    regIpRateLimitWindowMs: parseBoundedInt(env.REG_IP_RATE_LIMIT_WINDOW_MS, 10 * 60 * 1000, 1000, 24 * 60 * 60 * 1000, 'REG_IP_RATE_LIMIT_WINDOW_MS'),
    installRateLimitMax: parseBoundedInt(env.INSTALL_RATE_LIMIT_MAX, 30, 1, 10000, 'INSTALL_RATE_LIMIT_MAX'),
    installRateLimitWindowMs: parseBoundedInt(env.INSTALL_RATE_LIMIT_WINDOW_MS, 60 * 1000, 1000, 24 * 60 * 60 * 1000, 'INSTALL_RATE_LIMIT_WINDOW_MS'),

    retryBaseDelayMs: parseBoundedInt(env.RETRY_BASE_DELAY_MS, 5000, 50, 60000, 'RETRY_BASE_DELAY_MS'),
    retryMaxDelayMs: parseBoundedInt(env.RETRY_MAX_DELAY_MS, 30000, 100, 120000, 'RETRY_MAX_DELAY_MS'),
    maxDeliveryAttempts: parseBoundedInt(env.MAX_DELIVERY_ATTEMPTS, 3, 1, 10, 'MAX_DELIVERY_ATTEMPTS'),

    apns: Object.freeze({
      env: apnsEnv,
      endpoint: env.APNS_ENDPOINT_OVERRIDE?.trim()
        || (apnsEnv === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com'),
      bundleId: (env.APNS_BUNDLE_ID || 'com.kmai.hkcardash').trim(),
      teamId: env.APNS_TEAM_ID?.trim() || null,
      keyId: env.APNS_KEY_ID?.trim() || null,
      privateKey: apnsPrivateKey,
      timeoutMs: parseBoundedInt(env.APNS_TIMEOUT_MS, 5000, 100, 30000, 'APNS_TIMEOUT_MS'),
    }),

    fcm: Object.freeze({
      env: fcmEnv,
      projectId: fcmCreds.projectId,
      clientEmail: fcmCreds.clientEmail,
      privateKey: fcmCreds.privateKey,
      oauthTokenUrl: (env.FCM_OAUTH_TOKEN_URL || 'https://oauth2.googleapis.com/token').trim(),
      endpointBase: (env.FCM_ENDPOINT_BASE || 'https://fcm.googleapis.com').trim().replace(/\/+$/, ''),
      timeoutMs: parseBoundedInt(env.FCM_TIMEOUT_MS, 5000, 100, 30000, 'FCM_TIMEOUT_MS'),
    }),
  });
}
