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

// Initialize synchronization primitives (safe to call multiple times; called
// early from wifiota::begin() and begin()).
void initSync();

// True on boards that support Home mode (S3 / PSRAM); false on CYD.
bool homeModeSupported();

// Boot hook (call after ble::begin): loads persisted home mode, syncs with
// wifiota ownership state, and starts the cooperative worker if home mode is
// on, WiFi credentials exist, and the board has PSRAM. No-op otherwise.
void begin();

// Turn home mode on/off (persisted on S3). Returns false if enabling is
// unsupported on this board (CYD). Cooperative: wakes the worker so it cleans
// up sockets/JSON before disconnecting — never uses cross-task vTaskDelete.
bool setHomeMode(bool on);
bool homeMode();

// Wake or start the cooperative Home worker when credentials are saved,
// changed, or forgotten, or when an NTP refresh is requested while in Home
// mode. Safe to call from any task (BLE host, LVGL main loop, etc.).
void notifyReconfigure(bool requestNtp = false);

// True while home mode is on AND the Home worker owns an active WiFi link —
// drives the header WiFi icon on the display.
bool wifiConnected();

}  // namespace netdata
