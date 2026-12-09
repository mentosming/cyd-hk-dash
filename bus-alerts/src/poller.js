import { generateUuidV4 } from './crypto.js';
import { selectMatchingEta } from './eta.js';

async function runWithConcurrency(items, concurrency, worker) {
  let index = 0;
  const runners = Array.from({ length: Math.min(concurrency, items.length) }, async () => {
    while (index < items.length) {
      const current = items[index];
      index += 1;
      await worker(current);
    }
  });
  await Promise.all(runners);
}

export class AlertPoller {
  constructor({
    store,
    kmbClient,
    providers,
    config,
    now = () => Date.now(),
    logger = console,
  }) {
    this.store = store;
    this.kmbClient = kmbClient;
    this.providers = providers;
    this.config = config;
    this.now = now;
    this.logger = logger;

    this.timer = null;
    this.wakeTimer = null;
    this.running = false;
    this.tickInProgress = false;
  }

  start() {
    if (this.running) return;
    this.running = true;
    this.#scheduleNext(this.config.pollIntervalMs);
  }

  stop() {
    this.running = false;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    if (this.wakeTimer) {
      clearTimeout(this.wakeTimer);
      this.wakeTimer = null;
    }
  }

  /**
   * Wakes the poller so newly armed alerts already within lead time
   * are evaluated on the immediate next tick.
   */
  wake() {
    if (!this.running || this.wakeTimer) return;
    this.wakeTimer = setTimeout(() => {
      this.wakeTimer = null;
      this.#runBackgroundTick();
    }, 0);
  }

  #scheduleNext(delayMs) {
    if (!this.running) return;
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      this.timer = null;
      this.#runBackgroundTick();
    }, delayMs);
  }

  async #runBackgroundTick() {
    if (!this.running || this.tickInProgress) return;
    this.tickInProgress = true;
    try {
      await this.runTick();
    } catch (err) {
      this.logger.error?.(`[poller] tick error: ${err?.message || 'unknown'}`);
    } finally {
      this.tickInProgress = false;
      if (this.running) {
        this.#scheduleNext(this.config.pollIntervalMs);
      }
    }
  }

  /**
   * Executes one poll pass:
   * 1. Expires armed alerts past expires_at (never touches sending rows).
   * 2. Groups eligible armed alerts by stopId (up to maxStopsPerTick).
   * 3. Fetches /stop-eta/{stopId} ONCE per stop per tick.
   * 4. Atomically claims matching alerts (armed -> sending) and dispatches push.
   */
  async runTick() {
    const nowMs = this.now();
    this.store.expireArmedAlerts(nowMs);

    const eligible = this.store.listEligibleArmedAlerts(nowMs);
    if (eligible.length === 0) {
      return { stopsPolled: 0, matched: 0, sent: 0 };
    }

    const byStop = new Map();
    for (const alert of eligible) {
      let list = byStop.get(alert.stop_id);
      if (!list) {
        if (byStop.size >= this.config.maxStopsPerTick) continue;
        list = [];
        byStop.set(alert.stop_id, list);
      }
      list.push(alert);
    }

    const stopEntries = [...byStop.entries()];
    const stats = { stopsPolled: 0, matched: 0, sent: 0 };

    await runWithConcurrency(stopEntries, this.config.maxUpstreamConcurrency, async ([stopId, alerts]) => {
      let responseBody;
      try {
        responseBody = await this.kmbClient.getStopEta(stopId);
        stats.stopsPolled += 1;
        this.store.markStopPolled(stopId, this.now());
      } catch (err) {
        this.logger.warn?.(`[poller] KMB stop-eta failed for ${stopId}: ${err?.message || 'upstream_error'}`);
        return;
      }

      const evalNowMs = this.now();
      for (const alert of alerts) {
        const match = selectMatchingEta({ alert, responseBody, nowMs: evalNowMs });
        if (!match) continue;
        stats.matched += 1;

        const claimed = this.store.claimAlertForDelivery({
          installId: alert.installation_id,
          alertId: alert.id,
          deliveryEventId: generateUuidV4(),
          matchedEtaIso: match.etaIso,
          nowMs: this.now(),
        });

        if (!claimed) {
          // Another worker, cancellation, or expiry won the atomic claim.
          continue;
        }

        const delivered = await this.#deliverClaimedAlert(claimed, match);
        if (delivered) stats.sent += 1;
      }
    });

    return stats;
  }

  async #deliverClaimedAlert(claimed, match) {
    if (claimed.token_disabled === 1) {
      this.store.markAlertFailed(claimed.installation_id, claimed.id, 'token_invalid', this.now());
      return false;
    }

    const provider = this.providers[claimed.platform];
    if (!provider) {
      this.store.markAlertFailed(claimed.installation_id, claimed.id, 'unsupported_platform', this.now());
      return false;
    }

    let result;
    try {
      result = await provider.send({
        alert: claimed,
        token: claimed.token,
        etaMs: match.etaMs,
        nowMs: this.now(),
      });
    } catch {
      result = { status: 'ambiguous', reason: 'provider_exception' };
    }

    const doneNowMs = this.now();

    if (result.status === 'sent') {
      this.store.markAlertSent(claimed.installation_id, claimed.id, doneNowMs);
      return true;
    }

    if (result.status === 'token_invalid') {
      this.store.disableInstallationToken(claimed.installation_id, result.reason || 'token_invalid', doneNowMs);
      this.store.markAlertFailed(claimed.installation_id, claimed.id, 'token_invalid', doneNowMs);
      return false;
    }

    if (result.status === 'retryable') {
      const expDelay = this.config.retryBaseDelayMs * (2 ** Math.max(0, claimed.attempts - 1));
      const requestedDelay = typeof result.retryAfterMs === 'number' && result.retryAfterMs > 0
        ? result.retryAfterMs
        : expDelay;
      const delayMs = Math.min(this.config.retryMaxDelayMs, Math.max(this.config.retryBaseDelayMs, requestedDelay));
      const retryAtMs = doneNowMs + delayMs;

      if (
        claimed.attempts < this.config.maxDeliveryAttempts
        && retryAtMs < match.etaMs
        && retryAtMs < claimed.expires_at
      ) {
        this.store.scheduleAlertRetry(
          claimed.installation_id,
          claimed.id,
          retryAtMs,
          result.reason || 'temporary_rejection',
          doneNowMs,
        );
      } else {
        this.store.markAlertFailed(
          claimed.installation_id,
          claimed.id,
          'retry_window_exhausted',
          doneNowMs,
        );
      }
      return false;
    }

    if (result.status === 'ambiguous') {
      this.store.markAlertFailed(claimed.installation_id, claimed.id, 'delivery_unknown', doneNowMs);
      return false;
    }

    this.store.markAlertFailed(
      claimed.installation_id,
      claimed.id,
      result.reason || 'provider_error',
      doneNowMs,
    );
    return false;
  }
}
