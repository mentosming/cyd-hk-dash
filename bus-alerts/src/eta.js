import { MAX_SERVICE_TYPE, MAX_STOP_SEQUENCE, normalizePositiveInt } from './validation.js';

const OFFSET_ISO_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/;
const SCHEDULED_EN_RE = /\bscheduled(\s+bus)?\b/i;
const SCHEDULED_ZH_RE = /(?:原定班次|預定班次|预定班次)/;

export const DATA_TIMESTAMP_MAX_PAST_MS = 120_000;
export const DATA_TIMESTAMP_MAX_FUTURE_MS = 30_000;

const HK_TIME_FORMATTER = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Asia/Hong_Kong',
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
});

export function parseOffsetIsoTimestamp(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (!OFFSET_ISO_RE.test(trimmed)) return null;
  const ms = Date.parse(trimmed);
  if (!Number.isFinite(ms)) return null;
  return ms;
}

export function isFreshDataTimestamp(tsMs, nowMs) {
  if (typeof tsMs !== 'number' || !Number.isFinite(tsMs)) return false;
  return tsMs >= nowMs - DATA_TIMESTAMP_MAX_PAST_MS && tsMs <= nowMs + DATA_TIMESTAMP_MAX_FUTURE_MS;
}

export function isScheduledRemark(item) {
  if (!item || typeof item !== 'object') return false;
  const rmkEn = typeof item.rmk_en === 'string' ? item.rmk_en : '';
  const rmkTc = typeof item.rmk_tc === 'string' ? item.rmk_tc : '';
  const rmkSc = typeof item.rmk_sc === 'string' ? item.rmk_sc : '';

  if (SCHEDULED_EN_RE.test(rmkEn)) return true;
  if (SCHEDULED_ZH_RE.test(rmkTc) || SCHEDULED_ZH_RE.test(rmkSc) || SCHEDULED_ZH_RE.test(rmkEn)) {
    return true;
  }
  return false;
}

export function formatHongKongHHmm(epochMs) {
  return HK_TIME_FORMATTER.format(new Date(epochMs));
}

/**
 * Selects the earliest valid actual ETA for an alert from a KMB /stop-eta/{stopId} response.
 * - Requires offset-aware data_timestamp in [now - 120s, now + 30s].
 * - Matches route, dir, normalized service_type, and normalized seq.
 * - Rejects scheduled remarks even when eta carries a non-null timestamp.
 * - Requires offset-aware eta in (now, now + leadMinutes].
 * - Returns the earliest matching ETA or null.
 */
export function selectMatchingEta({ alert, responseBody, nowMs }) {
  if (!responseBody || typeof responseBody !== 'object' || !Array.isArray(responseBody.data)) {
    return null;
  }

  const topDataTsMs = parseOffsetIsoTimestamp(
    responseBody.data_timestamp !== undefined && responseBody.data_timestamp !== null
      ? responseBody.data_timestamp
      : responseBody.generated_timestamp,
  );
  const windowEndMs = nowMs + alert.lead_minutes * 60_000;

  let best = null;

  for (const item of responseBody.data) {
    if (!item || typeof item !== 'object') continue;

    const itemDataTsMs = item.data_timestamp !== undefined && item.data_timestamp !== null
      ? parseOffsetIsoTimestamp(item.data_timestamp)
      : topDataTsMs;

    if (!isFreshDataTimestamp(itemDataTsMs, nowMs)) continue;

    const route = typeof item.route === 'string' ? item.route.trim().toUpperCase() : '';
    const dir = typeof item.dir === 'string' ? item.dir.trim().toUpperCase() : '';
    const serviceType = normalizePositiveInt(item.service_type, MAX_SERVICE_TYPE);
    const seq = normalizePositiveInt(item.seq, MAX_STOP_SEQUENCE);

    if (route !== alert.route) continue;
    if (dir !== alert.direction) continue;
    if (serviceType !== alert.service_type) continue;
    if (seq !== alert.stop_sequence) continue;

    // Reject scheduled operator remarks even if eta has a timestamp.
    if (isScheduledRemark(item)) continue;

    const etaMs = parseOffsetIsoTimestamp(item.eta);
    if (etaMs === null) continue;

    // Strict half-open window: (now, now + leadMinutes]
    if (etaMs <= nowMs || etaMs > windowEndMs) continue;

    if (!best || etaMs < best.etaMs) {
      best = {
        etaMs,
        etaIso: new Date(etaMs).toISOString(),
        dataTimestampMs: itemDataTsMs,
      };
    }
  }

  return best;
}
