import net from 'node:net';

export function normalizeIp(raw) {
  if (typeof raw !== 'string') return '';
  let ip = raw.trim().toLowerCase();
  if (!ip) return '';
  // Strip IPv4-mapped IPv6 prefix ::ffff:127.0.0.1
  if (ip.startsWith('::ffff:')) {
    const v4 = ip.slice(7);
    if (net.isIPv4(v4)) {
      ip = v4;
    }
  }
  return net.isIP(ip) ? ip : '';
}

/**
 * Resolves the client IP using trusted reverse proxy rules:
 * - If trustedProxyIps is empty OR peer socket IP is not in trustedProxyIps,
 *   ignore ALL forwarded headers and return the peer IP.
 * - If peer IP is trusted, walk X-Forwarded-For from rightmost hop to leftmost
 *   and return the rightmost untrusted valid IP hop.
 */
export function extractClientIp(req, trustedProxyIps) {
  const peer = normalizeIp(req.socket?.remoteAddress || '');
  if (!peer) return 'unknown';

  if (!trustedProxyIps || trustedProxyIps.size === 0 || !trustedProxyIps.has(peer)) {
    return peer;
  }

  const rawXff = req.headers?.['x-forwarded-for'];
  if (!rawXff) return peer;

  const headerValue = Array.isArray(rawXff) ? rawXff.join(',') : String(rawXff);
  const hops = headerValue.split(',').map((h) => normalizeIp(h));

  // Walk rightmost to leftmost; skip trusted proxies, return first untrusted valid IP.
  for (let i = hops.length - 1; i >= 0; i -= 1) {
    const hop = hops[i];
    if (!hop) {
      // Malformed hop in chain — do not trust anything to the left of it.
      return peer;
    }
    if (!trustedProxyIps.has(hop)) {
      return hop;
    }
  }

  return peer;
}
