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
    poller,
    now,
    logger,
  });

  let listening = false;

  return {
    config,
    store: alertStore,
    kmbClient: kmb,
    providers: resolvedProviders,
    poller,
    server,
    recoveredInFlight,

    async start() {
      await new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(config.port, config.host, () => {
          server.off('error', reject);
          listening = true;
          resolve();
        });
      });
      if (autoStartPoller) {
        poller.start();
      }
      const addr = server.address();
      return {
        host: typeof addr === 'object' && addr ? addr.address : config.host,
        port: typeof addr === 'object' && addr ? addr.port : config.port,
      };
    },

    async close() {
      poller.stop();
      if (listening) {
        listening = false;
        await new Promise((resolve) => server.close(() => resolve()));
      }
      alertStore.close();
    },
  };
}
