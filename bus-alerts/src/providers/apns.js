import crypto from 'node:crypto';
import http2 from 'node:http2';
import { buildApnsPayload, computeApnsExpirationEpochSeconds } from '../payload.js';

export const APNS_TOKEN_CACHE_TTL_MS = 45 * 60 * 1000;

function base64UrlJson(obj) {
  return Buffer.from(JSON.stringify(obj), 'utf8').toString('base64url');
}

function parseRetryAfterMs(headerVal) {
  if (!headerVal) return null;
  const sec = Number(headerVal);
  if (Number.isFinite(sec) && sec > 0) return Math.round(sec * 1000);
  const dateMs = Date.parse(headerVal);
  if (Number.isFinite(dateMs)) {
    const delta = dateMs - Date.now();
    return delta > 0 ? delta : null;
  }
  return null;
}

/**
 * APNs HTTP/2 provider with ES256 raw IEEE-P1363 JWT cached for 45 minutes.
 * Environment, endpoint, bundle ID, and signing credentials come exclusively from server config.
 */
export class ApnsProvider {
  constructor(apnsConfig, { appUrlScheme = 'hkcardash', http2Connect = http2.connect } = {}) {
    this.config = Object.freeze({ ...apnsConfig });
    this.appUrlScheme = appUrlScheme;
    this.http2Connect = http2Connect;
    this.privateKeyObj = this.config.privateKey
      ? crypto.createPrivateKey(this.config.privateKey)
      : null;
    this.cachedJwt = null;
    this.cachedJwtIssuedAtMs = 0;
  }

  isConfigured() {
    return Boolean(this.config.teamId && this.config.keyId && this.config.bundleId && this.privateKeyObj);
  }

  getAuthJwt(nowMs = Date.now()) {
    if (!this.isConfigured()) {
      throw new Error('APNs provider is not configured');
    }
    if (this.cachedJwt && nowMs - this.cachedJwtIssuedAtMs < APNS_TOKEN_CACHE_TTL_MS) {
      return this.cachedJwt;
    }

    const header = base64UrlJson({ alg: 'ES256', kid: this.config.keyId });
    const claims = base64UrlJson({
      iss: this.config.teamId,
      iat: Math.floor(nowMs / 1000),
    });
    const signingInput = `${header}.${claims}`;

    // Raw 64-byte IEEE-P1363 (r || s) ES256 signature required by RFC 7515 / APNs.
    const signature = crypto.sign('sha256', Buffer.from(signingInput, 'utf8'), {
      key: this.privateKeyObj,
      dsaEncoding: 'ieee-p1363',
    });

    this.cachedJwt = `${signingInput}.${signature.toString('base64url')}`;
    this.cachedJwtIssuedAtMs = nowMs;
    return this.cachedJwt;
  }

  async send({ alert, token, etaMs, nowMs = Date.now() }) {
    if (!this.isConfigured()) {
      return { status: 'permanent_error', reason: 'apns_not_configured' };
    }

    const jwt = this.getAuthJwt(nowMs);
    const payload = buildApnsPayload({
      alert,
      etaMs,
      appUrlScheme: this.appUrlScheme,
    });
    const bodyBuf = Buffer.from(JSON.stringify(payload), 'utf8');
    const expirationSec = computeApnsExpirationEpochSeconds({
      etaMs,
      expiresAtMs: alert.expires_at,
      nowMs,
    });

    const headers = {
      ':method': 'POST',
      ':path': `/3/device/${encodeURIComponent(token)}`,
      authorization: `bearer ${jwt}`,
      'apns-push-type': 'alert',
      'apns-priority': '10',
      'apns-topic': this.config.bundleId,
      'apns-id': alert.delivery_event_id,
      'apns-expiration': String(expirationSec),
      'content-type': 'application/json',
      'content-length': String(bodyBuf.length),
    };

    return this.#sendHttp2(headers, bodyBuf);
  }

  #sendHttp2(headers, bodyBuf) {
    return new Promise((resolve) => {
      let settled = false;
      let client = null;

      const finish = (result) => {
        if (settled) return;
        settled = true;
        if (client && !client.destroyed) {
          try {
            client.close();
          } catch {
            // ignore
          }
        }
        resolve(result);
      };

      try {
        client = this.http2Connect(this.config.endpoint);
      } catch {
        finish({ status: 'ambiguous', reason: 'apns_connect_error' });
        return;
      }

      const timer = setTimeout(() => {
        if (client && !client.destroyed) client.destroy();
        finish({ status: 'ambiguous', reason: 'apns_timeout' });
      }, this.config.timeoutMs);

      client.on('error', () => {
        clearTimeout(timer);
        finish({ status: 'ambiguous', reason: 'apns_transport_error' });
      });

      const req = client.request(headers);
      let statusCode = 0;
      let retryAfterHeader = null;
      const chunks = [];

      req.on('response', (resHeaders) => {
        statusCode = Number(resHeaders[':status'] || 0);
        retryAfterHeader = resHeaders['retry-after'] || null;
      });

      req.on('data', (chunk) => {
        if (chunks.length < 32) chunks.push(chunk);
      });

      req.on('end', () => {
        clearTimeout(timer);
        if (statusCode === 200) {
          finish({ status: 'sent' });
          return;
        }

        let apnsReason = `http_${statusCode}`;
        try {
          const parsed = JSON.parse(Buffer.concat(chunks).toString('utf8'));
          if (typeof parsed?.reason === 'string' && parsed.reason) {
            apnsReason = parsed.reason;
          }
        } catch {
          // ignore non-JSON error body
        }

        if (
          statusCode === 410
          || (statusCode === 400 && (
            apnsReason === 'BadDeviceToken'
            || apnsReason === 'Unregistered'
            || apnsReason === 'DeviceTokenNotForTopic'
          ))
        ) {
          finish({ status: 'token_invalid', reason: apnsReason });
          return;
        }

        if (statusCode === 429 || statusCode === 500 || statusCode === 503) {
          finish({
            status: 'retryable',
            retryAfterMs: parseRetryAfterMs(retryAfterHeader),
            reason: apnsReason,
          });
          return;
        }

        finish({ status: 'permanent_error', reason: apnsReason });
      });

      req.on('error', () => {
        clearTimeout(timer);
        finish({ status: 'ambiguous', reason: 'apns_stream_error' });
      });

      req.end(bodyBuf);
    });
  }
}
