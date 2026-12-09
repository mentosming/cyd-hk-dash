import crypto from 'node:crypto';
import http2 from 'node:http2';
import { buildApnsPayload, computeApnsExpirationEpochSeconds } from '../payload.js';

export const APNS_TOKEN_CACHE_TTL_MS = 45 * 60 * 1000;
const DEFINITIVE_AUTH_REASONS = new Set(['ExpiredProviderToken', 'InvalidProviderToken']);
const MAX_AUTH_ATTEMPTS = 2;

function base64UrlJson(obj) {
  return Buffer.from(JSON.stringify(obj), 'utf8').toString('base64url');
}

function parseRetryAfterMs(headerVal, nowMs = Date.now()) {
  if (!headerVal) return null;
  const sec = Number(headerVal);
  if (Number.isFinite(sec) && sec > 0) return Math.round(sec * 1000);
  const dateMs = Date.parse(headerVal);
  if (Number.isFinite(dateMs)) {
    const delta = dateMs - nowMs;
    return delta > 0 ? delta : null;
  }
  return null;
}

/**
 * APNs HTTP/2 provider with ES256 raw IEEE-P1363 JWT cached for 45 minutes
 * and persistent HTTP/2 session reuse across pushes.
 * Environment, endpoint, bundle ID, and signing credentials come exclusively from server config.
 */
export class ApnsProvider {
  #activeSession = null;
  #sessions = new Set();

  constructor(
    apnsConfig,
    {
      appUrlScheme = 'hkcardash',
      http2Connect = http2.connect,
      now = () => Date.now(),
    } = {},
  ) {
    this.config = Object.freeze({ ...apnsConfig });
    this.appUrlScheme = appUrlScheme;
    this.http2Connect = http2Connect;
    this.now = now;
    this.privateKeyObj = this.config.privateKey
      ? crypto.createPrivateKey(this.config.privateKey)
      : null;
    this.cachedJwt = null;
    this.cachedJwtIssuedAtMs = 0;
  }

  isConfigured() {
    return Boolean(this.config.teamId && this.config.keyId && this.config.bundleId && this.privateKeyObj);
  }

  clearCachedJwt(expectedJwt = null) {
    if (expectedJwt === null || this.cachedJwt === expectedJwt) {
      this.cachedJwt = null;
      this.cachedJwtIssuedAtMs = 0;
    }
  }

  getAuthJwt(nowMs = this.now()) {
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

  async close() {
    const sessions = [...this.#sessions];
    this.#activeSession = null;
    this.#sessions.clear();

    await Promise.all(sessions.map((state) => new Promise((resolve) => {
      const { session } = state;
      state.draining = true;
      if (!session || session.destroyed) {
        resolve();
        return;
      }

      let done = false;
      const finish = () => {
        if (done) return;
        done = true;
        clearTimeout(forceTimer);
        resolve();
      };

      const forceTimer = setTimeout(() => {
        try {
          session.destroy?.();
        } catch {
          // ignore
        }
        finish();
      }, Math.min(this.config.timeoutMs || 5000, 1000));
      forceTimer.unref?.();

      session.once?.('close', finish);
      try {
        if (typeof session.close === 'function') {
          session.close(finish);
        } else if (typeof session.destroy === 'function') {
          session.destroy();
          finish();
        } else {
          finish();
        }
      } catch {
        finish();
      }
    })));
  }

  async send({ alert, token, etaMs, nowMs }) {
    if (!this.isConfigured()) {
      return { status: 'permanent_error', reason: 'apns_not_configured' };
    }

    const clockStartMs = this.now();
    const currentNowMs = () => (
      nowMs === undefined
        ? this.now()
        : nowMs + Math.max(0, this.now() - clockStartMs)
    );

    const payload = buildApnsPayload({
      alert,
      etaMs,
      appUrlScheme: this.appUrlScheme,
    });
    const bodyBuf = Buffer.from(JSON.stringify(payload), 'utf8');
    const pushId = alert.delivery_event_id;

    for (let attempt = 0; attempt < MAX_AUTH_ATTEMPTS; attempt += 1) {
      const attemptNowMs = currentNowMs();
      const jwt = this.getAuthJwt(attemptNowMs);
      const expirationSec = computeApnsExpirationEpochSeconds({
        etaMs,
        expiresAtMs: alert.expires_at,
        nowMs: attemptNowMs,
      });

      const headers = {
        ':method': 'POST',
        ':path': `/3/device/${encodeURIComponent(token)}`,
        authorization: `bearer ${jwt}`,
        'apns-push-type': 'alert',
        'apns-priority': '10',
        'apns-topic': this.config.bundleId,
        'apns-id': pushId,
        'apns-expiration': String(expirationSec),
        'content-type': 'application/json',
        'content-length': String(bodyBuf.length),
      };

      const result = await this.#sendHttp2(headers, bodyBuf);
      if (result.status !== 'provider_token_rejected') {
        return result;
      }

      // Definitive APNs provider JWT rejection: push was not delivered.
      this.clearCachedJwt(jwt);

      const hasRemainingRetry = attempt + 1 < MAX_AUTH_ATTEMPTS;
      const retryNowMs = currentNowMs();
      const withinDeliveryWindow = retryNowMs < etaMs && retryNowMs < alert.expires_at;

      if (!hasRemainingRetry || !withinDeliveryWindow) {
        return { status: 'permanent_error', reason: result.reason };
      }
    }

    return { status: 'permanent_error', reason: 'provider_token_rejected' };
  }

  #isSessionUsable(state) {
    if (!state || state.draining) return false;
    const { session } = state;
    if (!session) return false;
    if (session.closed || session.destroyed) return false;
    return true;
  }

  #failActiveRequests(state, result) {
    const callbacks = [...state.activeRequests];
    state.activeRequests.clear();
    for (const cb of callbacks) {
      cb(result);
    }
  }

