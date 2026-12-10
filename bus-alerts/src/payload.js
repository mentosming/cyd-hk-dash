import { formatHongKongHHmm } from './eta.js';

export const PUSH_ETA_GRACE_SECONDS = 120;
export const MAX_PUSH_TTL_SECONDS = 900;

export function buildDeepLink({
  scheme,
  stopId,
  route,
  direction,
  serviceType,
  stopSequence,
  alertId,
}) {
  const params = new URLSearchParams({
    stopId,
    route,
    direction,
    serviceType: String(serviceType),
    stopSequence: String(stopSequence),
    alertId,
  });
  return `${scheme}://bus/stop?${params.toString()}`;
}

/**
 * Payload `expiresAt` is the tap / deep-link deadline clients enforce.
 * Immediate alerts keep the stored expiry. A scheduled window constrains
 * dispatch only, so a push sent just before `notifyUntil` stays tappable
 * until the later of `notifyUntil` and ETA + grace. Transport deadlines
 * (APNs expiration, FCM TTL) still use the stored expiry.
 */
function notificationDataExpiryMs({ alert, etaMs }) {
  if (alert.notify_from == null) return alert.expires_at;
  return Math.max(alert.expires_at, etaMs + PUSH_ETA_GRACE_SECONDS * 1000);
}

export function buildNotificationContent({ alert, etaMs, appUrlScheme }) {
  const etaIso = new Date(etaMs).toISOString();
  const expiresAtIso = new Date(notificationDataExpiryMs({ alert, etaMs })).toISOString();
  const etaLocalHHmm = formatHongKongHHmm(etaMs);
  const stopName = alert.stop_name;

  const title = `九巴 ${alert.route} 號即將到站`;
  const body = `${alert.route} 預計 ${etaLocalHHmm} 到達 ${stopName}`;
  const deepLink = buildDeepLink({
    scheme: appUrlScheme,
    stopId: alert.stop_id,
    route: alert.route,
    direction: alert.direction,
    serviceType: alert.service_type,
    stopSequence: alert.stop_sequence,
    alertId: alert.id,
  });

  return {
    title,
    body,
    etaIso,
    etaLocalHHmm,
    expiresAtIso,
    deepLink,
    stopName,
  };
}

export function buildApnsPayload({ alert, etaMs, appUrlScheme }) {
  const content = buildNotificationContent({ alert, etaMs, appUrlScheme });
  return {
    aps: {
      alert: {
        title: content.title,
        body: content.body,
      },
      sound: 'default',
    },
    version: '1',
    type: 'bus_arrival_alert',
    alertId: alert.id,
    route: alert.route,
    stopId: alert.stop_id,
    direction: alert.direction,
    serviceType: alert.service_type,
    stopSequence: alert.stop_sequence,
    stopName: content.stopName,
    etaAt: content.etaIso,
    etaLocalHHmm: content.etaLocalHHmm,
    expiresAt: content.expiresAtIso,
    deepLink: content.deepLink,
  };
}

/**
 * Builds an Android FCM v1 data-only high-priority message.
 * Every value inside message.data is guaranteed to be a scalar string.
 */
export function buildFcmMessage({ alert, token, etaMs, nowMs, appUrlScheme }) {
  const content = buildNotificationContent({ alert, etaMs, appUrlScheme });
  const etaRemSec = Math.floor((etaMs - nowMs) / 1000) + PUSH_ETA_GRACE_SECONDS;
  const expRemSec = Math.floor((alert.expires_at - nowMs) / 1000);
  const ttlSec = Math.max(0, Math.min(etaRemSec, expRemSec, MAX_PUSH_TTL_SECONDS));

  const data = {
    version: '1',
    type: 'bus_arrival_alert',
    alertId: String(alert.id),
    eventId: String(alert.delivery_event_id || alert.id),
    route: String(alert.route),
    stopId: String(alert.stop_id),
    direction: String(alert.direction),
    serviceType: String(alert.service_type),
    stopSequence: String(alert.stop_sequence),
    stopName: String(content.stopName),
    etaAt: String(content.etaIso),
    etaLocalHHmm: String(content.etaLocalHHmm),
    expiresAt: String(content.expiresAtIso),
    title: String(content.title),
    body: String(content.body),
    deepLink: String(content.deepLink),
  };

  return {
    message: {
      token,
      android: {
        priority: 'HIGH',
        ttl: `${ttlSec}s`,
      },
      data,
    },
  };
}

export function computeApnsExpirationEpochSeconds({ etaMs, expiresAtMs, nowMs }) {
  const nowSec = Math.floor(nowMs / 1000);
  const etaCap = Math.floor(etaMs / 1000) + PUSH_ETA_GRACE_SECONDS;
  const expCap = Math.floor(expiresAtMs / 1000);
  const expirationSec = Math.min(etaCap, expCap, nowSec + MAX_PUSH_TTL_SECONDS);
  return expirationSec > nowSec ? expirationSec : 0;
}
