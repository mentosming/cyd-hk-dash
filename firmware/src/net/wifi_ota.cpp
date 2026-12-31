#include "wifi_ota.h"

#include <Arduino.h>
#include <Preferences.h>
#include <WiFi.h>
#include <time.h>

#if defined(ESP32_2432S028R)
#include <lvgl.h>

#include "esp_crt_bundle.h"  // arduino wrapper: arduino_esp_crt_bundle_attach
#include "esp_http_client.h"
#include "esp_https_ota.h"
#include "ota_screen.h"
#endif

#include "../../include/app_config.h"
#include "../model/hk_clock.h"
#include "net_data.h"

namespace wifiota {
namespace {

#if defined(BOARD_HAS_PSRAM)
constexpr bool kHomeSupported = true;
#else
constexpr bool kHomeSupported = false;
#endif

// OTA board guard: release.yml currently publishes a CYD-only (ESP32) manifest
// and binary. Until a separate per-board release PR publishes S3 builds, S3
// refuses OTA cleanly with kOtaFail + kFailOtaUnsupportedTarget and never
// requests or flashes the CYD binary. Legacy CYD OTA flow is preserved.
#if defined(ESP32_2432S028R)
constexpr bool kOtaSupported = true;
constexpr const char* kOtaBoardTarget = "cyd";
constexpr bool kOtaAllowLegacyManifest = true;
constexpr const char* kManifestUrl =
    "https://mentosming.github.io/cyd-hk-dash/firmware/ota.json";
#else
constexpr bool kOtaSupported = false;
#endif

constexpr uint32_t kJoinTimeoutMs = 15000;
constexpr uint32_t kNtpTimeoutMs = 10000;
#if !defined(BOARD_HAS_PSRAM)
// Live-join / scan heap guard (CYD no-PSRAM): below this, WiFi+BLE coexistence
// risks an OOM crash → refuse and report kHeapLow.
constexpr uint32_t kMinFreeHeap = 95 * 1024;
constexpr uint32_t kMinLargestBlock = 50 * 1024;
#endif

// Strict lock hierarchy:
//   1. g_radioMu  — serializes WiFi driver control ops (mode/begin/disconnect/scan)
//   2. g_stateMu  — protects OwnershipState, NVS creds, status snapshot, scan results,
//                   and manual-op queue.
// NEVER acquire g_radioMu while holding g_stateMu.
// NEVER call netdata::* while holding g_stateMu.
SemaphoreHandle_t g_radioMu = nullptr;
SemaphoreHandle_t g_stateMu = nullptr;

Preferences g_prefs;

OwnershipState g_own{};
uint32_t g_opGen = 0;

// Status snapshot (protected by g_stateMu)
uint8_t g_state = kUnconfigured;
uint8_t g_failReason = kFailNone;
int8_t g_rssi = 0;
uint32_t g_ip = 0;
uint8_t g_progress = 0;
bool g_ntpThisBoot = false;
bool g_dirty = false;
uint8_t g_availMajor = 0xFF, g_availMinor = 0xFF;
uint32_t g_rebootAtMs = 0;

// Serialized manual worker (Car-mode live join + manual WiFi scan)
bool g_manualTaskRunning = false;
bool g_pendingScan = false;
bool g_pendingJoin = false;
uint32_t g_pendingJoinGen = 0;
bool g_pendingJoinUseInline = false;
char g_pendingJoinSsid[kMaxSsidBytes + 1] = {};
char g_pendingJoinPass[kMaxPassBytes + 1] = {};

// WiFi scan results (protected by g_stateMu)
constexpr int kMaxScan = 12;
char g_scanSsids[kMaxScan][kMaxSsidBytes + 1];
uint8_t g_scanCount = 0;
bool g_scanReady = false;

bool checkHeapGuardOk() {
#if defined(BOARD_HAS_PSRAM)
  return true;
#else
  return ESP.getFreeHeap() >= kMinFreeHeap && ESP.getMaxAllocHeap() >= kMinLargestBlock;
#endif
}

void setStateLocked(uint8_t st, uint8_t reason = kFailNone, bool clearLink = false) {
  g_state = st;
  g_failReason = reason;
  if (clearLink) {
    g_rssi = 0;
    g_ip = 0;
  }
  g_dirty = true;
}

bool readCredsLocked(char* ssid, size_t ssidCap, char* pass, size_t passCap) {
  String s = g_prefs.getString("ssid", "");
  String p = g_prefs.getString("pass", "");
  if (ssid && ssidCap > 0) utf8SafeCopy(ssid, ssidCap, s.c_str(), s.length());
  if (pass && passCap > 0) utf8SafeCopy(pass, passCap, p.c_str(), p.length());
  g_own.hasCreds = s.length() > 0;
  return g_own.hasCreds;
}

void wifiOffRadio() {
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
}

uint8_t classifyJoinFail() {
  wl_status_t st = WiFi.status();
  if (st == WL_NO_SSID_AVAIL) return kApNotFound;
  if (st == WL_CONNECT_FAILED) return kAuthFail;
  return kIpFail;
}

bool isTempJoinCancelled(uint32_t myGen) {
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool cancelled = (g_opGen != myGen) || g_own.homeEnabled;
  xSemaphoreGive(g_stateMu);
  return cancelled;
}

void runTempJoin(uint32_t myGen, bool useInline, const char* inlineSsid,
                 const char* inlinePass) {
  char ssid[kMaxSsidBytes + 1] = {};
  char pass[kMaxPassBytes + 1] = {};

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  if (g_opGen != myGen || g_own.homeEnabled) {
    g_own.tempJoinActive = false;
    xSemaphoreGive(g_stateMu);
    return;
  }
  bool haveCreds = false;
  if (useInline && inlineSsid[0]) {
    utf8SafeCopy(ssid, sizeof(ssid), inlineSsid);
    utf8SafeCopy(pass, sizeof(pass), inlinePass);
    haveCreds = true;
  } else {
    haveCreds = readCredsLocked(ssid, sizeof(ssid), pass, sizeof(pass));
  }
  if (!haveCreds) {
    g_own.tempJoinActive = false;
    xSemaphoreGive(g_stateMu);
    return;
  }
  if (!checkHeapGuardOk()) {
    log_w("heap guard: free %u largest %u — refusing live join",
          (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap());
    setStateLocked(kHeapLow, kFailNone, true);
    g_own.tempJoinActive = false;
    xSemaphoreGive(g_stateMu);
    return;
  }
  setStateLocked(kJoining, kFailNone, true);
  xSemaphoreGive(g_stateMu);

  xSemaphoreTake(g_radioMu, portMAX_DELAY);

  if (isTempJoinCancelled(myGen)) {
    xSemaphoreTake(g_stateMu, portMAX_DELAY);
    g_own.tempJoinActive = false;
    bool shutOff = !g_pendingScan && !g_pendingJoin && shouldShutWifiOffAfterTempOp(g_own);
    xSemaphoreGive(g_stateMu);
    if (shutOff) wifiOffRadio();
    xSemaphoreGive(g_radioMu);
    return;
  }

  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(false);
  WiFi.begin(ssid, pass);

  uint32_t start = millis();
  bool joined = false;
  int8_t rssi = 0;
  uint32_t ip = 0;
  while (millis() - start < kJoinTimeoutMs) {
    if (isTempJoinCancelled(myGen)) break;
    wl_status_t st = WiFi.status();
    if (st == WL_CONNECTED) {
      joined = true;
      rssi = (int8_t)WiFi.RSSI();
      ip = (uint32_t)WiFi.localIP();
      break;
    }
    if (st == WL_CONNECT_FAILED || st == WL_NO_SSID_AVAIL) break;
    vTaskDelay(pdMS_TO_TICKS(150));
  }

  if (isTempJoinCancelled(myGen)) {
    xSemaphoreTake(g_stateMu, portMAX_DELAY);
    g_own.tempJoinActive = false;
    bool shutOff = !g_pendingScan && !g_pendingJoin && shouldShutWifiOffAfterTempOp(g_own);
    xSemaphoreGive(g_stateMu);
    if (shutOff) wifiOffRadio();
    xSemaphoreGive(g_radioMu);
    return;
  }

  if (!joined) {
    uint8_t failSt = classifyJoinFail();
    xSemaphoreTake(g_stateMu, portMAX_DELAY);
    bool cancelled = (g_opGen != myGen) || g_own.homeEnabled;
    if (!cancelled) setStateLocked(failSt, kFailNone, true);
    g_own.tempJoinActive = false;
    bool shutOff = !g_pendingScan && !g_pendingJoin && shouldShutWifiOffAfterTempOp(g_own);
    xSemaphoreGive(g_stateMu);
    if (shutOff) wifiOffRadio();
    xSemaphoreGive(g_radioMu);
    return;
  }

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  if (g_opGen == myGen && !g_own.homeEnabled) {
    g_rssi = rssi;
    g_ip = ip;
    setStateLocked(kJoined);
  }
  xSemaphoreGive(g_stateMu);

  bool ntpOk = false;
  configTzTime("HKT-8", "stdtime.gov.hk", "time.cloudflare.com", "pool.ntp.org");
  uint32_t ntpStart = millis();
  while (millis() - ntpStart < kNtpTimeoutMs) {
    if (isTempJoinCancelled(myGen)) break;
    time_t nowSec = time(nullptr);
    if (nowSec > 1700000000L) {  // sanity: after Nov 2023
      hkclock::onNtpSync((uint32_t)nowSec);
      ntpOk = true;
      break;
    }
    vTaskDelay(pdMS_TO_TICKS(150));
  }

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  if (ntpOk) g_ntpThisBoot = true;
  bool cancelled = (g_opGen != myGen) || g_own.homeEnabled;
  g_own.tempJoinActive = false;
  bool shutOff = !g_pendingScan && !g_pendingJoin && shouldShutWifiOffAfterTempOp(g_own);
  if (!cancelled) {
    g_rssi = rssi;
    g_ip = ip;
    setStateLocked(g_ntpThisBoot ? kNtpDone : kIpFail);
  }
  uint8_t finalSt = g_state;
  xSemaphoreGive(g_stateMu);

  if (shutOff) wifiOffRadio();
  xSemaphoreGive(g_radioMu);

  log_i("live join done, state %u, free heap %u", finalSt, (unsigned)ESP.getFreeHeap());
}

void runTempScan() {
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  if (!checkHeapGuardOk()) {
    log_w("heap guard: free %u largest %u — refusing WiFi scan",
          (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap());
    setStateLocked(kHeapLow);
    g_scanCount = 0;
    g_scanReady = true;
    g_own.tempScanActive = false;
    xSemaphoreGive(g_stateMu);
    return;
  }
  xSemaphoreGive(g_stateMu);

  xSemaphoreTake(g_radioMu, portMAX_DELAY);

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool homeOwns = g_own.homeRadioActive;
  xSemaphoreGive(g_stateMu);

  if (!homeOwns) WiFi.mode(WIFI_STA);

  int n = WiFi.scanNetworks();  // blocking ~2-4 s (serialized in manual worker)
  char localSsids[kMaxScan][kMaxSsidBytes + 1];
  uint8_t count = 0;
  for (int i = 0; i < n && count < kMaxScan; i++) {
    String s = WiFi.SSID(i);
    if (s.isEmpty()) continue;
    char clean[kMaxSsidBytes + 1];
    utf8SafeCopy(clean, sizeof(clean), s.c_str(), s.length());
    if (!clean[0]) continue;
    bool dup = false;
    for (int j = 0; j < count; j++) {
      if (strcmp(clean, localSsids[j]) == 0) { dup = true; break; }
    }
    if (dup) continue;
    memcpy(localSsids[count], clean, sizeof(clean));
    count++;
  }
  WiFi.scanDelete();

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  for (uint8_t i = 0; i < count; i++) {
    memcpy(g_scanSsids[i], localSsids[i], sizeof(g_scanSsids[i]));
  }
  g_scanCount = count;
  g_scanReady = true;
  g_own.tempScanActive = false;
  // Shut temporary WiFi back down on CYD / Car mode without touching S3 active
  // Home WiFi (or an immediately queued Car-mode join).
  bool shutOff = !g_pendingJoin && shouldShutWifiOffAfterTempOp(g_own);
  xSemaphoreGive(g_stateMu);

  if (shutOff) wifiOffRadio();
  xSemaphoreGive(g_radioMu);
}

void manualWifiTask(void*) {
  for (;;) {
    bool doJoin = false;
    bool doScan = false;
    uint32_t joinGen = 0;
    bool joinInline = false;
    char joinSsid[kMaxSsidBytes + 1] = {};
    char joinPass[kMaxPassBytes + 1] = {};

    xSemaphoreTake(g_stateMu, portMAX_DELAY);
    if (g_pendingJoin) {
      g_pendingJoin = false;
      g_own.tempJoinActive = true;
      doJoin = true;
      joinGen = g_pendingJoinGen;
      joinInline = g_pendingJoinUseInline;
      memcpy(joinSsid, g_pendingJoinSsid, sizeof(joinSsid));
      memcpy(joinPass, g_pendingJoinPass, sizeof(joinPass));
    } else if (g_pendingScan) {
      g_pendingScan = false;
      g_own.tempScanActive = true;
      doScan = true;
    } else {
      g_manualTaskRunning = false;
      xSemaphoreGive(g_stateMu);
      vTaskDelete(nullptr);
      return;
    }
    xSemaphoreGive(g_stateMu);

    if (doJoin) {
      runTempJoin(joinGen, joinInline, joinSsid, joinPass);
    } else if (doScan) {
      runTempScan();
    }
  }
}

bool ensureManualWorkerLocked() {
  if (g_manualTaskRunning) return true;
  g_manualTaskRunning = true;
  BaseType_t ok = xTaskCreatePinnedToCore(manualWifiTask, "wifiman", 6144, nullptr, 1, nullptr, 1);
  if (ok != pdPASS) {
    g_manualTaskRunning = false;
    log_e("wifiota: failed to create manual WiFi worker");
    return false;
  }
  return true;
}

// ---- net-mode OTA boot (CYD only; BLE never initialised) --------------------
#if defined(ESP32_2432S028R)

bool joinWifiBlocking(const char* ssid, const char* pass, uint32_t timeoutMs) {
  WiFi.mode(WIFI_STA);
  WiFi.begin(ssid, pass);
  uint32_t start = millis();
  while (millis() - start < timeoutMs) {
    wl_status_t st = WiFi.status();
    if (st == WL_CONNECTED) return true;
    if (st == WL_CONNECT_FAILED || st == WL_NO_SSID_AVAIL) break;
    delay(250);
  }
  return false;
}

String fetchManifest() {
  esp_http_client_config_t cfg = {};
  cfg.url = kManifestUrl;
  cfg.crt_bundle_attach = arduino_esp_crt_bundle_attach;
  cfg.timeout_ms = 15000;
  esp_http_client_handle_t client = esp_http_client_init(&cfg);
  if (!client) return "";
  String body;
  if (esp_http_client_open(client, 0) == ESP_OK) {
    esp_http_client_fetch_headers(client);
    char buf[256];
    int n;
    while ((n = esp_http_client_read(client, buf, sizeof(buf))) > 0) {
      body.concat(buf, n);
      if (body.length() > 2048) break;  // manifest is tiny
    }
  }
  esp_http_client_cleanup(client);
  return body;
}

void recordResult(uint8_t state, uint8_t progress, uint8_t reason = kFailNone) {
  g_prefs.putUChar("lastResult", state);
  g_prefs.putUChar("lastProg", progress);
  g_prefs.putUChar("lastReason", reason);
}

void runOtaBoot() {
  otascreen::show();
  otascreen::setStatus("連接 Wi-Fi...");

  String ssid = g_prefs.getString("ssid", "");
  String pass = g_prefs.getString("pass", "");
  if (ssid.isEmpty() || !joinWifiBlocking(ssid.c_str(), pass.c_str(), kJoinTimeoutMs)) {
    otascreen::setStatus("Wi-Fi 連接失敗");
    recordResult(kOtaFail, 0);
    delay(2500);
    ESP.restart();
  }

  otascreen::setStatus("檢查更新...");
  String manifest = fetchManifest();
  OtaManifest om{};
  uint8_t failReason = kFailNone;
  if (manifest.isEmpty() ||
      !parseOtaManifest(manifest.c_str(), kOtaBoardTarget, kOtaAllowLegacyManifest, om,
                        failReason)) {
    otascreen::setStatus("讀取更新資訊失敗");
    recordResult(kOtaFail, 0, failReason);
    delay(2500);
    ESP.restart();
  }
  if (!isOtaNewer(om.major, om.minor, FW_MAJOR, FW_MINOR)) {
    otascreen::setStatus("已是最新版本");
    recordResult(kOtaOk, 100);
    delay(2500);
    ESP.restart();
  }

  otascreen::setStatus("下載 firmware...");
  esp_http_client_config_t http = {};
  http.url = om.url;
  http.crt_bundle_attach = arduino_esp_crt_bundle_attach;
  http.timeout_ms = 20000;
  http.keep_alive_enable = true;
  esp_https_ota_config_t ota = {};
  ota.http_config = &http;

  esp_https_ota_handle_t handle = nullptr;
  if (esp_https_ota_begin(&ota, &handle) != ESP_OK) {
    otascreen::setStatus("OTA 開始失敗");
    recordResult(kOtaFail, 0);
    delay(2500);
    ESP.restart();
  }
  int total = esp_https_ota_get_image_size(handle);
  uint8_t lastPct = 0;
  esp_err_t err;
  while ((err = esp_https_ota_perform(handle)) == ESP_ERR_HTTPS_OTA_IN_PROGRESS) {
    if (total > 0) {
      int done = esp_https_ota_get_image_len_read(handle);
      lastPct = (uint8_t)((int64_t)done * 100 / total);
      otascreen::setProgress(lastPct);
    }
    lv_timer_handler();  // keep the progress bar painting
  }
  bool finished = false;
  bool ok = false;
  if (err == ESP_OK && esp_https_ota_is_complete_data_received(handle)) {
    finished = true;
    ok = (esp_https_ota_finish(handle) == ESP_OK);
  }
  if (!ok) {
    if (!finished) esp_https_ota_abort(handle);
    otascreen::setStatus("更新失敗 — 維持原版本");
    recordResult(kOtaFail, lastPct);
    delay(2500);
    ESP.restart();
  }
  otascreen::setStatus("更新完成，重啟中...");
  otascreen::setProgress(100);
  recordResult(kOtaOk, 100);
  delay(1500);
  ESP.restart();
}
#endif  // ESP32_2432S028R

}  // namespace

void begin() {
  if (!g_radioMu) g_radioMu = xSemaphoreCreateMutex();
  if (!g_stateMu) g_stateMu = xSemaphoreCreateMutex();
  netdata::initSync();

  g_prefs.begin("wifi", false);

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  g_own = OwnershipState{};
  g_own.homeSupported = kHomeSupported;
  g_own.otaSupported = kOtaSupported;
  g_own.hasCreds = g_prefs.getString("ssid", "").length() > 0;

  // Surface last boot's OTA outcome via WifiStatus
  uint8_t last = g_prefs.getUChar("lastResult", 0);
  if (last == kOtaOk || last == kOtaFail) {
    g_state = last;
    g_progress = g_prefs.getUChar("lastProg", 0);
    g_failReason = g_prefs.getUChar("lastReason", kFailNone);
    g_prefs.remove("lastResult");
    g_prefs.remove("lastProg");
    g_prefs.remove("lastReason");
  } else {
    g_state = g_own.hasCreds ? kStored : kUnconfigured;
    g_failReason = kFailNone;
  }
  xSemaphoreGive(g_stateMu);

  if (g_prefs.getUChar("pending", 0) == 2) {
    // One-shot: clear FIRST so a crash mid-OTA reboots into normal BLE mode.
    g_prefs.remove("pending");
#if defined(ESP32_2432S028R)
    log_i("net-mode boot: OTA pending, BLE stays off");
    runOtaBoot();  // never returns
#else
    log_w("wifiota: OTA not supported on S3 yet — cleared stale pending flag");
    xSemaphoreTake(g_stateMu, portMAX_DELAY);
    setStateLocked(kOtaFail, kFailOtaUnsupportedTarget, true);
    xSemaphoreGive(g_stateMu);
#endif
  }
}

bool startScan() {
  if (!g_stateMu) return false;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  if (g_own.tempScanActive || g_pendingScan) {
    xSemaphoreGive(g_stateMu);
    return true;  // already scanning / queued
  }
  if (!checkHeapGuardOk()) {
    log_w("heap guard: free %u largest %u — refusing WiFi scan",
          (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap());
    setStateLocked(kHeapLow);
    xSemaphoreGive(g_stateMu);
    return false;
  }
  g_scanReady = false;
  g_scanCount = 0;
  g_pendingScan = true;
  bool ok = ensureManualWorkerLocked();
  if (!ok) g_pendingScan = false;
  xSemaphoreGive(g_stateMu);
  return ok;
}

size_t fillScan(uint8_t* out, size_t cap) {
  size_t off = 0;
  if (!out || cap < 3) return 0;
  if (!g_stateMu) return 0;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  out[off++] = kWifiConfigVersion;      // ver
  out[off++] = g_scanReady ? 1 : 0;     // 1 = results ready, 0 = still scanning
  out[off++] = g_scanReady ? g_scanCount : 0;
  if (g_scanReady) {
    for (uint8_t i = 0; i < g_scanCount; i++) {
      uint8_t len = (uint8_t)strlen(g_scanSsids[i]);
      if (off + 1 + len > cap) break;
      out[off++] = len;
      memcpy(out + off, g_scanSsids[i], len);
      off += len;
    }
  }
  xSemaphoreGive(g_stateMu);
  return off;
}

bool setHomeMode(bool on) {
  uint8_t cmd[4] = {kWifiConfigVersion, static_cast<uint8_t>(on ? 5 : 6), 0, 0};
  return handleConfig(cmd, sizeof(cmd));
}

bool handleConfig(const uint8_t* data, size_t len) {
  if (!g_stateMu || !data || len < kWifiConfigHeaderBytes || data[0] != kWifiConfigVersion) {
    return false;
  }
  const uint8_t action = data[1];
  const uint8_t ssidLen = data[2];
  const uint8_t passLen = data[3];
  if (ssidLen > kMaxSsidBytes || passLen > kMaxPassBytes ||
      len < kWifiConfigHeaderBytes + (size_t)ssidLen + passLen) {
    return false;
  }

  char ssid[kMaxSsidBytes + 1] = {};
  char pass[kMaxPassBytes + 1] = {};
  if (ssidLen > 0) memcpy(ssid, data + kWifiConfigHeaderBytes, ssidLen);
  if (passLen > 0) memcpy(pass, data + kWifiConfigHeaderBytes + ssidLen, passLen);

  // Plan and apply all state/NVS mutations atomically under g_stateMu, then
  // invoke netdata / scan side-effects OUTSIDE g_stateMu (lock-order safe).
  ActionPlan plan{};
  bool spawnJoinOk = true;
  bool heapLowRefused = false;

  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  plan = planWifiAction(g_own, action, ssidLen, passLen);

  if (plan.saveCreds) {
    g_prefs.putString("ssid", ssid);
    g_prefs.putString("pass", pass);
    g_own.hasCreds = true;
  }
  if (plan.clearCreds) {
    g_prefs.remove("ssid");
    g_prefs.remove("pass");
    g_own.hasCreds = false;
  }
  if (plan.cancelTempJoin || plan.clearCreds || plan.setHomeEnabled) {
    g_opGen++;
    if (plan.cancelTempJoin || plan.clearCreds || (plan.setHomeEnabled && plan.targetHomeEnabled)) {
      g_pendingJoin = false;
    }
  }
  if (plan.setHomeEnabled) {
    g_own.homeEnabled = plan.targetHomeEnabled;
  }
  if (plan.armOta) {
    g_prefs.putUChar("pending", 2);
    g_rebootAtMs = millis() + 1500;  // let the notify go out first
  }
  if (plan.setStatus) {
    setStateLocked(plan.nextState, plan.failReason, plan.clearLinkInfo);
  }
  if (plan.startTempJoin) {
    if (!checkHeapGuardOk()) {
      log_w("heap guard: free %u largest %u — refusing live join",
            (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap());
      setStateLocked(kHeapLow, kFailNone, true);
      heapLowRefused = true;
    } else {
      g_opGen++;
      g_pendingJoin = true;
      g_pendingJoinGen = g_opGen;
      g_pendingJoinUseInline = plan.useInlineCreds;
      memcpy(g_pendingJoinSsid, ssid, sizeof(g_pendingJoinSsid));
      memcpy(g_pendingJoinPass, pass, sizeof(g_pendingJoinPass));
      setStateLocked(kJoining, kFailNone, true);
      spawnJoinOk = ensureManualWorkerLocked();
      if (!spawnJoinOk) g_pendingJoin = false;
    }
  }
  xSemaphoreGive(g_stateMu);

  if (plan.startScan) {
    return startScan();
  }
  if (plan.setHomeEnabled) {
    return netdata::setHomeMode(plan.targetHomeEnabled);
  }
  if (plan.wakeHome) {
    netdata::notifyReconfigure(plan.requestHomeNtp);
  }
  if (heapLowRefused || !spawnJoinOk) return false;
  return plan.accepted;
}

void fillStatus(uint8_t out[12]) {
  if (!out) return;
  if (!g_stateMu) {
    memset(out, 0, 12);
    out[0] = kWifiConfigVersion;
    return;
  }
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  out[0] = kWifiConfigVersion;  // ver
  out[1] = g_state;
  out[2] = (uint8_t)g_rssi;
  out[3] = g_failReason;
  uint32_t ip = g_ip;
  out[4] = ip & 0xFF;
  out[5] = (ip >> 8) & 0xFF;
  out[6] = (ip >> 16) & 0xFF;
  out[7] = (ip >> 24) & 0xFF;
  out[8] = g_progress;
  out[9] = g_availMajor;
  out[10] = g_availMinor;
  out[11] = (g_own.hasCreds ? 0x01 : 0) | (g_ntpThisBoot ? 0x02 : 0);
  xSemaphoreGive(g_stateMu);
}

bool consumeDirty() {
  if (!g_stateMu) return false;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool d = g_dirty;
  g_dirty = false;
  xSemaphoreGive(g_stateMu);
  return d;
}

void tick() {
  uint32_t rebootAt = 0;
  if (g_stateMu) {
    xSemaphoreTake(g_stateMu, portMAX_DELAY);
    rebootAt = g_rebootAtMs;
    xSemaphoreGive(g_stateMu);
  }
  if (rebootAt != 0 && (int32_t)(millis() - rebootAt) >= 0) {
    ESP.restart();
  }
}

// ---- Synchronized coordination hooks for net_data ---------------------------

void lockRadio() {
  if (g_radioMu) xSemaphoreTake(g_radioMu, portMAX_DELAY);
}

void unlockRadio() {
  if (g_radioMu) xSemaphoreGive(g_radioMu);
}

bool hasStoredCreds() {
  if (!g_stateMu) return false;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool has = g_own.hasCreds;
  xSemaphoreGive(g_stateMu);
  return has;
}

bool readCreds(char* ssid, size_t ssidCap, char* pass, size_t passCap) {
  if (!g_stateMu) return false;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool ok = readCredsLocked(ssid, ssidCap, pass, passCap);
  xSemaphoreGive(g_stateMu);
  return ok;
}

void syncInitialHomeMode(bool on) {
  if (!g_stateMu) return;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  g_own.homeEnabled = g_own.homeSupported && on;
  xSemaphoreGive(g_stateMu);
}

void setHomeRadioActive(bool active) {
  if (!g_stateMu) return;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  g_own.homeRadioActive = active;
  xSemaphoreGive(g_stateMu);
}

bool shouldShutWifiOffOnHomeStop() {
  if (!g_stateMu) return true;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool shutOff = !g_pendingScan && !g_pendingJoin && shouldShutWifiOffWhenHomeStops(g_own);
  xSemaphoreGive(g_stateMu);
  return shutOff;
}

void reportHomeStatus(State st, int8_t rssi, uint32_t ip, uint8_t failReason) {
  if (!g_stateMu) return;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  // Never let a late Home worker update clobber Car mode or Forget state.
  if (!g_own.homeEnabled || !g_own.hasCreds) {
    xSemaphoreGive(g_stateMu);
    return;
  }
  if (st == kJoined && !g_own.homeRadioActive) {
    xSemaphoreGive(g_stateMu);
    return;
  }
  bool changed = (g_state != st) || (g_failReason != failReason) || (g_ip != ip);
  g_state = st;
  g_failReason = failReason;
  if (st == kJoined) {
    g_rssi = rssi;
    g_ip = ip;
  } else {
    g_rssi = 0;
    g_ip = 0;
  }
  if (changed) g_dirty = true;
  xSemaphoreGive(g_stateMu);
}

void markNtpSynced() {
  if (!g_stateMu) return;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  if (!g_ntpThisBoot) {
    g_ntpThisBoot = true;
    g_dirty = true;
  }
  xSemaphoreGive(g_stateMu);
}

bool ntpSyncedThisBoot() {
  if (!g_stateMu) return false;
  xSemaphoreTake(g_stateMu, portMAX_DELAY);
  bool v = g_ntpThisBoot;
  xSemaphoreGive(g_stateMu);
  return v;
}

}  // namespace wifiota
