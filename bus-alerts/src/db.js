import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { timingSafeEqualHex } from './crypto.js';

export function formatAlertDto(row) {
  return {
    id: row.id,
    state: row.state,
    expiresAt: new Date(row.expires_at).toISOString(),
    stopId: row.stop_id,
    route: row.route,
    direction: row.direction,
    serviceType: row.service_type,
    stopSequence: row.stop_sequence,
    leadMinutes: row.lead_minutes,
    stopName: row.stop_name,
    ...(row.notify_from != null
      ? {
          notifyFrom: new Date(row.notify_from).toISOString(),
          notifyUntil: new Date(row.expires_at).toISOString(),
        }
      : {}),
    ...(row.matched_eta_at ? { etaAt: row.matched_eta_at } : {}),
    ...(row.failure_reason ? { failureReason: row.failure_reason } : {}),
  };
}

export class AlertStore {
  constructor(dbPath) {
    this.dbPath = dbPath;
    if (dbPath !== ':memory:') {
      fs.mkdirSync(path.dirname(path.resolve(dbPath)), { recursive: true });
    }
    this.db = new DatabaseSync(dbPath);
    this.db.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA synchronous = FULL;
      PRAGMA foreign_keys = ON;
      PRAGMA busy_timeout = 5000;
    `);
    this.#migrate();
  }

  #migrate() {
    // BEGIN IMMEDIATE serializes concurrent startups. PRAGMA table_info then
    // decides whether the additive column is still missing, so a second process
    // does not issue a duplicate ALTER after the first commits.
    this.#inTransaction(() => {
      this.#migrateSchema();
    });
  }

  #migrateSchema() {
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS installations (
        id TEXT PRIMARY KEY,
        secret_digest TEXT NOT NULL,
        platform TEXT NOT NULL CHECK(platform IN ('ios', 'android')),
        token TEXT NOT NULL,
        token_disabled INTEGER NOT NULL DEFAULT 0,
        token_disabled_reason TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS alerts (
        id TEXT NOT NULL,
        installation_id TEXT NOT NULL REFERENCES installations(id),
        stop_id TEXT NOT NULL,
        route TEXT NOT NULL,
        direction TEXT NOT NULL CHECK(direction IN ('O', 'I')),
        service_type INTEGER NOT NULL,
        requested_stop_sequence INTEGER,
        stop_sequence INTEGER NOT NULL,
        stop_name TEXT NOT NULL,
        lead_minutes INTEGER NOT NULL CHECK(lead_minutes IN (3, 5, 10)),
        notify_from INTEGER,
        state TEXT NOT NULL CHECK(state IN ('armed', 'sending', 'sent', 'cancelled', 'expired', 'failed')),
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        last_polled_at INTEGER,
        next_retry_at INTEGER,
        attempts INTEGER NOT NULL DEFAULT 0,
        delivery_event_id TEXT,
        matched_eta_at TEXT,
        sent_at INTEGER,
        cancelled_at INTEGER,
        failure_reason TEXT,
        PRIMARY KEY (installation_id, id)
      );

      CREATE INDEX IF NOT EXISTS idx_alerts_state_expires
        ON alerts(state, expires_at);

      CREATE INDEX IF NOT EXISTS idx_alerts_active_stop
        ON alerts(state, stop_id, next_retry_at);

      CREATE INDEX IF NOT EXISTS idx_alerts_state_updated
        ON alerts(state, updated_at);

      CREATE INDEX IF NOT EXISTS idx_installations_updated
        ON installations(updated_at);
    `);

