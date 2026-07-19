#pragma once
// WiFi provisioning + NTP + OTA (protocol v3, M3 phase 1).
//
// Radio time-division HARD RULE: TLS never coexists with NimBLE (no-PSRAM
// board). The live path (action 1/4) only does WiFi join + SNTP (UDP, no
// TLS) behind a heap guard, then turns WiFi fully off. OTA (action 2)
// reboots into a net-mode boot where ble::begin() is never called.
#include <cstddef>
#include <cstdint>

namespace wifiota {

// WifiStatus states (docs/ble-protocol.md §WifiStatus)
enum State : uint8_t {
  kUnconfigured = 0,
  kStored = 1,
  kJoining = 2,
  kJoined = 3,
  kAuthFail = 4,
  kApNotFound = 5,
  kIpFail = 6,
  kNtpDone = 7,       // live join finished, WiFi already off
  kRebootForOta = 8,
  kOtaOk = 10,        // last boot ran an OTA and succeeded / already latest
  kOtaFail = 11,
  kHeapLow = 12,      // live join refused, use the reboot path
};

// Early boot hook. If an OTA is pending (action 2 armed before reboot) this
// takes over the boot: joins WiFi, draws the OTA screen, flashes, restarts —
// and NEVER returns. Otherwise returns immediately for the normal BLE boot.
// Call after display init, before datacache/ui/ble.
void begin();

// BLE host task: parse + act on a WifiConfig write (already token-gated).
// Returns false on malformed payload.
bool handleConfig(const uint8_t* data, size_t len);

// Fill the 12-byte WifiStatus payload.
void fillStatus(uint8_t out[12]);

// WiFi network scan for the app's picker. startScan() kicks off an async scan
// (WifiConfig action 7); fillScan() encodes the current result for the
// UUID_WIFISCAN read: [ver, ready(0/1), count, then per SSID: len + UTF-8].
void startScan();
size_t fillScan(uint8_t* out, size_t cap);

// True once per status change — the caller notifies WifiStatus and the flag
// clears. Drive from the main loop.
bool consumeDirty();

// Main-loop hook: delayed reboot for action 2 (lets the notify flush).
void tick();

}  // namespace wifiota
