export class FixedWindowRateLimiter {
  constructor({ maxRequests, windowMs, maxKeys = 10000 }) {
    this.maxRequests = maxRequests;
    this.windowMs = windowMs;
    this.maxKeys = maxKeys;
    this.buckets = new Map();
  }

  prune(nowMs) {
    for (const [key, entry] of this.buckets) {
      if (entry.resetAt <= nowMs) {
        this.buckets.delete(key);
      }
    }
    // Hard cap bound to prevent unbounded memory growth
    while (this.buckets.size > this.maxKeys) {
      const oldestKey = this.buckets.keys().next().value;
      this.buckets.delete(oldestKey);
    }
  }

  consume(key, nowMs = Date.now()) {
    let entry = this.buckets.get(key);
    if (!entry || entry.resetAt <= nowMs) {
      if (this.buckets.size >= this.maxKeys) {
        this.prune(nowMs);
      }
      entry = { count: 1, resetAt: nowMs + this.windowMs };
      this.buckets.set(key, entry);
      return {
        allowed: true,
        remaining: Math.max(0, this.maxRequests - 1),
        retryAfterSeconds: Math.ceil(this.windowMs / 1000),
      };
    }

    if (entry.count >= this.maxRequests) {
      return {
        allowed: false,
        remaining: 0,
        retryAfterSeconds: Math.max(1, Math.ceil((entry.resetAt - nowMs) / 1000)),
      };
    }

    entry.count += 1;
    return {
      allowed: true,
      remaining: Math.max(0, this.maxRequests - entry.count),
      retryAfterSeconds: Math.max(1, Math.ceil((entry.resetAt - nowMs) / 1000)),
    };
  }
}
