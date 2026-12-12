#include "gatt_server.h"

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <Preferences.h>
#include <esp_random.h>

// NimBLE GATT service (0x1801) — its header isn't on the include path, but
// the symbol is compiled into NimBLE-Arduino.
extern "C" void ble_svc_gatt_changed(uint16_t start_handle, uint16_t end_handle);

#include "../../include/app_config.h"
#include "../model/app_state.h"
#include "../model/auth_token.h"
#include "../model/data_cache.h"
#include "../model/hk_clock.h"
#include "../net/wifi_ota.h"
#include "../ui/ui.h"
#include "gatt_layout.h"
#include "protocol.h"

namespace ble {
namespace {

// Bump kGattLayoutVersion in gatt_layout.h whenever the GATT table changes so
// the board fires Service Changed (0x2A05) on connect and clients with a stale
// attribute-handle cache re-discover.
constexpr uint8_t GATT_LAYOUT_VERSION = kGattLayoutVersion;

NimBLEServer* g_server = nullptr;
NimBLECharacteristic* g_chrCommand = nullptr;
NimBLECharacteristic* g_chrStatus = nullptr;
NimBLECharacteristic* g_chrWifiStatus = nullptr;
volatile bool g_connected = false;
volatile bool g_subscribed = false;
volatile bool g_authorized = false;
// True while a GATT-layout change has not yet been acknowledged by a client
// connect in this boot (or across reboots before any client connects). We defer
// persisting GATT_LAYOUT_VERSION to NVS until at least one connect fires
// Service Changed, so an intermediate power-cycle doesn't swallow invalidation.
bool g_gattLayoutChanged = false;
volatile bool g_gattLayoutPersistPending = false;
volatile uint16_t g_connHandle = 0;
volatile bool g_kickedThisConn = false;
volatile uint32_t g_subscribedAtMs = 0;
volatile bool g_needPairSent = false;
uint32_t g_lastJourneyTickMs = 0;
// Liveness for the self-heal watchdog: any authorised write (the app writes
// TimeSync every journey tick) proves the phone isn't wedged, even when the
// journey payload is unchanged and deduped app-side.
volatile uint32_t g_lastAuthedWriteMs = 0;

// App-layer authorization gate. With APP_TOKEN_REQUIRED, data writes are
// ignored until the phone presents the correct token on the Auth char.
inline bool writeAllowed() { return !APP_TOKEN_REQUIRED || g_authorized; }

// Decoded payloads are staged here (BLE host task) then pushed into appstate.
proto::Journey g_stagedJourney;
proto::Meters g_stagedMeters;
proto::SlotNames g_stagedSlotNames;
proto::FuelPrices g_stagedFuel;
proto::ScreenConfig g_stagedScreenCfg;
proto::WidgetBatch g_stagedBatch;
proto::CardLabels g_stagedLabels;

void applyJourney(AppState& s) {
  // Remember the previous capture's minutes per slot for the trend arrows
  if (s.journeyReceivedMs != 0 && s.journey.capture_epoch != g_stagedJourney.capture_epoch) {
    for (uint8_t i = 0; i < s.journey.count; i++) {
      s.prevMinutes[s.journey.entries[i].slot] = s.journey.entries[i].minutes;
    }
  }
  s.journey = g_stagedJourney;
  s.journeyReceivedMs = millis() | 1;
  s.journeyDirty = true;
}

void applyMeters(AppState& s) {
  s.meters = g_stagedMeters;
  s.metersReceivedMs = millis() | 1;
  s.metersPending = false;
  s.metersDirty = true;
}

void applyFuel(AppState& s) {
  s.fuel = g_stagedFuel;
  s.fuelReceivedMs = millis() | 1;
  s.fuelDirty = true;
}

void applySlotNames(AppState& s) {
  for (uint8_t i = 0; i < g_stagedSlotNames.count; i++) {
    const proto::SlotName& n = g_stagedSlotNames.names[i];
    strncpy(s.slotNames[n.slot], n.name, proto::kSlotNameMax);
    s.slotNames[n.slot][proto::kSlotNameMax] = '\0';
  }
  s.slotNamesDirty = true;
}

void applyScreenCfg(AppState& s) {
  s.screenCfg = g_stagedScreenCfg;
  s.screenCfgValid = true;
  s.screenCfgDirty = true;
}

void applyWidgetBatch(AppState& s) {
  uint32_t now = millis();
  for (uint8_t i = 0; i < g_stagedBatch.count; i++) {
    const proto::WidgetRecord& r = g_stagedBatch.recs[i];
    if (!s.widgets.upsertData(r.type, r.inst, r.payload, r.len, now)) {
      log_w("WidgetStore full — dropped record type=0x%02X inst=%u", r.type, r.inst);
    }
  }
  s.widgetsDirty = true;
}

void applyCardLabels(AppState& s) {
  for (uint8_t i = 0; i < g_stagedLabels.count; i++) {
    const proto::CardLabel& e = g_stagedLabels.entries[i];
    if (!s.widgets.upsertLabel(e.type, e.inst, e.label)) {
      log_w("WidgetStore full — dropped label type=0x%02X inst=%u", e.type, e.inst);
    }
  }
  s.widgetsDirty = true;
}

proto::CardParams g_stagedParams;
void applyCardParams(AppState& s) {
  for (uint8_t i = 0; i < g_stagedParams.count; i++) {
    const proto::CardParam& e = g_stagedParams.entries[i];
    s.widgets.upsertParams(e.type, e.inst, e.params);
  }
  s.widgetsDirty = true;
}

void applyLink(AppState& s) {
  s.connected = g_connected;
  s.subscribed = g_subscribed;
  s.authorized = g_authorized;
  s.linkDirty = true;
}

void setPasskeyShown(AppState& s) { s.showPasskey = BLE_PASSKEY; }
void clearPasskeyShown(AppState& s) { s.showPasskey = 0; }

class ServerCB : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer*, NimBLEConnInfo& info) override {
    g_connected = true;
    g_connHandle = info.getConnHandle();
    g_kickedThisConn = false;
    g_authorized = false;
    g_needPairSent = false;
    appstate::with(applyLink);
    // If the GATT table changed since the last client saw it, fire Service
    // Changed so any client holding a stale handle cache re-discovers.
    if (g_gattLayoutChanged) {
      ble_svc_gatt_changed(0x0001, 0xFFFF);
      g_gattLayoutPersistPending = true;
    }
    log_i("BLE connected");
  }
  void onDisconnect(NimBLEServer*, NimBLEConnInfo&, int reason) override {
    g_connected = false;
    g_subscribed = false;
    g_authorized = false;
    appstate::with(applyLink);
    appstate::with(clearPasskeyShown);
    log_i("BLE disconnected (reason %d), re-advertising", reason);
    NimBLEDevice::startAdvertising();
  }
#if BLE_REQUIRE_BONDING
  uint32_t onPassKeyDisplay() override {
    appstate::with(setPasskeyShown);
    log_i("Pairing: displaying passkey");
    return BLE_PASSKEY;
  }
  void onAuthenticationComplete(NimBLEConnInfo& info) override {
    appstate::with(clearPasskeyShown);
    log_i("Pairing complete: encrypted=%d bonded=%d", info.isEncrypted(), info.isBonded());
  }
#endif
};

