import http from 'node:http';
import https from 'node:https';
import { MAX_SERVICE_TYPE, MAX_STOP_SEQUENCE, normalizePositiveInt } from './validation.js';

export class KmbUpstreamError extends Error {
  constructor(message, code = 'upstream_unavailable') {
    super(message);
    this.name = 'KmbUpstreamError';
    this.code = code;
  }
}

class BoundedTtlCache {
  constructor({ ttlMs, maxEntries }) {
    this.ttlMs = ttlMs;
    this.maxEntries = maxEntries;
    this.map = new Map();
  }

  get(key, nowMs) {
    const entry = this.map.get(key);
    if (!entry) return undefined;
    if (entry.expiresAt <= nowMs) {
      this.map.delete(key);
      return undefined;
    }
    return entry.value;
  }

  set(key, value, nowMs) {
    if (this.map.size >= this.maxEntries && !this.map.has(key)) {
      const oldest = this.map.keys().next().value;
      this.map.delete(oldest);
    }
    this.map.set(key, { value, expiresAt: nowMs + this.ttlMs });
  }
}

function defaultFetchJson(urlStr, { timeoutMs, maxBytes }) {
  return new Promise((resolve, reject) => {
    const url = new URL(urlStr);
    const transport = url.protocol === 'https:' ? https : http;
    let settled = false;

    const done = (err, value) => {
      if (settled) return;
      settled = true;
      if (err) reject(err);
      else resolve(value);
    };

    const req = transport.request(
      url,
      {
        method: 'GET',
        headers: {
          accept: 'application/json',
          'user-agent': 'hk-yaugak-bus-alerts/1.0',
        },
        timeout: timeoutMs,
      },
      (res) => {
        const chunks = [];
        let totalBytes = 0;

        res.on('data', (chunk) => {
          totalBytes += chunk.length;
          if (totalBytes > maxBytes) {
            req.destroy();
            done(new KmbUpstreamError('KMB response exceeded maximum allowed size'));
            return;
          }
          chunks.push(chunk);
        });

        res.on('end', () => {
          const status = res.statusCode || 0;
          if (status < 200 || status >= 300) {
            done(new KmbUpstreamError(`KMB upstream HTTP ${status}`));
            return;
          }
          try {
            const parsed = JSON.parse(Buffer.concat(chunks).toString('utf8'));
            done(null, parsed);
          } catch {
            done(new KmbUpstreamError('KMB upstream returned invalid JSON'));
          }
        });

        res.on('error', () => {
          done(new KmbUpstreamError('KMB response stream error'));
        });
      },
    );

    req.on('timeout', () => {
      req.destroy();
      done(new KmbUpstreamError('KMB upstream request timed out'));
    });

    req.on('error', () => {
      done(new KmbUpstreamError('KMB upstream network error'));
    });

    req.end();
  });
}

export class KmbClient {
  constructor({
    baseUrl = 'https://data.etabus.gov.hk',
    timeoutMs = 5000,
    maxResponseBytes = 2 * 1024 * 1024,
    routeStopCacheTtlMs = 6 * 60 * 60 * 1000,
    stopCacheTtlMs = 24 * 60 * 60 * 1000,
    fetchJson = defaultFetchJson,
  } = {}) {
    this.baseUrl = baseUrl.replace(/\/+$/, '');
    this.timeoutMs = timeoutMs;
    this.maxResponseBytes = maxResponseBytes;
    this.fetchJson = fetchJson;
    this.routeStopCache = new BoundedTtlCache({ ttlMs: routeStopCacheTtlMs, maxEntries: 2000 });
    this.stopCache = new BoundedTtlCache({ ttlMs: stopCacheTtlMs, maxEntries: 5000 });
  }