    const alertCols = this.db.prepare('PRAGMA table_info(alerts)').all();
    if (alertCols.length > 0 && !alertCols.some((col) => col.name === 'notify_from')) {
      this.db.exec('ALTER TABLE alerts ADD COLUMN notify_from INTEGER');
    }
  }

  #inTransaction(fn) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const result = fn();
      this.db.exec('COMMIT');
      return result;
    } catch (err) {
      try {
        this.db.exec('ROLLBACK');
      } catch {
        // Ignore rollback error if transaction already aborted
      }
      throw err;
    }
  }

  close() {
    this.db.close();
  }

  /**
   * On process restart, any alert left in 'sending' has unknown delivery outcome
   * and must transition to 'failed' without resending.
   */
  recoverInFlightOnStartup(nowMs = Date.now()) {
    const stmt = this.db.prepare(`
      UPDATE alerts
      SET state = 'failed',
          failure_reason = 'delivery_unknown_restart',
          updated_at = ?
      WHERE state = 'sending'
    `);
    const res = stmt.run(nowMs);
    return Number(res.changes);
  }

  getInstallation(installId) {
    return this.db.prepare('SELECT * FROM installations WHERE id = ?').get(installId) || null;
  }

  upsertInstallation({ installId, secretDigest, platform, token, nowMs, maxInstallations }) {
    return this.#inTransaction(() => {
      const existing = this.db.prepare('SELECT * FROM installations WHERE id = ?').get(installId);
      if (existing) {
        if (!timingSafeEqualHex(existing.secret_digest, secretDigest)) {
          return { status: 'unauthorized' };
        }
        if (existing.platform !== platform) {
          return { status: 'platform_mismatch' };
        }
        this.db.prepare(`
          UPDATE installations
          SET token = ?,
              token_disabled = 0,
              token_disabled_reason = NULL,
              updated_at = ?
          WHERE id = ?
        `).run(token, nowMs, installId);
        const updated = this.db.prepare('SELECT * FROM installations WHERE id = ?').get(installId);
        return { status: 'updated', installation: updated };
      }

      const countRow = this.db.prepare('SELECT COUNT(*) AS cnt FROM installations').get();
      if (Number(countRow.cnt) >= maxInstallations) {
        return { status: 'capacity_exceeded' };
      }

      this.db.prepare(`
        INSERT INTO installations (id, secret_digest, platform, token, token_disabled, created_at, updated_at)
        VALUES (?, ?, ?, ?, 0, ?, ?)
      `).run(installId, secretDigest, platform, token, nowMs, nowMs);

      const created = this.db.prepare('SELECT * FROM installations WHERE id = ?').get(installId);
      return { status: 'created', installation: created };
    });
  }

  disableInstallationToken(installId, expectedToken, reason, nowMs = Date.now()) {
    const res = this.db.prepare(`
      UPDATE installations
      SET token_disabled = 1,
          token_disabled_reason = ?,
          updated_at = ?
      WHERE id = ? AND token = ?
    `).run(reason, nowMs, installId, expectedToken);
    return Number(res.changes) === 1;
  }

  getAlert(installId, alertId) {
    return this.db.prepare(
      'SELECT * FROM alerts WHERE installation_id = ? AND id = ?',
    ).get(installId, alertId) || null;
  }

  static matchesRequestTuple(existing, reqTuple) {
    return (
      existing.stop_id === reqTuple.stopId
      && existing.route === reqTuple.route
      && existing.direction === reqTuple.direction
      && existing.service_type === reqTuple.serviceType
      && (existing.requested_stop_sequence ?? null) === (reqTuple.requestedStopSequence ?? null)
      && existing.lead_minutes === reqTuple.leadMinutes
      && (existing.notify_from ?? null) === (reqTuple.notifyFromMs ?? null)
      && (
        (reqTuple.notifyFromMs ?? null) === null
        || existing.expires_at === reqTuple.notifyUntilMs
      )
    );
  }

  countActiveAlertsForInstallation(installId) {
    const row = this.db.prepare(`
      SELECT COUNT(*) AS cnt
      FROM alerts
      WHERE installation_id = ? AND state IN ('armed', 'sending')
    `).get(installId);
    return Number(row.cnt);
  }

  countGlobalActiveAlerts() {
    const row = this.db.prepare(`
      SELECT COUNT(*) AS cnt
      FROM alerts
      WHERE state IN ('armed', 'sending')
    `).get();
    return Number(row.cnt);
  }

  countDistinctActiveStops() {
    const row = this.db.prepare(`
      SELECT COUNT(DISTINCT stop_id) AS cnt
      FROM alerts
      WHERE state IN ('armed', 'sending')
    `).get();
    return Number(row.cnt);
  }

  hasActiveAlertForStop(stopId) {
    const row = this.db.prepare(`
      SELECT 1 AS found
      FROM alerts
      WHERE state IN ('armed', 'sending') AND stop_id = ?
      LIMIT 1
    `).get(stopId);
    return Boolean(row);
  }

  createAlertTransactional({
    installId,
    alertId,
    stopId,
    route,
    direction,
    serviceType,
    requestedStopSequence,
    stopSequence,
    stopName,
    leadMinutes,
    notifyFromMs = null,
    nowMs,
    expiresAtMs,
    maxActivePerInstall,
    maxGlobalActive,
    maxDistinctArmedStops = null,
  }) {
    return this.#inTransaction(() => {
      const existing = this.db.prepare(
        'SELECT * FROM alerts WHERE installation_id = ? AND id = ?',
      ).get(installId, alertId);

      if (existing) {
        const sameBody = AlertStore.matchesRequestTuple(existing, {
          stopId,
          route,
          direction,
          serviceType,
          requestedStopSequence,
          leadMinutes,
          notifyFromMs,
          notifyUntilMs: expiresAtMs,
        });
        if (sameBody) {
          return { status: 'replay', alert: existing };
        }
        return { status: 'conflict', alert: existing };
      }

      if (notifyFromMs != null && expiresAtMs <= nowMs) {
        return { status: 'window_closed' };
      }

      this.expireArmedAlerts(nowMs);

      const installActive = this.countActiveAlertsForInstallation(installId);
      if (installActive >= maxActivePerInstall) {
        return { status: 'max_active_alerts' };
      }

      const globalActive = this.countGlobalActiveAlerts();
      if (globalActive >= maxGlobalActive) {
        return { status: 'capacity_exceeded' };
      }

      if (
        typeof maxDistinctArmedStops === 'number'
        && !this.hasActiveAlertForStop(stopId)
        && this.countDistinctActiveStops() >= maxDistinctArmedStops
      ) {
        return { status: 'capacity_exceeded' };
      }

      this.db.prepare(`
        INSERT INTO alerts (
          id, installation_id, stop_id, route, direction, service_type,
          requested_stop_sequence, stop_sequence, stop_name, lead_minutes, notify_from,
          state, created_at, expires_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'armed', ?, ?, ?)
      `).run(
        alertId,
        installId,
        stopId,
        route,
        direction,
        serviceType,
        requestedStopSequence,
        stopSequence,
        stopName,
        leadMinutes,
        notifyFromMs,
        nowMs,
        expiresAtMs,
        nowMs,
      );

      this.db.prepare(`
        UPDATE installations
        SET updated_at = ?
        WHERE id = ?
      `).run(nowMs, installId);

      const created = this.db.prepare(
        'SELECT * FROM alerts WHERE installation_id = ? AND id = ?',
      ).get(installId, alertId);
      return { status: 'created', alert: created };
    });
  }

  cancelAlert(installId, alertId, nowMs = Date.now()) {
    return this.#inTransaction(() => {
      const existing = this.db.prepare(
        'SELECT * FROM alerts WHERE installation_id = ? AND id = ?',
      ).get(installId, alertId);

      if (!existing) {
        return { status: 'not_found' };
      }
      if (existing.state === 'cancelled') {
        return { status: 'already_cancelled', alert: existing };
      }
      if (existing.state === 'sending') {
        return { status: 'in_flight', alert: existing };
      }
      if (existing.state !== 'armed') {
        return { status: 'terminal', alert: existing };
      }

      this.db.prepare(`
        UPDATE alerts
        SET state = 'cancelled',
            cancelled_at = ?,
            updated_at = ?
        WHERE installation_id = ? AND id = ? AND state = 'armed'
      `).run(nowMs, nowMs, installId, alertId);

      this.db.prepare(`
        UPDATE installations
        SET updated_at = ?
        WHERE id = ?
      `).run(nowMs, installId);

      const updated = this.db.prepare(
        'SELECT * FROM alerts WHERE installation_id = ? AND id = ?',
      ).get(installId, alertId);
      return { status: 'cancelled', alert: updated };
    });
  }

  /**
   * Expires ONLY 'armed' alerts whose expires_at <= nowMs.
   * Never wipes 'sending' rows mid-network.
   */
  expireArmedAlerts(nowMs = Date.now()) {
    const res = this.db.prepare(`
      UPDATE alerts
      SET state = 'expired',
          updated_at = ?
      WHERE state = 'armed' AND expires_at <= ?
    `).run(nowMs, nowMs);
    return Number(res.changes);
  }

  /**
   * Prunes old terminal alerts and stale inactive abandoned installations
   * in bounded SQL batches. Never removes 'armed' or 'sending' rows, and
   * never removes installations that still have any remaining alert rows.
   */
  pruneExpiredRetention({
    nowMs = Date.now(),
    terminalAlertRetentionMs = 7 * 24 * 60 * 60 * 1000,
    inactiveInstallationRetentionMs = 90 * 24 * 60 * 60 * 1000,
    batchSize = 200,
  } = {}) {
    return this.#inTransaction(() => {
      const alertCutoffMs = nowMs - terminalAlertRetentionMs;
      const installCutoffMs = nowMs - inactiveInstallationRetentionMs;

      const alertsRes = this.db.prepare(`
        DELETE FROM alerts
        WHERE rowid IN (
          SELECT rowid
          FROM alerts
          WHERE state IN ('sent', 'cancelled', 'expired', 'failed')
            AND updated_at <= ?
          ORDER BY updated_at ASC
          LIMIT ?
        )
      `).run(alertCutoffMs, batchSize);

      const installsRes = this.db.prepare(`
        DELETE FROM installations
        WHERE id IN (
          SELECT i.id
          FROM installations i
          WHERE i.updated_at <= ?
            AND NOT EXISTS (
              SELECT 1
              FROM alerts a
              WHERE a.installation_id = i.id
            )
          ORDER BY i.updated_at ASC
          LIMIT ?
        )
      `).run(installCutoffMs, batchSize);

      return {
        prunedAlerts: Number(alertsRes.changes),
        prunedInstallations: Number(installsRes.changes),
      };
    });
  }

  listEligibleArmedAlerts(nowMs = Date.now()) {
    return this.db.prepare(`
      SELECT a.*, i.platform, i.token, i.token_disabled
      FROM alerts a
      JOIN installations i ON i.id = a.installation_id
      WHERE a.state = 'armed'
        AND a.expires_at > ?
        AND (a.notify_from IS NULL OR a.notify_from <= ?)
        AND (a.next_retry_at IS NULL OR a.next_retry_at <= ?)
      ORDER BY COALESCE(a.last_polled_at, 0) ASC, a.created_at ASC
    `).all(nowMs, nowMs, nowMs);
  }

  markStopPolled(stopId, nowMs = Date.now()) {
    this.db.prepare(`
      UPDATE alerts
      SET last_polled_at = ?
      WHERE stop_id = ? AND state = 'armed'
    `).run(nowMs, stopId);
  }

  /**
   * Atomically transitions armed -> sending before network handoff.
   * Preserves delivery_event_id across retries via COALESCE.
   */
  claimAlertForDelivery({ installId, alertId, deliveryEventId, matchedEtaIso, nowMs = Date.now() }) {
    return this.#inTransaction(() => {
      const res = this.db.prepare(`
        UPDATE alerts
        SET state = 'sending',
            delivery_event_id = COALESCE(delivery_event_id, ?),
            matched_eta_at = ?,
            attempts = attempts + 1,
            next_retry_at = NULL,
            updated_at = ?
        WHERE installation_id = ?
          AND id = ?
          AND state = 'armed'
          AND expires_at > ?
          AND (notify_from IS NULL OR notify_from <= ?)
          AND (next_retry_at IS NULL OR next_retry_at <= ?)
      `).run(deliveryEventId, matchedEtaIso, nowMs, installId, alertId, nowMs, nowMs, nowMs);

      if (Number(res.changes) !== 1) {
        return null;
      }

      return this.db.prepare(`
        SELECT a.*, i.platform, i.token, i.token_disabled
        FROM alerts a
        JOIN installations i ON i.id = a.installation_id
        WHERE a.installation_id = ? AND a.id = ?
      `).get(installId, alertId);
    });
  }

  markAlertSent(installId, alertId, nowMs = Date.now()) {
    const res = this.db.prepare(`
      UPDATE alerts
      SET state = 'sent',
          sent_at = ?,
          failure_reason = NULL,
          updated_at = ?
      WHERE installation_id = ? AND id = ? AND state = 'sending'
    `).run(nowMs, nowMs, installId, alertId);
    return Number(res.changes) === 1;
  }

  scheduleAlertRetry(installId, alertId, nextRetryAtMs, reason, nowMs = Date.now()) {
    const res = this.db.prepare(`
      UPDATE alerts
      SET state = 'armed',
          next_retry_at = ?,
          failure_reason = ?,
          updated_at = ?
      WHERE installation_id = ? AND id = ? AND state = 'sending'
        AND ? < expires_at
        AND (notify_from IS NULL OR ? >= notify_from)
    `).run(nextRetryAtMs, reason, nowMs, installId, alertId, nextRetryAtMs, nextRetryAtMs);
    return Number(res.changes) === 1;
  }

  markAlertFailed(installId, alertId, reason, nowMs = Date.now()) {
    const res = this.db.prepare(`
      UPDATE alerts
      SET state = 'failed',
          failure_reason = ?,
          next_retry_at = NULL,
          updated_at = ?
      WHERE installation_id = ? AND id = ? AND state = 'sending'
    `).run(reason, nowMs, installId, alertId);
    return Number(res.changes) === 1;
  }

  /**
   * Releases a claimed alert back to 'armed' (or 'expired' if past expires_at)
   * when pre-send revalidation determines the ETA is no longer eligible before
   * any provider network call is made.
   */
  releaseClaimedAlertToArmed(installId, alertId, nowMs = Date.now()) {
    const res = this.db.prepare(`
      UPDATE alerts
      SET state = CASE WHEN expires_at <= ? THEN 'expired' ELSE 'armed' END,
          attempts = CASE WHEN attempts > 0 THEN attempts - 1 ELSE 0 END,
          updated_at = ?
      WHERE installation_id = ? AND id = ? AND state = 'sending'
    `).run(nowMs, nowMs, installId, alertId);
    return Number(res.changes) === 1;
  }
}
