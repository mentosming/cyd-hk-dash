const STOP_ID_RE = /^[0-9A-Fa-f]{16}$/;
const ROUTE_RE = /^[0-9A-Za-z]{1,8}$/;
const POSITIVE_INT_STR_RE = /^[1-9][0-9]{0,9}$/;
const IOS_TOKEN_RE = /^[0-9a-fA-F]{32,256}$/;
const ANDROID_TOKEN_RE = /^[\x21-\x7E]{20,4096}$/;
const OFFSET_ISO_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/;

export const MAX_SERVICE_TYPE = 999;
export const MAX_STOP_SEQUENCE = 9999;
export const ALLOWED_LEAD_MINUTES = new Set([3, 5, 10]);

/**
 * Normalizes a positive integer from either a JS safe integer or a canonical decimal string.
 * Bounded to [1, maxVal] to guard against out-of-range API/upstream numerals.
 */
export function normalizePositiveInt(value, maxVal) {
  if (typeof value === 'number') {
    if (!Number.isSafeInteger(value) || value < 1 || value > maxVal) return null;
    return value;
  }
  if (typeof value === 'string') {
    const trimmed = value.trim();
    if (!POSITIVE_INT_STR_RE.test(trimmed)) return null;
    const parsed = Number(trimmed);
    if (!Number.isSafeInteger(parsed) || parsed < 1 || parsed > maxVal) return null;
    return parsed;
  }
  return null;
}

export function parseOffsetIsoTimestamp(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (!OFFSET_ISO_RE.test(trimmed)) return null;
  const ms = Date.parse(trimmed);
  if (!Number.isFinite(ms)) return null;
  return ms;
}

export function validateInstallationBody(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    return { ok: false, error: 'invalid_body', message: 'Request body must be a JSON object.' };
  }

  const { platform, token } = body;
  if (platform !== 'ios' && platform !== 'android') {
    return { ok: false, error: 'invalid_platform', message: 'platform must be "ios" or "android".' };
  }

  if (typeof token !== 'string' || token.length === 0) {
    return { ok: false, error: 'invalid_token', message: 'token must be a non-empty string.' };
  }

  if (platform === 'ios') {
    if (!IOS_TOKEN_RE.test(token)) {
      return { ok: false, error: 'invalid_token', message: 'iOS APNs device token must be 32-256 hex characters.' };
    }
    return { ok: true, value: { platform, token: token.toLowerCase() } };
  }

  if (!ANDROID_TOKEN_RE.test(token)) {
    return { ok: false, error: 'invalid_token', message: 'Android FCM registration token is invalid.' };
  }
  return { ok: true, value: { platform, token } };
}

export function validateAlertBody(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    return { ok: false, error: 'invalid_body', message: 'Request body must be a JSON object.' };
  }

  if (Object.hasOwn(body, 'notifyFrom') || Object.hasOwn(body, 'notifyUntil')) {
    return { ok: false, error: 'scheduled_fields_not_allowed', message: 'Use /scheduled-alerts for a notification window.' };
  }

  const { stopId, route, direction, serviceType, stopSequence, leadMinutes } = body;

  if (typeof stopId !== 'string' || !STOP_ID_RE.test(stopId)) {
    return { ok: false, error: 'invalid_stop_id', message: 'stopId must be a 16-character hexadecimal string.' };
  }

  if (typeof route !== 'string' || !ROUTE_RE.test(route.trim())) {
    return { ok: false, error: 'invalid_route', message: 'route must be a valid KMB route code.' };
  }

  if (direction !== 'O' && direction !== 'I') {
    return { ok: false, error: 'invalid_direction', message: 'direction must be "O" or "I".' };
  }

  if (typeof serviceType !== 'number' || !Number.isSafeInteger(serviceType) || serviceType < 1 || serviceType > MAX_SERVICE_TYPE) {
    return { ok: false, error: 'invalid_service_type', message: `serviceType must be an integer between 1 and ${MAX_SERVICE_TYPE}.` };
  }

  let normalizedStopSequence = null;
  if (stopSequence !== undefined && stopSequence !== null) {
    if (typeof stopSequence !== 'number' || !Number.isSafeInteger(stopSequence) || stopSequence < 1 || stopSequence > MAX_STOP_SEQUENCE) {
      return { ok: false, error: 'invalid_stop_sequence', message: `stopSequence must be an integer between 1 and ${MAX_STOP_SEQUENCE}.` };
    }
    normalizedStopSequence = stopSequence;
  }

  if (typeof leadMinutes !== 'number' || !ALLOWED_LEAD_MINUTES.has(leadMinutes)) {
    return { ok: false, error: 'invalid_lead_minutes', message: 'leadMinutes must be 3, 5, or 10.' };
  }

  return {
    ok: true,
    value: {
      stopId: stopId.toUpperCase(),
      route: route.trim().toUpperCase(),
      direction,
      serviceType,
      stopSequence: normalizedStopSequence,
      leadMinutes,
    },
  };
}

/**
 * Scheduled arm: same trip fields as an immediate alert, plus a notify window.
 * leadMinutes is optional and defaults to 5. notifyUntil is exclusive.
 * Whether the window end is still in the future is checked by the caller after
 * idempotent replay, so an expired exact window can still be replayed.
 */
export function validateScheduledAlertBody(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    return { ok: false, error: 'invalid_body', message: 'Request body must be a JSON object.' };
  }

  const { notifyFrom, notifyUntil, leadMinutes = 5, ...trip } = body;
  const base = validateAlertBody({ ...trip, leadMinutes });
  if (!base.ok) return base;

  const notifyFromMs = parseOffsetIsoTimestamp(notifyFrom);
  const notifyUntilMs = parseOffsetIsoTimestamp(notifyUntil);
  if (notifyFromMs === null || notifyUntilMs === null || notifyFromMs >= notifyUntilMs) {
    return {
      ok: false,
      error: 'invalid_notify_window',
      message: 'notifyFrom and notifyUntil must be offset-aware ISO-8601 timestamps with notifyFrom < notifyUntil.',
    };
  }

  return {
    ok: true,
    value: {
      ...base.value,
      notifyFromMs,
      notifyUntilMs,
    },
  };
}
