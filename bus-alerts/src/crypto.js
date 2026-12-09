import crypto from 'node:crypto';

const UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const UUID_V4_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$/;
const BEARER_SECRET_RE = /^Bearer ([A-Za-z0-9_-]{43})$/;

export function normalizeUuid(value) {
  if (typeof value !== 'string' || !UUID_RE.test(value)) return null;
  return value.toLowerCase();
}

export function normalizeUuidV4(value) {
  if (typeof value !== 'string' || !UUID_V4_RE.test(value)) return null;
  return value.toLowerCase();
}

/**
 * Strictly parses Authorization: Bearer <43-char canonical base64url of 32 bytes>.
 * Rejects padding, non-base64url characters, wrong length, or non-canonical trailing bits.
 */
export function parseBearerSecret(authHeader) {
  if (typeof authHeader !== 'string') return null;
  const match = BEARER_SECRET_RE.exec(authHeader);
  if (!match) return null;

  const token = match[1];
  const bytes = Buffer.from(token, 'base64url');
  if (bytes.length !== 32) return null;
  if (bytes.toString('base64url') !== token) return null;

  const digestHex = crypto.createHash('sha256').update(bytes).digest('hex');
  return { token, bytes, digestHex };
}

export function timingSafeEqualHex(aHex, bHex) {
  if (typeof aHex !== 'string' || typeof bHex !== 'string') return false;
  if (aHex.length !== bHex.length || aHex.length % 2 !== 0) return false;
  const a = Buffer.from(aHex, 'hex');
  const b = Buffer.from(bHex, 'hex');
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

export function generateInstallationSecret() {
  return crypto.randomBytes(32).toString('base64url');
}

export function generateUuidV4() {
  return crypto.randomUUID();
}