void markAuthorized(AppState& s) {
  s.authorized = true;
  s.linkDirty = true;
}

class AuthCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    NimBLEAttValue v = chr->getValue();
    if (authtoken::matches(v.data(), v.length())) {
      g_authorized = true;
      appstate::with(markAuthorized);
      log_i("Auth OK — writes authorised");
    } else {
      g_authorized = false;
      log_w("Auth token mismatch (%d bytes)", v.length());
    }
  }
};

class JourneyCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeJourney(v.data(), v.length(), g_stagedJourney)) {
      appstate::with(applyJourney);
      log_i("Journey write OK: %d slots", g_stagedJourney.count);
    } else {
      log_w("Bad journey payload (%d bytes)", v.length());
    }
  }
};

class TimeSyncCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    g_lastAuthedWriteMs = millis() | 1;  // heartbeat: app answered a journey tick
    NimBLEAttValue v = chr->getValue();
    proto::TimeSync ts;
    if (proto::decodeTimeSync(v.data(), v.length(), ts)) {
      hkclock::onTimeSync(ts.epoch_utc, ts.tz_min, ts.flags);
      log_i("TimeSync write OK: epoch %u flags %u", (unsigned)ts.epoch_utc, ts.flags);
    } else {
      log_w("Bad timesync payload (%d bytes)", v.length());
    }
  }
};

class MetersCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeMeters(v.data(), v.length(), g_stagedMeters)) {
      appstate::with(applyMeters);
      datacache::saveMetersNow();
      log_i("Meters write OK: status=%d groups=%d", g_stagedMeters.status,
            g_stagedMeters.count);
    } else {
      log_w("Bad meters payload (%d bytes)", v.length());
    }
  }
};

class SlotNamesCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeSlotNames(v.data(), v.length(), g_stagedSlotNames)) {
      appstate::with(applySlotNames);
      datacache::saveSlotNames();
      log_i("SlotNames write OK: %d names", g_stagedSlotNames.count);
    } else {
      log_w("Bad slotnames payload (%d bytes)", v.length());
    }
  }
};

class FuelPricesCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeFuelPrices(v.data(), v.length(), g_stagedFuel)) {
      appstate::with(applyFuel);
      datacache::saveFuelNow();
      log_i("FuelPrices write OK");
    } else {
      log_w("Bad fuelprices payload (%d bytes)", v.length());
    }
  }
};

class ScreenConfigCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeScreenConfig(v.data(), v.length(), g_stagedScreenCfg)) {
      appstate::with(applyScreenCfg);
      datacache::saveScreenCfgNow();
      // Refresh the READ value so the app can recover the structure later.
      uint8_t buf[2 + 7 * proto::kMaxPages];
      chr->setValue(buf, proto::encodeScreenConfig(buf, g_stagedScreenCfg));
      log_i("ScreenConfig write OK: %d pages", g_stagedScreenCfg.count);
    } else {
      log_w("Bad screenconfig payload (%d bytes)", v.length());
    }
  }
};

class WidgetDataCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeWidgetBatch(v.data(), v.length(), g_stagedBatch)) {
      appstate::with(applyWidgetBatch);
      log_i("WidgetData write OK: %d records", g_stagedBatch.count);
    } else {
      log_w("Bad widgetdata payload (%d bytes)", v.length());
    }
  }
};

class CardLabelsCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeCardLabels(v.data(), v.length(), g_stagedLabels)) {
      appstate::with(applyCardLabels);
      datacache::saveWidgetsNow();
      log_i("CardLabels write OK: %d labels", g_stagedLabels.count);
    } else {
      log_w("Bad cardlabels payload (%d bytes)", v.length());
    }
  }
};

class CardParamsCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (proto::decodeCardParams(v.data(), v.length(), g_stagedParams)) {
      appstate::with(applyCardParams);
      datacache::saveWidgetsNow();  // params persist so home mode fetches after reboot
      log_i("CardParams write OK: %d entries", g_stagedParams.count);
    } else {
      log_w("Bad cardparams payload (%d bytes)", v.length());
    }
  }
};

class WifiConfigCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (wifiota::handleConfig(v.data(), v.length())) {
      log_i("WifiConfig write OK (action %u)", v.length() > 1 ? v.data()[1] : 0);
    } else {
      log_w("Bad wificonfig payload (%d bytes)", v.length());
    }
  }
};

// DisplayConfig (char 0010): [ver=3, orientation]. The UI task picks up the
// staged value via the orientationDirty flag and rotates/rebuilds there.
uint8_t g_stagedOrient = 0;
void applyOrient(AppState& s) {
  s.orientationReq = g_stagedOrient;
  s.orientationDirty = true;
}
class DisplayConfigCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    if (!writeAllowed()) return;
    NimBLEAttValue v = chr->getValue();
    if (v.length() >= 2 && v.data()[0] == proto::kVerV3 && v.data()[1] <= 3) {
      g_stagedOrient = v.data()[1];
      appstate::with(applyOrient);
      uint8_t echo[2] = {proto::kVerV3, g_stagedOrient};
      chr->setValue(echo, 2);
      log_i("DisplayConfig orient=%u", g_stagedOrient);
    } else {
      log_w("Bad displaycfg payload (%d bytes)", v.length());
    }
  }
};

class WifiScanCB : public NimBLECharacteristicCallbacks {
  void onRead(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    uint8_t buf[180];
    size_t n = wifiota::fillScan(buf, sizeof(buf));
    chr->setValue(buf, n);
  }
};

