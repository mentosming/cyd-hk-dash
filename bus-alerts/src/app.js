import { loadConfig } from './config.js';
import { AlertStore } from './db.js';
import { createHttpServer } from './http.js';
import { KmbClient } from './kmb.js';
import { AlertPoller } from './poller.js';
import { ApnsProvider } from './providers/apns.js';
import { FcmProvider } from './providers/fcm.js';

export function createApp({
  config = loadConfig(),
  store = null,
  kmbClient = null,
  providers = null,
  now = () => Date.now(),
  logger = console,
  autoStartPoller = true,
} = {}) {
  const alertStore = store || new AlertStore(config.dbPath);
  const recoveredInFlight = alertStore.recoverInFlightOnStartup(now());

  const kmb = kmbClient || new KmbClient({
    baseUrl: config.kmbBaseUrl,
    timeoutMs: config.kmbTimeoutMs,
    maxResponseBytes: config.kmbMaxResponseBytes,
    routeStopCacheTtlMs: config.routeStopCacheTtlMs,
    stopCacheTtlMs: config.stopCacheTtlMs,
  });

  const resolvedProviders = providers || {
    ios: new ApnsProvider(config.apns, { appUrlScheme: config.appUrlScheme }),
    android: new FcmProvider(config.fcm, { appUrlScheme: config.appUrlScheme }),
  };

  const poller = new AlertPoller({
    store: alertStore,
    kmbClient: kmb,
    providers: resolvedProviders,
    config,
    now,
    logger,
  });

  const server = createHttpServer({
    config,
    store: alertStore,
    kmbClient: kmb,
    providers: resolvedProviders,
    poller,
    now,
    logger,
  });

  let listening = false;
  let startingPromise = null;
  let closingPromise = null;
  let closed = false;
  let storeClosed = false;

  async function closeProviders() {
    if (!resolvedProviders || typeof resolvedProviders !== 'object') return;
    const uniqueProviders = new Set(Object.values(resolvedProviders));
    await Promise.allSettled(
      [...uniqueProviders].map(async (provider) => {
        if (provider && typeof provider.close === 'function') {
          try {
            await provider.close();
          } catch (err) {
            logger.warn?.(`[app] provider close error: ${err?.message || 'unknown'}`);
          }
        }
      }),
    );
  }

  return {
    config,
    store: alertStore,
    kmbClient: kmb,
    providers: resolvedProviders,
    poller,
    server,
    recoveredInFlight,

    async start() {
      if (closed || closingPromise) {
        throw new Error('Cannot start app after close');
      }
      if (listening) {
        const addr = server.address();
        return {
          host: typeof addr === 'object' && addr ? addr.address : config.host,
          port: typeof addr === 'object' && addr ? addr.port : config.port,
        };
      }
      if (startingPromise) {
        return startingPromise;
      }

      startingPromise = (async () => {
        try {
          await new Promise((resolve, reject) => {
            const onError = (err) => {
              server.off('listening', onListening);
              reject(err);
            };
            const onListening = () => {
              server.off('error', onError);
              listening = true;
              resolve();
            };
            server.once('error', onError);
            server.once('listening', onListening);
            server.listen(config.port, config.host);
          });

          if (closed || closingPromise) {
            if (listening) {
              listening = false;
              await new Promise((resolve) => server.close(() => resolve()));
            }
            throw new Error('App closed during startup');
          }

          if (autoStartPoller) {
            poller.start();
          }
          const addr = server.address();
          return {
            host: typeof addr === 'object' && addr ? addr.address : config.host,
            port: typeof addr === 'object' && addr ? addr.port : config.port,
          };
        } finally {
          startingPromise = null;
        }
      })();

      return startingPromise;
    },

    async close() {
      if (closingPromise) {
        return closingPromise;
      }

      closingPromise = (async () => {
        closed = true;

        const pollerDrain = Promise.resolve(poller.stop());

        if (startingPromise) {
          await startingPromise.catch(() => {});
        }

        if (listening) {
          listening = false;
          await new Promise((resolve) => server.close(() => resolve()));
        }

        await pollerDrain.catch((err) => {
          logger.warn?.(`[app] poller drain error: ${err?.message || 'unknown'}`);
        });

        await closeProviders();

        if (!storeClosed) {
          storeClosed = true;
          try {
            alertStore.close();
          } catch (err) {
            logger.warn?.(`[app] store close error: ${err?.message || 'unknown'}`);
          }
        }
      })();

      return closingPromise;
    },
  };
}
