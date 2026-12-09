import http from 'node:http';
import { normalizeUuid, normalizeUuidV4, parseBearerSecret, timingSafeEqualHex } from './crypto.js';
import { AlertStore, formatAlertDto } from './db.js';
import { extractClientIp } from './ip.js';
import { KmbUpstreamError } from './kmb.js';
import { FixedWindowRateLimiter } from './rate-limit.js';
import { validateAlertBody, validateInstallationBody, validateScheduledAlertBody } from './validation.js';

const INSTALL_PATH_RE = /^\/v1\/installations\/([^/]+)$/;
const ALERT_PATH_RE = /^\/v1\/installations\/([^/]+)\/alerts\/([^/]+)$/;
const SCHEDULED_ALERT_PATH_RE = /^\/v1\/installations\/([^/]+)\/scheduled-alerts\/([^/]+)$/;
const DAY_MS = 24 * 60 * 60 * 1000;

function sendJson(res, statusCode, payload, extraHeaders = {}) {
  const body = Buffer.from(JSON.stringify(payload), 'utf8');
  res.writeHead(statusCode, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    'content-length': String(body.length),
    ...extraHeaders,
  });
  res.end(body);
}

function isJsonContentType(req) {
  const ct = req.headers['content-type'];
  if (typeof ct !== 'string') return false;
  const mediaType = ct.split(';', 1)[0].trim().toLowerCase();
  return mediaType === 'application/json';
}

function readJsonBody(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let totalBytes = 0;
    let settled = false;

    const fail = (statusCode, error, message) => {
      if (settled) return;
      settled = true;
      const err = new Error(message);
      err.statusCode = statusCode;
      err.code = error;
      reject(err);
    };

    req.on('data', (chunk) => {
      if (settled) return;
      totalBytes += chunk.length;
      if (totalBytes > maxBytes) {
        fail(413, 'payload_too_large', `Request body exceeds ${maxBytes} bytes.`);
        return;
      }
      chunks.push(chunk);
    });

    req.on('end', () => {
      if (settled) return;
      settled = true;
      if (totalBytes === 0) {
        const err = new Error('Request body is required.');
        err.statusCode = 400;
        err.code = 'invalid_json';
        reject(err);
        return;
      }
      try {
        const parsed = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        resolve(parsed);
      } catch {
        const err = new Error('Request body must be valid JSON.');
        err.statusCode = 400;
        err.code = 'invalid_json';
        reject(err);
      }
    });

    req.on('error', () => {
      fail(400, 'request_aborted', 'Request stream failed.');
    });
  });
}