class WifiStatusCB : public NimBLECharacteristicCallbacks {
  void onRead(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    uint8_t buf[12];
    wifiota::fillStatus(buf);
    chr->setValue(buf, sizeof(buf));
  }
};

class CommandCB : public NimBLECharacteristicCallbacks {
  void onSubscribe(NimBLECharacteristic*, NimBLEConnInfo&, uint16_t subValue) override {
    g_subscribed = subValue != 0;
    appstate::with(applyLink);
    if (g_subscribed) {
      log_i("Phone subscribed — requesting full resync");
      g_subscribedAtMs = millis();
      g_lastAuthedWriteMs = millis() | 1;  // grace: don't kick before first tick answered
      notifyCommand(CMD_FULL_RESYNC);
      g_lastJourneyTickMs = millis();
    }
  }
};

class StatusCB : public NimBLECharacteristicCallbacks {
  void onRead(NimBLECharacteristic* chr, NimBLEConnInfo&) override {
    AppState s = appstate::snapshot();
    uint32_t nowMs = millis();
    auto age = [nowMs](uint32_t recvMs) -> uint16_t {
      if (recvMs == 0) return 0xFFFF;
      uint32_t a = (nowMs - recvMs) / 1000;
      return a > 0xFFFE ? 0xFFFE : (uint16_t)a;
    };
    uint8_t buf[12];
    proto::encodeStatus(buf, PROTOCOL_VERSION, FW_MAJOR, FW_MINOR, nowMs / 1000,
                        age(s.journeyReceivedMs), age(s.metersReceivedMs));
    chr->setValue(buf, sizeof(buf));
  }
};

}  // namespace

// A stable static-random BLE address stored in NVS. Using our own address
// (instead of the factory one that earlier bonded to phones) makes the device
// look brand-new to any client carrying a stale bond — sidestepping the
// CBError 14 "Peer removed pairing information" discovery/connect failures
// without the user having to "Forget This Device".
static void applyStaticAddress() {
  uint8_t addr[6];
  Preferences p;
  p.begin("bleaddr", false);
  if (p.getBytesLength("addr") == 6) {
    p.getBytes("addr", addr, 6);
  } else {
    for (int i = 0; i < 6; i += 4) {
      uint32_t r = esp_random();
      memcpy(addr + i, &r, (i + 4 <= 6) ? 4 : (6 - i));
    }
    addr[5] |= 0xC0;  // static random: two MSBs of the MSB must be 1
    p.putBytes("addr", addr, 6);
  }
  p.end();
  NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_RANDOM);
  NimBLEDevice::setOwnAddr(addr);
}

void begin() {
  NimBLEDevice::init(BLE_DEVICE_NAME);
  applyStaticAddress();
  NimBLEDevice::setMTU(512);
  NimBLEDevice::setPower(ESP_PWR_LVL_P9);

#if BLE_REQUIRE_BONDING
  // "Just Works" bonding (no PIN). A client that reconnects with a stale bond
  // re-bonds here, refreshing its keys — this self-heals the CBError 14
  // "Peer removed pairing information" seen after security-setting changes.
  NimBLEDevice::setSecurityAuth(true, false, true);  // bond, no MITM, secure connections
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);
  constexpr uint32_t kWriteProps = NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_ENC;
#else
  NimBLEDevice::setSecurityAuth(false, false, false);
  constexpr uint32_t kWriteProps = NIMBLE_PROPERTY::WRITE;
