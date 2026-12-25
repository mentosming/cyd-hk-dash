#pragma once
// Canonical GATT characteristic registration order for CYD-DASH.
//
// COMPATIBILITY RULE:
// Legacy firmware (main @ 2c00b7e, protocol v2) registered the first 8
// characteristics in the exact order below (Journey .. Auth, then Command 0005,
// then Status 0006). Because boards persist a stable static-random BLE address
// in NVS (bleaddr/addr), preserving this exact prefix guarantees legacy clients
// with a cached ATT handle table keep hitting the exact same Command and Status
// handles after an upgrade.
//
// ALL protocol v3+ characteristics MUST be appended AFTER UUID_STATUS (index 7).
// Never insert or reorder above kLegacyGattCharCount; bump GATT_LAYOUT_VERSION
// whenever characteristics are added at the tail.
#include <cstddef>
#include <cstdint>

#include "../../include/app_config.h"

namespace ble {

constexpr uint8_t kGattLayoutVersion = 5;  // v5: restored 2c00b7e legacy prefix (Command/Status @ 6,7) + v3 tail

constexpr size_t kLegacyGattCharCount = 8;

constexpr const char* kGattCharOrder[] = {
    // ---- Legacy v2 prefix (exact 2c00b7e order — DO NOT REORDER OR INSERT) ----
    UUID_JOURNEY,     // 0: 0002 (WRITE | READ)
    UUID_TIMESYNC,    // 1: 0003 (WRITE)
    UUID_METERS,      // 2: 0004 (WRITE | READ)
    UUID_SLOTNAMES,   // 3: 0008 (WRITE)
    UUID_FUELPRICES,  // 4: 0009 (WRITE | READ)
    UUID_AUTH,        // 5: 000A (WRITE)
    UUID_COMMAND,     // 6: 0005 (NOTIFY | READ)
    UUID_STATUS,      // 7: 0006 (READ)
    // ---- Protocol v3+ tail (append-only) ----
    UUID_SCREENCFG,   // 8: 000B (WRITE | READ)
    UUID_WIDGETDATA,  // 9: 000C (WRITE | READ)
    UUID_CARDLABELS,  // 10: 000D (WRITE)
    UUID_WIFICONFIG,  // 11: 000E (WRITE)
    UUID_WIFISTATUS,  // 12: 000F (READ | NOTIFY)
    UUID_DISPLAYCFG,  // 13: 0010 (WRITE | READ)
    UUID_WIFISCAN,    // 14: 0011 (READ)
    UUID_CARDPARAMS,  // 15: 0012 (WRITE)
};

constexpr size_t kGattCharCount = sizeof(kGattCharOrder) / sizeof(kGattCharOrder[0]);

}  // namespace ble
