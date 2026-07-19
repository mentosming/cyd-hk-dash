#pragma once
// Home-mode autonomous data fetch (S3 / PSRAM only).
//
// In 家用 (home) mode the board keeps WiFi up and fetches HK open-data itself
// over HTTPS, writing the results into the SAME WidgetStore that the phone's
// BLE pushes use — so the display code is unchanged and the phone can still
// control the board over BLE at the same time. TLS + NimBLE coexistence relies
// on the S3's PSRAM (hence BOARD_HAS_PSRAM); the no-PSRAM CYD stays phone-only.
#include <cstdint>

namespace netdata {

// Boot hook (call after ble::begin): starts the fetch task if home mode is on,
// WiFi credentials exist, and the board has PSRAM. No-op otherwise.
void begin();

// Turn home mode on/off (persisted). Called from the WifiConfig BLE handler
// (actions 5/6). Enabling starts the fetch task; disabling stops WiFi.
void setHomeMode(bool on);
bool homeMode();

// True while home mode is on AND the board is joined to WiFi — drives the
// header WiFi icon on the display.
bool wifiConnected();

}  // namespace netdata