#endif

  g_server = NimBLEDevice::createServer();
  static ServerCB serverCB;
  g_server->setCallbacks(&serverCB);

  NimBLEService* svc = g_server->createService(UUID_SERVICE);

  // Legacy v2 characteristics (exact 2c00b7e order — indices 0..7 in
  // gatt_layout.h) MUST stay first so Command (0005) and Status (0006) keep
  // their legacy ATT handles across upgrades from main (2c00b7e).
  static JourneyCB journeyCB;
  svc->createCharacteristic(kGattCharOrder[0], kWriteProps | NIMBLE_PROPERTY::READ)
      ->setCallbacks(&journeyCB);

  static TimeSyncCB timeSyncCB;
  svc->createCharacteristic(kGattCharOrder[1], kWriteProps)->setCallbacks(&timeSyncCB);

  static MetersCB metersCB;
  svc->createCharacteristic(kGattCharOrder[2], kWriteProps | NIMBLE_PROPERTY::READ)
      ->setCallbacks(&metersCB);

  static SlotNamesCB slotNamesCB;
  svc->createCharacteristic(kGattCharOrder[3], kWriteProps)->setCallbacks(&slotNamesCB);

  static FuelPricesCB fuelCB;
  svc->createCharacteristic(kGattCharOrder[4], kWriteProps | NIMBLE_PROPERTY::READ)
      ->setCallbacks(&fuelCB);

  static AuthCB authCB;
  svc->createCharacteristic(kGattCharOrder[5], kWriteProps)->setCallbacks(&authCB);

  static CommandCB commandCB;
  g_chrCommand = svc->createCharacteristic(kGattCharOrder[6],
                                           NIMBLE_PROPERTY::NOTIFY | NIMBLE_PROPERTY::READ);
  g_chrCommand->setCallbacks(&commandCB);

  static StatusCB statusCB;
  g_chrStatus = svc->createCharacteristic(kGattCharOrder[7], NIMBLE_PROPERTY::READ);
  g_chrStatus->setCallbacks(&statusCB);

  // Protocol v3+ characteristics are ALWAYS appended AFTER UUID_STATUS so
  // legacy ATT handles (0002..0006) never shift.
  static ScreenConfigCB screenCfgCB;
  NimBLECharacteristic* scChr =
      svc->createCharacteristic(kGattCharOrder[8], kWriteProps | NIMBLE_PROPERTY::READ);
  scChr->setCallbacks(&screenCfgCB);
  {
    // Prime the READ value from the NVS-restored layout so a re-installed app
    // can recover the structure before any write this power cycle.
    // (datacache::begin() runs before ble::begin(); ui::init() has already
    // consumed the boot dirty flags, so this snapshot is side-effect free.)
    AppState s = appstate::snapshot();
    if (s.screenCfgValid) {
      uint8_t buf[2 + 7 * proto::kMaxPages];
      scChr->setValue(buf, proto::encodeScreenConfig(buf, s.screenCfg));
    }
  }

  static WidgetDataCB widgetDataCB;
  svc->createCharacteristic(kGattCharOrder[9], kWriteProps | NIMBLE_PROPERTY::READ)
      ->setCallbacks(&widgetDataCB);

  static CardLabelsCB cardLabelsCB;
  svc->createCharacteristic(kGattCharOrder[10], kWriteProps)->setCallbacks(&cardLabelsCB);

  // Protocol v3 (M3): WiFi provisioning + OTA status
  static WifiConfigCB wifiConfigCB;
  svc->createCharacteristic(kGattCharOrder[11], kWriteProps)->setCallbacks(&wifiConfigCB);
  static WifiStatusCB wifiStatusCB;
  g_chrWifiStatus = svc->createCharacteristic(
      kGattCharOrder[12], NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);
  g_chrWifiStatus->setCallbacks(&wifiStatusCB);

  // Screen orientation (portrait ⇄ landscape). READ echoes the active value.
  static DisplayConfigCB displayConfigCB;
  NimBLECharacteristic* chrDisp =
      svc->createCharacteristic(kGattCharOrder[13], kWriteProps | NIMBLE_PROPERTY::READ);
  chrDisp->setCallbacks(&displayConfigCB);
  uint8_t dispInit[2] = {proto::kVerV3, ui::orientation()};
  chrDisp->setValue(dispInit, 2);

  // WiFi scan results (read). Filled by wifiota after a scan (action 7).
  static WifiScanCB wifiScanCB;
  svc->createCharacteristic(kGattCharOrder[14], NIMBLE_PROPERTY::READ)->setCallbacks(&wifiScanCB);

  // CardParams (write): home-mode fetch params per card.
  static CardParamsCB cardParamsCB;
  svc->createCharacteristic(kGattCharOrder[15], kWriteProps)->setCallbacks(&cardParamsCB);

  svc->start();

  // Detect GATT table changes across firmware upgrades (keyed on
  // GATT_LAYOUT_VERSION in NVS). Persist the new version in tick() only AFTER a
  // client connects and Service Changed (0x2A05) has actually fired.
  {
    Preferences p;
    p.begin("ble", true);
    if (p.getUChar("gattlayout", 0) != GATT_LAYOUT_VERSION) {
      g_gattLayoutChanged = true;  // fire Service Changed on connect
      log_i("GATT table changed (v%u) — Service Changed will fire on connect",
            GATT_LAYOUT_VERSION);
    }
    p.end();
  }

  // Build the advertising data explicitly: the NAME goes in the primary
  // advertising packet (so iOS shows it immediately in a scan) and the 128-bit
  // service UUID goes in the scan response (it's 16 bytes and won't fit
  // alongside the name in the 31-byte primary packet). The NimBLE default
  // packet carried neither, so iOS saw the board as an unnamed device.
  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  NimBLEAdvertisementData advData;
  advData.setFlags(BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP);
  advData.setName(BLE_DEVICE_NAME);
  adv->setAdvertisementData(advData);

  NimBLEAdvertisementData scanData;
  scanData.setCompleteServices(NimBLEUUID(UUID_SERVICE));
  adv->setScanResponseData(scanData);
  adv->enableScanResponse(true);

  adv->start();
  log_i("BLE advertising as %s (name in adv, service in scan-rsp)", BLE_DEVICE_NAME);
}

