#pragma once
// WiFi provisioning + NTP + OTA (protocol v3, M3 phase 1).
//
// Radio time-division HARD RULE: TLS never coexists with NimBLE on the
// no-PSRAM CYD. The live Car-mode path (action 1/4) only does WiFi join + SNTP
// (UDP, no TLS) behind a heap guard, then turns WiFi fully off. OTA (action 2,
// CYD only until per-board S3 OTA releases exist) reboots into a net-mode boot
// where ble::begin() is never called.
#include <cstddef>
#include <cstdint>

#include "wifi_policy.h"

namespace wifiota {

// Early boot hook. Initializes WiFi/OTA synchronization and NVS. If an OTA is
// pending on a supported board (CYD), this takes over the boot: joins WiFi,
// draws the OTA screen, flashes, restarts — and NEVER returns. On unsupported
// targets (S3), clears any stale pending flag and reports kOtaFail.
// Call after display init, before datacache/ui/ble.
void begin();

// BLE host task / UI: parse + act on a WifiConfig write (already token-gated).
// Returns false on malformed payload or unsupported action (e.g. CYD Home mode
// or S3 OTA).
bool handleConfig(const uint8_t* data, size_t len);

// Unified mode toggle (used by on-board settings UI so ownership + BLE status
// stay identical to WifiConfig actions 5/6). Returns false if unsupported.
bool setHomeMode(bool on);

// Fill the 12-byte WifiStatus payload (thread-safe snapshot).
void fillStatus(uint8_t out[12]);

// WiFi network scan for the app's / on-board picker (serialized with Car-mode
// join, respects CYD RAM guard, and shuts temporary WiFi off without stopping
// S3 active Home WiFi). Returns false if refused (e.g. CYD heap low).
bool startScan();
size_t fillScan(uint8_t* out, size_t cap);

// True once per status change — the caller notifies WifiStatus and the flag
// clears. Drive from the main loop.
bool consumeDirty();

// Main-loop hook: delayed reboot for action 2 (lets the notify flush).
void tick();

// ---- Synchronized coordination hooks for net_data (S3 Home mode) ------------
// Lock ordering: always acquire radio lock BEFORE state lock if both are needed.
void lockRadio();
void unlockRadio();
bool hasStoredCreds();
bool readCreds(char* ssid, size_t ssidCap, char* pass, size_t passCap);
void syncInitialHomeMode(bool on);
void setHomeRadioActive(bool active);
bool shouldShutWifiOffOnHomeStop();
void reportHomeStatus(State st, int8_t rssi = 0, uint32_t ip = 0,
                      uint8_t failReason = kFailNone);
void markNtpSynced();
bool ntpSyncedThisBoot();

}  // namespace wifiota
