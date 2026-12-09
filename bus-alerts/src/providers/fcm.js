import crypto from 'node:crypto';
import http from 'node:http';
import https from 'node:https';
import { buildFcmMessage } from '../payload.js';

const FCM_SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';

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

function httpPost(urlStr, { headers, body, timeoutMs }) {
  return new Promise((resolve, reject) => {
    const url = new URL(urlStr);
    const transport = url.protocol === 'https:' ? https : http;
    const bodyBuf = Buffer.isBuffer(body) ? body : Buffer.from(body, 'utf8');
    let settled = false;

    const done = (err, res) => {
      if (settled) return;
      settled = true;
      if (err) reject(err);
      else resolve(res);
    };

    const req = transport.request(
      url,
      {
        method: 'POST',
        headers: {
          ...headers,
          'content-length': String(bodyBuf.length),
        },
        timeout: timeoutMs,
      },
      (res) => {
        const chunks = [];
        let total = 0;
        res.on('data', (chunk) => {
          total += chunk.length;
          if (total <= 256 * 1024) chunks.push(chunk);
        });
        res.on('end', () => {
          done(null, {
            statusCode: res.statusCode || 0,
            headers: res.headers,
            body: Buffer.concat(chunks).toString('utf8'),
          });
        });
        res.on('error', (err) => done(err));
      },
    );

    req.on('timeout', () => {
      req.destroy();
      const err = new Error('timeout');
      err.code = 'ETIMEDOUT';
      done(err);
    });

    req.on('error', (err) => done(err));
    req.end(bodyBuf);
  });
}

function extractFcmErrorCode(parsedBody) {
  const details = parsedBody?.error?.details;
  if (Array.isArray(details)) {
    for (const detail of details) {
      if (
        detail
        && typeof detail === 'object'
        && typeof detail['@type'] === 'string'
        && detail['@type'].endsWith('FcmError')
        && typeof detail.errorCode === 'string'
      ) {
        return detail.errorCode;
      }
    }
  }
  return typeof parsedBody?.error?.status === 'string' ? parsedBody.error.status : null;
}

/**
 * Android FCM HTTP v1 provider using Google service account OAuth2 JWT assertion.
 * Sends data-only high-priority messages with scalar string data values.
 * Disables installation tokens ONLY on UNREGISTERED.
 */
export class FcmProvider {
  constructor(fcmConfig, { appUrlScheme = 'hkcardash', post = httpPost } = {}) {
    this.config = Object.freeze({ ...fcmConfig });
    this.appUrlScheme = appUrlScheme;
    this.post = post;
    this.privateKeyObj = this.config.privateKey
      ? crypto.createPrivateKey(this.config.privateKey)
      : null;
    this.cachedAccessToken = null;
    this.accessTokenExpiresAtMs = 0;
  }

  isConfigured() {
    return Boolean(this.config.projectId && this.config.clientEmail && this.privateKeyObj);
  }

  #createJwtAssertion(nowMs) {
    const iat = Math.floor(nowMs / 1000);
    const header = base64UrlJson({ alg: 'RS256', typ: 'JWT' });
    const claims = base64UrlJson({
      iss: this.config.clientEmail,
      scope: FCM_SCOPE,
      aud: this.config.oauthTokenUrl,
      iat,
      exp: iat + 3600,
    });
    const signingInput = `${header}.${claims}`;
    const sig = crypto.sign('RSA-SHA256', Buffer.from(signingInput, 'utf8'), this.privateKeyObj);
    return `${signingInput}.${sig.toString('base64url')}`;
  }

  async getAccessToken(nowMs = Date.now()) {
    if (!this.isConfigured()) {
      throw new Error('FCM provider is not configured');
    }
    if (this.cachedAccessToken && nowMs < this.accessTokenExpiresAtMs) {
      return this.cachedAccessToken;
    }

    const assertion = this.#createJwtAssertion(nowMs);
    const formBody = new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }).toString();

    const res = await this.post(this.config.oauthTokenUrl, {
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: formBody,
      timeoutMs: this.config.timeoutMs,
    });

    if (res.statusCode !== 200) {
      throw new Error(`FCM OAuth token exchange failed with HTTP ${res.statusCode}`);
    }

    const parsed = JSON.parse(res.body);
    if (typeof parsed.access_token !== 'string' || !parsed.access_token) {
      throw new Error('FCM OAuth token response missing access_token');
    }

    const expiresInSec = Number(parsed.expires_in) || 3600;
    const ttlMs = Math.max(60_000, (expiresInSec - 300) * 1000);
    this.cachedAccessToken = parsed.access_token;
    this.accessTokenExpiresAtMs = nowMs + ttlMs;
    return this.cachedAccessToken;
  }

  async send({ alert, token, etaMs, nowMs = Date.now() }) {
    if (!this.isConfigured()) {
      return { status: 'permanent_error', reason: 'fcm_not_configured' };
    }

    let accessToken;
    try {
      accessToken = await this.getAccessToken(nowMs);
    } catch {
      return { status: 'retryable', retryAfterMs: null, reason: 'fcm_oauth_unavailable' };
    }

    const messagePayload = buildFcmMessage({
      alert,
      token,
      etaMs,
      nowMs,
      appUrlScheme: this.appUrlScheme,
    });

    const url = `${this.config.endpointBase}/v1/projects/${encodeURIComponent(this.config.projectId)}/messages:send`;

    let res;
    try {
      res = await this.post(url, {
        headers: {
          authorization: `Bearer ${accessToken}`,
          'content-type': 'application/json; charset=utf-8',
        },
        body: JSON.stringify(messagePayload),
        timeoutMs: this.config.timeoutMs,
      });
    } catch {
      return { status: 'ambiguous', reason: 'fcm_transport_error' };
    }

    if (res.statusCode === 200) {
      return { status: 'sent' };
    }

    let parsed = null;
    try {
      parsed = JSON.parse(res.body);
    } catch {
      // ignore non-JSON body
    }

    const errorCode = extractFcmErrorCode(parsed) || `http_${res.statusCode}`;

    // Disable Android installation token on UNREGISTERED ONLY.
    if (errorCode === 'UNREGISTERED') {
      return { status: 'token_invalid', reason: 'UNREGISTERED' };
    }

    if (
      res.statusCode === 429
      || res.statusCode === 500
      || res.statusCode === 503
      || errorCode === 'UNAVAILABLE'
      || errorCode === 'INTERNAL'
      || errorCode === 'QUOTA_EXCEEDED'
    ) {
      return {
        status: 'retryable',
        retryAfterMs: parseRetryAfterMs(res.headers?.['retry-after']),
        reason: errorCode,
      };
    }

    return { status: 'permanent_error', reason: errorCode };
  }
}