void notifyCommand(uint8_t opcode) {
  if (!g_chrCommand || !g_subscribed) return;
  g_chrCommand->setValue(&opcode, 1);
  g_chrCommand->notify();
}

void tick() {
  // Persist GATT_LAYOUT_VERSION from main loop once a client connect actually
  // triggered Service Changed (avoids writing NVS from the NimBLE host task and
  // survives reboots prior to first reconnect).
  if (g_gattLayoutPersistPending) {
    g_gattLayoutPersistPending = false;
    Preferences p;
    p.begin("ble", false);
    p.putUChar("gattlayout", GATT_LAYOUT_VERSION);
    p.end();
  }

  // WifiStatus changed (join progress / OTA armed) — push to the app
  if (g_chrWifiStatus && wifiota::consumeDirty()) {
    uint8_t buf[12];
    wifiota::fillStatus(buf);
    g_chrWifiStatus->setValue(buf, sizeof(buf));
    g_chrWifiStatus->notify();
  }

  if (!g_subscribed) return;

  // Not authorised yet: nudge the app to pair (once) and let the UI show the QR.
  if (APP_TOKEN_REQUIRED && !g_authorized) {
    if (!g_needPairSent && millis() - g_subscribedAtMs > 1500) {
      g_needPairSent = true;
      notifyCommand(CMD_NEED_PAIR);
      log_i("Unauthorised connection — sent NEED_PAIR");
    }
    return;  // no journey tick / watchdog until authorised
  }

  if (millis() - g_lastJourneyTickMs >= JOURNEY_TICK_MS) {
    g_lastJourneyTickMs = millis();
    notifyCommand(CMD_JOURNEY_TICK);
  }

  // Self-heal watchdog: connected+subscribed but the app answered NO journey
  // tick for a full stale window means it's wedged — force a disconnect so iOS
  // re-runs the reconnect + resync path. Once per connection. Liveness is the
  // last authorised write (TimeSync every tick), NOT fresh journey data: the
  // app dedups an unchanged journey payload, so a stable-traffic link is still
  // healthy and must not be kicked (that caused a ~5-min disconnect + QR loop
  // in car mode when travel times weren't changing).
  if (!g_kickedThisConn && g_server &&
      millis() - g_subscribedAtMs > WATCHDOG_STALE_S * 1000UL &&
      millis() - g_lastAuthedWriteMs > WATCHDOG_STALE_S * 1000UL) {
    g_kickedThisConn = true;
    log_w("Watchdog: no authorised write for >%ds while connected — kicking phone",
          WATCHDOG_STALE_S);
    g_server->disconnect(g_connHandle);
  }
}

bool isConnected() { return g_connected; }

void clearBonds() {
  log_w("Clearing all BLE bonds + regenerating token (user request)");
  NimBLEDevice::deleteAllBonds();
  authtoken::regenerate();  // old QR/token no longer valid
  if (g_connected && g_server) g_server->disconnect(g_connHandle);
}

}  // namespace ble