  #closeSessionQuietly(state) {
    const { session } = state;
    this.#sessions.delete(state);
    if (!session || session.destroyed || session.closed) return;
    try {
      session.close?.();
    } catch {
      try {
        session.destroy?.();
      } catch {
        // ignore
      }
    }
  }

  #getOrCreateSession() {
    if (this.#isSessionUsable(this.#activeSession)) {
      return this.#activeSession;
    }

    let session;
    try {
      session = this.http2Connect(this.config.endpoint);
    } catch {
      return null;
    }
    if (!session) return null;

    const state = {
      session,
      draining: false,
      activeRequests: new Set(),
    };
    this.#activeSession = state;
    this.#sessions.add(state);

    session.on('goaway', () => {
      state.draining = true;
      if (this.#activeSession === state) {
        this.#activeSession = null;
      }
      if (state.activeRequests.size === 0) {
        this.#closeSessionQuietly(state);
      }
    });

    session.on('error', () => {
      state.draining = true;
      if (this.#activeSession === state) {
        this.#activeSession = null;
      }
      this.#sessions.delete(state);
      this.#failActiveRequests(state, { status: 'ambiguous', reason: 'apns_transport_error' });
    });

    session.on('close', () => {
      state.draining = true;
      if (this.#activeSession === state) {
        this.#activeSession = null;
      }
      this.#sessions.delete(state);
      this.#failActiveRequests(state, { status: 'ambiguous', reason: 'apns_transport_error' });
    });

    return state;
  }

  #sendHttp2(headers, bodyBuf) {
    return new Promise((resolve) => {
      const state = this.#getOrCreateSession();
      if (!state) {
        resolve({ status: 'ambiguous', reason: 'apns_connect_error' });
        return;
      }

      let settled = false;
      let req = null;
      let timer = null;

      const finish = (result) => {
        if (settled) return;
        settled = true;
        if (timer) {
          clearTimeout(timer);
          timer = null;
        }
        state.activeRequests.delete(onSessionFailure);
        if (state.draining && state.activeRequests.size === 0) {
          this.#closeSessionQuietly(state);
        }
        resolve(result);
      };

      const onSessionFailure = (result) => {
        finish(result);
      };

      state.activeRequests.add(onSessionFailure);

      try {
        req = state.session.request(headers);
      } catch {
        state.draining = true;
        if (this.#activeSession === state) {
          this.#activeSession = null;
        }
        finish({ status: 'ambiguous', reason: 'apns_transport_error' });
        return;
      }

      const cancelTimedOutStream = () => {
        if (settled) return;
        finish({ status: 'ambiguous', reason: 'apns_timeout' });
        try {
          if (req && !req.destroyed && !req.closed) {
            if (typeof req.close === 'function') {
              req.close(http2.constants.NGHTTP2_CANCEL);
            } else if (typeof req.destroy === 'function') {
              req.destroy();
            }
          }
        } catch {
          try {
            req?.destroy?.();
          } catch {
            // ignore
          }
        }
      };

      timer = setTimeout(cancelTimedOutStream, this.config.timeoutMs);

      let statusCode = 0;
      let retryAfterHeader = null;
      const chunks = [];
      let totalBytes = 0;

      req.on('response', (resHeaders) => {
        if (settled) return;
        statusCode = Number(resHeaders[':status'] || 0);
        retryAfterHeader = resHeaders['retry-after'] || null;
      });

      req.on('data', (chunk) => {
        if (settled) return;
        const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        if (totalBytes + buf.length <= 64 * 1024 && chunks.length < 32) {
          chunks.push(buf);
          totalBytes += buf.length;
        }
      });

      req.on('end', () => {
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

        if (statusCode === 403 && DEFINITIVE_AUTH_REASONS.has(apnsReason)) {
          finish({ status: 'provider_token_rejected', reason: apnsReason });
          return;
        }

        if (statusCode === 429 || statusCode === 500 || statusCode === 503) {
          finish({
            status: 'retryable',
            retryAfterMs: parseRetryAfterMs(retryAfterHeader, this.now()),
            reason: apnsReason,
          });
          return;
        }

        finish({ status: 'permanent_error', reason: apnsReason });
      });

      req.on('timeout', cancelTimedOutStream);

      req.on('error', () => {
        finish({ status: 'ambiguous', reason: 'apns_stream_error' });
      });

      req.on('aborted', () => {
        finish({ status: 'ambiguous', reason: 'apns_stream_aborted' });
      });

      req.on('close', () => {
        finish({ status: 'ambiguous', reason: 'apns_stream_closed' });
      });

      try {
        req.end(bodyBuf);
      } catch {
        finish({ status: 'ambiguous', reason: 'apns_stream_error' });
      }
    });
  }
}