export function createHttpServer({
  config,
  store,
  kmbClient,
  providers = null,
  poller = null,
  now = () => Date.now(),
  logger = console,
}) {
  const regIpLimiter = new FixedWindowRateLimiter({
    maxRequests: config.regIpRateLimitMax,
    windowMs: config.regIpRateLimitWindowMs,
  });
  const installLimiter = new FixedWindowRateLimiter({
    maxRequests: config.installRateLimitMax,
    windowMs: config.installRateLimitWindowMs,
  });

  let inFlightRequests = 0;

  function isPlatformPushAvailable(platform) {
    if (!providers) return true;
    const provider = providers[platform];
    if (!provider || typeof provider.send !== 'function') {
      return false;
    }
    if (typeof provider.isConfigured === 'function') {
      return Boolean(provider.isConfigured());
    }
    return true;
  }

  async function handleRequest(req, res) {
    const pathname = new URL(req.url || '/', 'http://localhost').pathname;
    const method = (req.method || 'GET').toUpperCase();

    if (pathname === '/healthz') {
      if (method !== 'GET') {
        sendJson(res, 405, { error: 'method_not_allowed' }, { allow: 'GET' });
        return;
      }
      sendJson(res, 200, {
        ok: true,
        service: 'bus-alerts',
        version: '1',
        time: new Date(now()).toISOString(),
      });
      return;
    }

    const installMatch = INSTALL_PATH_RE.exec(pathname);
    if (installMatch) {
      if (method !== 'PUT') {
        sendJson(res, 405, { error: 'method_not_allowed' }, { allow: 'PUT' });
        return;
      }
      await handlePutInstallation(req, res, installMatch[1]);
      return;
    }

    const scheduledMatch = SCHEDULED_ALERT_PATH_RE.exec(pathname);
    if (scheduledMatch) {
      if (method !== 'PUT') {
        sendJson(res, 405, { error: 'method_not_allowed' }, { allow: 'PUT' });
        return;
      }
      await handlePutAlert(req, res, scheduledMatch[1], scheduledMatch[2], { scheduled: true });
      return;
    }

    const alertMatch = ALERT_PATH_RE.exec(pathname);
    if (alertMatch) {
      if (method === 'PUT') {
        await handlePutAlert(req, res, alertMatch[1], alertMatch[2]);
        return;
      }
      if (method === 'GET') {
        handleGetAlert(req, res, alertMatch[1], alertMatch[2]);
        return;
      }
      if (method === 'DELETE') {
        handleDeleteAlert(req, res, alertMatch[1], alertMatch[2]);
        return;
      }
      sendJson(res, 405, { error: 'method_not_allowed' }, { allow: 'GET, PUT, DELETE' });
      return;
    }

    sendJson(res, 404, { error: 'not_found' });
  }

  function authenticateInstallation(req, rawInstallId) {
    const installId = normalizeUuid(rawInstallId);
    if (!installId) {
      return { ok: false, statusCode: 400, error: 'invalid_installation_id' };
    }
    const bearer = parseBearerSecret(req.headers.authorization);
    if (!bearer) {
      return { ok: false, statusCode: 401, error: 'unauthorized' };
    }
    const installation = store.getInstallation(installId);
    if (!installation || !timingSafeEqualHex(installation.secret_digest, bearer.digestHex)) {
      return { ok: false, statusCode: 401, error: 'unauthorized' };
    }
    return { ok: true, installId, installation };
  }

  async function handlePutInstallation(req, res, rawInstallId) {
    const installId = normalizeUuid(rawInstallId);
    if (!installId) {
      sendJson(res, 400, { error: 'invalid_installation_id' });
      return;
    }

    const bearer = parseBearerSecret(req.headers.authorization);
    if (!bearer) {
      sendJson(res, 401, { error: 'unauthorized' });
      return;
    }

    if (!isJsonContentType(req)) {
      sendJson(res, 415, { error: 'unsupported_media_type' });
      return;
    }

    let body;
    try {
      body = await readJsonBody(req, config.maxBodyBytes);
    } catch (err) {
      const status = err.statusCode || 400;
      sendJson(res, status, { error: err.code || 'invalid_json' }, status === 413 ? { connection: 'close' } : {});
      return;
    }

    const validated = validateInstallationBody(body);
    if (!validated.ok) {
      sendJson(res, 400, { error: validated.error, message: validated.message });
      return;
    }

    const nowMs = now();
    const existing = store.getInstallation(installId);
    if (!existing) {
      const clientIp = extractClientIp(req, config.trustedProxyIps);
      const ipRate = regIpLimiter.consume(clientIp, nowMs);
      if (!ipRate.allowed) {
        sendJson(
          res,
          429,
          { error: 'rate_limited', retryAfterSeconds: ipRate.retryAfterSeconds },
          { 'retry-after': String(ipRate.retryAfterSeconds) },
        );
        return;
      }
    } else {
      if (!timingSafeEqualHex(existing.secret_digest, bearer.digestHex)) {
        sendJson(res, 401, { error: 'unauthorized' });
        return;
      }
      const instRate = installLimiter.consume(installId, nowMs);
      if (!instRate.allowed) {
        sendJson(
          res,
          429,
          { error: 'rate_limited', retryAfterSeconds: instRate.retryAfterSeconds },
          { 'retry-after': String(instRate.retryAfterSeconds) },
        );
        return;
      }
    }

    const result = store.upsertInstallation({
      installId,
      secretDigest: bearer.digestHex,
      platform: validated.value.platform,
      token: validated.value.token,
      nowMs,
      maxInstallations: config.maxInstallations,
    });

    if (result.status === 'unauthorized') {
      sendJson(res, 401, { error: 'unauthorized' });
      return;
    }
    if (result.status === 'platform_mismatch') {
      sendJson(res, 409, { error: 'platform_mismatch' });
      return;
    }
    if (result.status === 'capacity_exceeded') {
      sendJson(res, 503, { error: 'capacity_exceeded' });
      return;
    }

    const statusCode = result.status === 'created' ? 201 : 200;
    sendJson(res, statusCode, {
      id: result.installation.id,
      platform: result.installation.platform,
      tokenStatus: result.installation.token_disabled ? 'disabled' : 'active',
      updatedAt: new Date(result.installation.updated_at).toISOString(),
    });
  }

  async function handlePutAlert(req, res, rawInstallId, rawAlertId, { scheduled = false } = {}) {
    const auth = authenticateInstallation(req, rawInstallId);
    if (!auth.ok) {
      sendJson(res, auth.statusCode, { error: auth.error });
      return;
    }

    const alertId = normalizeUuidV4(rawAlertId);
    if (!alertId) {
      sendJson(res, 400, { error: 'invalid_alert_id' });
      return;
    }

    if (!isJsonContentType(req)) {
      sendJson(res, 415, { error: 'unsupported_media_type' });
      return;
    }

    let body;
    try {
      body = await readJsonBody(req, config.maxBodyBytes);
    } catch (err) {
      const status = err.statusCode || 400;
      sendJson(res, status, { error: err.code || 'invalid_json' }, status === 413 ? { connection: 'close' } : {});
      return;
    }

    const validated = scheduled ? validateScheduledAlertBody(body) : validateAlertBody(body);
    if (!validated.ok) {
      sendJson(res, 400, { error: validated.error, message: validated.message });
      return;
    }

    const nowMs = now();
    const rate = installLimiter.consume(auth.installId, nowMs);
    if (!rate.allowed) {
      sendJson(
        res,
        429,
        { error: 'rate_limited', retryAfterSeconds: rate.retryAfterSeconds },
        { 'retry-after': String(rate.retryAfterSeconds) },
      );
      return;
    }

    const reqTuple = {
      stopId: validated.value.stopId,
      route: validated.value.route,
      direction: validated.value.direction,
      serviceType: validated.value.serviceType,
      requestedStopSequence: validated.value.stopSequence,
      leadMinutes: validated.value.leadMinutes,
      notifyFromMs: scheduled ? validated.value.notifyFromMs : null,
      notifyUntilMs: scheduled ? validated.value.notifyUntilMs : null,
    };

    // Fast path for idempotent replay or conflict before calling KMB upstream.
    // Window-end freshness is checked only after this replay so an expired
    // exact window still returns the stored status.
    const existing = store.getAlert(auth.installId, alertId);
    if (existing) {
      if (AlertStore.matchesRequestTuple(existing, reqTuple)) {
        sendJson(res, 200, formatAlertDto(existing));
      } else {
        sendJson(res, 409, { error: 'alert_id_conflict', state: existing.state });
      }
      return;
    }

    if (scheduled && reqTuple.notifyUntilMs <= nowMs) {
      sendJson(res, 422, {
        error: 'notify_window_closed',
        message: 'notifyUntil must be in the future. The window end is exclusive.',
      });
      return;
    }

    if (scheduled && (reqTuple.notifyUntilMs - reqTuple.notifyFromMs > DAY_MS
      || reqTuple.notifyUntilMs - nowMs > 7 * DAY_MS)) {
      sendJson(res, 422, {
        error: 'notify_window_too_far',
        message: '提醒時段最多 24 小時，結束時間須在未來 7 日內。',
      });
      return;
    }

    if (!isPlatformPushAvailable(auth.installation.platform)) {
      sendJson(res, 503, { error: 'push_unavailable' });
      return;
    }

    if (auth.installation.token_disabled === 1) {
      sendJson(res, 409, { error: 'token_disabled' });
      return;
    }

    store.expireArmedAlerts(nowMs);
    if (store.countActiveAlertsForInstallation(auth.installId) >= config.maxActiveAlertsPerInstall) {
      sendJson(res, 429, { error: 'max_active_alerts' });
      return;
    }
    if (
      typeof config.maxDistinctArmedStops === 'number'
      && !store.hasActiveAlertForStop(reqTuple.stopId)
      && store.countDistinctActiveStops() >= config.maxDistinctArmedStops
    ) {
      sendJson(res, 503, { error: 'capacity_exceeded' });
      return;
    }

    let kmbResult;
    try {
      kmbResult = await kmbClient.validateAndResolveStop({
        route: reqTuple.route,
        direction: reqTuple.direction,
        serviceType: reqTuple.serviceType,
        stopId: reqTuple.stopId,
        stopSequence: reqTuple.requestedStopSequence,
        nowMs,
      });
    } catch (err) {
      if (err instanceof KmbUpstreamError) {
        sendJson(res, 503, { error: 'upstream_unavailable' });
        return;
      }
      throw err;
    }

    if (!kmbResult.ok) {
      sendJson(res, kmbResult.statusCode, {
        error: kmbResult.error,
        message: kmbResult.message,
        ...(kmbResult.candidateSequences ? { candidateSequences: kmbResult.candidateSequences } : {}),
      });
      return;
    }

    const createNowMs = now();
    if (scheduled && reqTuple.notifyUntilMs <= createNowMs) {
      sendJson(res, 422, {
        error: 'notify_window_closed',
        message: 'notifyUntil must be in the future. The window end is exclusive.',
      });
      return;
    }

    const created = store.createAlertTransactional({
      installId: auth.installId,
      alertId,
      stopId: reqTuple.stopId,
      route: reqTuple.route,
      direction: reqTuple.direction,
      serviceType: reqTuple.serviceType,
      requestedStopSequence: reqTuple.requestedStopSequence,
      stopSequence: kmbResult.stopSequence,
      stopName: kmbResult.stopName,
      leadMinutes: reqTuple.leadMinutes,
      notifyFromMs: reqTuple.notifyFromMs,
      nowMs: createNowMs,
      expiresAtMs: scheduled ? reqTuple.notifyUntilMs : createNowMs + config.alertTtlMs,
      maxActivePerInstall: config.maxActiveAlertsPerInstall,
      maxGlobalActive: config.maxGlobalActiveAlerts,
      maxDistinctArmedStops: config.maxDistinctArmedStops,
    });

    if (created.status === 'created') {
      sendJson(res, 201, formatAlertDto(created.alert));
      return;
    }
    if (created.status === 'replay') {
      sendJson(res, 200, formatAlertDto(created.alert));
      return;
    }
    if (created.status === 'conflict') {
      sendJson(res, 409, { error: 'alert_id_conflict', state: created.alert.state });
      return;
    }
    if (created.status === 'max_active_alerts') {
      sendJson(res, 429, { error: 'max_active_alerts' });
      return;
    }
    if (created.status === 'window_closed') {
      sendJson(res, 422, {
        error: 'notify_window_closed',
        message: 'notifyUntil must be in the future. The window end is exclusive.',
      });
      return;
    }
    sendJson(res, 503, { error: 'capacity_exceeded' });
  }

  function handleGetAlert(req, res, rawInstallId, rawAlertId) {
    const auth = authenticateInstallation(req, rawInstallId);
    if (!auth.ok) {
      sendJson(res, auth.statusCode, { error: auth.error });
      return;
    }
    const alertId = normalizeUuidV4(rawAlertId);
    if (!alertId) {
      sendJson(res, 400, { error: 'invalid_alert_id' });
      return;
    }
    const alert = store.getAlert(auth.installId, alertId);
    if (!alert) {
      sendJson(res, 404, { error: 'alert_not_found' });
      return;
    }
    sendJson(res, 200, formatAlertDto(alert));
  }

  function handleDeleteAlert(req, res, rawInstallId, rawAlertId) {
    const auth = authenticateInstallation(req, rawInstallId);
    if (!auth.ok) {
      sendJson(res, auth.statusCode, { error: auth.error });
      return;
    }
    const alertId = normalizeUuidV4(rawAlertId);
    if (!alertId) {
      sendJson(res, 400, { error: 'invalid_alert_id' });
      return;
    }
    const result = store.cancelAlert(auth.installId, alertId, now());
    if (result.status === 'not_found') {
      sendJson(res, 404, { error: 'alert_not_found' });
      return;
    }
    if (result.status === 'cancelled' || result.status === 'already_cancelled') {
      sendJson(res, 200, formatAlertDto(result.alert));
      return;
    }
    if (result.status === 'in_flight') {
      sendJson(res, 409, {
        error: 'alert_in_flight',
        state: result.alert.state,
        alert: formatAlertDto(result.alert),
      });
      return;
    }
    sendJson(res, 409, {
      error: 'alert_terminal',
      state: result.alert.state,
      alert: formatAlertDto(result.alert),
    });
  }

  const server = http.createServer((req, res) => {
    if (inFlightRequests >= config.maxConcurrentRequests) {
      sendJson(res, 503, { error: 'server_busy' });
      return;
    }
    inFlightRequests += 1;
    let released = false;
    const release = () => {
      if (released) return;
      released = true;
      inFlightRequests -= 1;
    };
    res.on('finish', release);
    res.on('close', release);

    handleRequest(req, res).catch((err) => {
      logger.error?.(`[http] unhandled error: ${err?.message || 'internal_error'}`);
      if (!res.headersSent) {
        sendJson(res, 500, { error: 'internal_error' });
      } else if (!res.writableEnded) {
        res.end();
      }
    });
  });

  server.headersTimeout = 10_000;
  server.requestTimeout = 15_000;
  server.keepAliveTimeout = 5_000;

  return server;
}