  async getRouteStops(route, direction, serviceType, nowMs = Date.now()) {
    const bound = direction === 'O' ? 'outbound' : 'inbound';
    const cacheKey = `${route}:${bound}:${serviceType}`;
    const cached = this.routeStopCache.get(cacheKey, nowMs);
    if (cached !== undefined) return cached;

    const url = `${this.baseUrl}/v1/transport/kmb/route-stop/${encodeURIComponent(route)}/${bound}/${encodeURIComponent(String(serviceType))}`;
    const body = await this.fetchJson(url, {
      timeoutMs: this.timeoutMs,
      maxBytes: this.maxResponseBytes,
    });

    if (!body || typeof body !== 'object' || !Array.isArray(body.data)) {
      throw new KmbUpstreamError('Malformed KMB route-stop payload');
    }

    const normalized = [];
    for (const item of body.data) {
      if (!item || typeof item !== 'object') continue;
      const stop = typeof item.stop === 'string' ? item.stop.trim().toUpperCase() : '';
      const seq = normalizePositiveInt(item.seq, MAX_STOP_SEQUENCE);
      const itemSvc = normalizePositiveInt(item.service_type, MAX_SERVICE_TYPE);
      if (!stop || seq === null || itemSvc === null) continue;
      normalized.push({ stop, seq, serviceType: itemSvc });
    }

    if (normalized.length > 0) {
      this.routeStopCache.set(cacheKey, normalized, nowMs);
    }
    return normalized;
  }

  async getStopNameTc(stopId, nowMs = Date.now()) {
    const cached = this.stopCache.get(stopId, nowMs);
    if (cached !== undefined) return cached;

    const url = `${this.baseUrl}/v1/transport/kmb/stop/${encodeURIComponent(stopId)}`;
    const body = await this.fetchJson(url, {
      timeoutMs: this.timeoutMs,
      maxBytes: this.maxResponseBytes,
    });

    const nameTc = typeof body?.data?.name_tc === 'string' ? body.data.name_tc.trim() : '';
    if (!nameTc) {
      throw new KmbUpstreamError('KMB stop metadata missing authoritative name_tc');
    }

    this.stopCache.set(stopId, nameTc, nowMs);
    return nameTc;
  }

  async validateAndResolveStop({ route, direction, serviceType, stopId, stopSequence, nowMs = Date.now() }) {
    const entries = await this.getRouteStops(route, direction, serviceType, nowMs);
    const matches = entries.filter((e) => e.stop === stopId && e.serviceType === serviceType);

    if (matches.length === 0) {
      return {
        ok: false,
        statusCode: 422,
        error: 'invalid_route_stop',
        message: 'stopId does not belong to the specified route, direction, and serviceType.',
      };
    }

    let resolvedSeq;
    if (stopSequence !== null && stopSequence !== undefined) {
      const exact = matches.find((e) => e.seq === stopSequence);
      if (!exact) {
        return {
          ok: false,
          statusCode: 422,
          error: 'invalid_stop_sequence',
          message: 'stopSequence does not match this stop on the specified route.',
        };
      }
      resolvedSeq = exact.seq;
    } else {
      const uniqueSeqs = [...new Set(matches.map((e) => e.seq))].sort((a, b) => a - b);
      if (uniqueSeqs.length > 1) {
        return {
          ok: false,
          statusCode: 422,
          error: 'ambiguous_stop_sequence',
          message: 'stopSequence is required because this stop appears multiple times on the route.',
          candidateSequences: uniqueSeqs,
        };
      }
      resolvedSeq = uniqueSeqs[0];
    }

    const stopName = await this.getStopNameTc(stopId, nowMs);
    return {
      ok: true,
      stopSequence: resolvedSeq,
      stopName,
    };
  }

  async getStopEta(stopId) {
    const url = `${this.baseUrl}/v1/transport/kmb/stop-eta/${encodeURIComponent(stopId)}`;
    const body = await this.fetchJson(url, {
      timeoutMs: this.timeoutMs,
      maxBytes: this.maxResponseBytes,
    });
    if (!body || typeof body !== 'object' || !Array.isArray(body.data)) {
      throw new KmbUpstreamError('Malformed KMB stop-eta payload');
    }
    if (
      (body.data_timestamp === undefined || body.data_timestamp === null)
      && typeof body.generated_timestamp === 'string'
      && body.generated_timestamp.trim() !== ''
    ) {
      return {
        ...body,
        data_timestamp: body.generated_timestamp,
      };
    }
    return body;
  }
}
