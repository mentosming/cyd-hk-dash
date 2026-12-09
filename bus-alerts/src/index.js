import { createApp } from './app.js';
import { loadConfig } from './config.js';

const config = loadConfig();
const app = createApp({ config });

const bound = await app.start();
console.log(
  `[bus-alerts] listening on http://${bound.host}:${bound.port} `
  + `(apns=${config.apns.env}, fcm=${config.fcm.env}, recoveredInFlight=${app.recoveredInFlight})`,
);

let shuttingDown = false;
async function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(`[bus-alerts] received ${signal}, shutting down...`);
  try {
    await app.close();
    process.exit(0);
  } catch (err) {
    console.error(`[bus-alerts] shutdown error: ${err?.message || 'unknown'}`);
    process.exit(1);
  }
}

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));
