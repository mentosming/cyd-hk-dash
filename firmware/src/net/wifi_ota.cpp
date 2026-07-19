#include "wifi_ota.h"

#include <Arduino.h>
#include <Preferences.h>
#include <WiFi.h>
#include <lvgl.h>

#include "esp_crt_bundle.h"  // arduino wrapper: arduino_esp_crt_bundle_attach
#include "esp_http_client.h"
#include "esp_https_ota.h"

#include "../../include/app_config.h"
#include "../model/hk_clock.h"
#include "net_data.h"
#include "ota_screen.h"

namespace wifiota {
namespace {

constexpr const char* kManifestUrl =
    "https://mentosming.github.io/cyd-hk-dash/firmware/ota.json";
constexpr uint32_t kJoinTimeoutMs = 15000;
constexpr uint32_t kNtpTimeoutMs = 10000;
// Live-join heap guard (plan §RAM rules): below this, WiFi+BLE coexistence
// risks an OOM crash → refuse and report kHeapLow.
constexpr uint32_t kMinFreeHeap = 95 * 1024;
constexpr uint32_t kMinLargestBlock = 50 * 1024;

Preferences g_prefs;
// Status snapshot (written by the net task / boot path, read by BLE)
volatile uint8_t g_state = kUnconfigured;
volatile uint8_t g_failReason = 0;
volatile int8_t g_rssi = 0;
volatile uint32_t g_ip = 0;
volatile uint8_t g_progress = 0;
volatile bool g_ntpThisBoot = false;
volatile bool g_dirty = false;
volatile bool g_taskRunning = false;
uint8_t g_availMajor = 0xFF, g_availMinor = 0xFF;
uint32_t g_rebootAtMs = 0;

// ---- WiFi scan (for the app's network picker) ---------------------------
constexpr int kMaxScan = 12;
char g_scanSsids[kMaxScan][33];
volatile uint8_t g_scanCount = 0;
volatile bool g_scanReady = false;
TaskHandle_t g_scanTask = nullptr;

void scanTask(void*) {
  int n = WiFi.scanNetworks();  // blocking ~2-4 s (own task, doesn't stall UI)
  uint8_t count = 0;
  for (int i = 0; i < n && count < kMaxScan; i++) {
    String s = WiFi.SSID(i);
    if (s.isEmpty()) continue;
    bool dup = false;
    for (int j = 0; j < count; j++)
      if (s == g_scanSsids[j]) { dup = true; break; }
    if (dup) continue;
    strncpy(g_scanSsids[count], s.c_str(), 32);
    g_scanSsids[count][32] = '\0';
    count++;
  }
  WiFi.scanDelete();
  g_scanCount = count;
  g_scanReady = true;
  g_scanTask = nullptr;
  vTaskDelete(nullptr);
}

void setState(uint8_t s, uint8_t reason = 0) {
  g_state = s;
  g_failReason = reason;
  g_dirty = true;
}

bool hasCreds() { return g_prefs.getString("ssid", "").length() > 0; }

// ---- live path (BLE stays up; UDP only, guarded) ---------------------------

bool joinWifi(String ssid, String pass, uint32_t timeoutMs) {
  WiFi.mode(WIFI_STA);
  WiFi.begin(ssid.c_str(), pass.c_str());
  uint32_t start = millis();
  while (millis() - start < timeoutMs) {
    wl_status_t st = WiFi.status();
    if (st == WL_CONNECTED) {
      g_rssi = (int8_t)WiFi.RSSI();
      g_ip = (uint32_t)WiFi.localIP();
      return true;
    }
    if (st == WL_CONNECT_FAILED) break;
    delay(250);
  }
  return false;
}

void wifiOff() {
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
}

uint8_t failStateFor() {
  // Best-effort classification from the scan result
  int16_t n = WiFi.scanComplete();
  (void)n;
  wl_status_t st = WiFi.status();
  if (st == WL_NO_SSID_AVAIL) return kApNotFound;
  if (st == WL_CONNECT_FAILED) return kAuthFail;
  return kIpFail;
}

void liveJoinTask(void* arg) {
  bool ntpWanted = true;
  String ssid = g_prefs.getString("ssid", "");
  String pass = g_prefs.getString("pass", "");
  setState(kJoining);
  if (!joinWifi(ssid, pass, kJoinTimeoutMs)) {
    setState(failStateFor());
    wifiOff();
    g_taskRunning = false;
    vTaskDelete(nullptr);
    return;
  }
  setState(kJoined);
  if (ntpWanted) {
    configTzTime("HKT-8", "stdtime.gov.hk", "time.cloudflare.com", "pool.ntp.org");
    uint32_t start = millis();
    while (millis() - start < kNtpTimeoutMs) {
      time_t nowSec = time(nullptr);
      if (nowSec > 1700000000L) {  // sanity: after Nov 2023
        hkclock::onNtpSync((uint32_t)nowSec);
        g_ntpThisBoot = true;
        break;
      }
      delay(200);
    }
  }
  wifiOff();
  setState(g_ntpThisBoot ? kNtpDone : kIpFail);
  log_i("live join done, state %u, free heap %u", g_state, (unsigned)ESP.getFreeHeap());
  g_taskRunning = false;
  vTaskDelete(nullptr);
}

void startLiveJoin() {
  if (g_taskRunning) return;
  if (ESP.getFreeHeap() < kMinFreeHeap || ESP.getMaxAllocHeap() < kMinLargestBlock) {
    log_w("heap guard: free %u largest %u — refusing live join",
          (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap());
    setState(kHeapLow);
    return;
  }
  g_taskRunning = true;
  xTaskCreate(liveJoinTask, "wifijoin", 6144, nullptr, 1, nullptr);
}

// ---- net-mode OTA boot (BLE never initialised) ------------------------------

// Tiny field scanner — the manifest is machine-generated, no JSON lib needed.
bool jsonUint(const String& s, const char* key, uint32_t& out) {
  int k = s.indexOf(String("\"") + key + "\"");
  if (k < 0) return false;
  int colon = s.indexOf(':', k);
  if (colon < 0) return false;
  out = strtoul(s.c_str() + colon + 1, nullptr, 10);
  return true;
}

bool jsonString(const String& s, const char* key, String& out) {
  int k = s.indexOf(String("\"") + key + "\"");
  if (k < 0) return false;
  int q1 = s.indexOf('"', s.indexOf(':', k) + 1);
  int q2 = s.indexOf('"', q1 + 1);
  if (q1 < 0 || q2 < 0) return false;
  out = s.substring(q1 + 1, q2);
  return true;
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

void recordResult(uint8_t state, uint8_t progress) {
  g_prefs.putUChar("lastResult", state);
  g_prefs.putUChar("lastProg", progress);
}

void runOtaBoot() {
  otascreen::show();
  otascreen::setStatus("連接 Wi-Fi...");

  String ssid = g_prefs.getString("ssid", "");
  String pass = g_prefs.getString("pass", "");
  if (ssid.isEmpty() || !joinWifi(ssid, pass, kJoinTimeoutMs)) {
    otascreen::setStatus("Wi-Fi 連接失敗");
    recordResult(kOtaFail, 0);
    delay(2500);
    ESP.restart();
  }

  otascreen::setStatus("檢查更新...");
  String manifest = fetchManifest();
  uint32_t major = 0, minor = 0;
  String url;
  if (manifest.isEmpty() || !jsonUint(manifest, "major", major) ||
      !jsonUint(manifest, "minor", minor) || !jsonString(manifest, "url", url)) {
    otascreen::setStatus("讀取更新資訊失敗");
    recordResult(kOtaFail, 0);
    delay(2500);
    ESP.restart();
  }
  if (major < FW_MAJOR || (major == FW_MAJOR && minor <= FW_MINOR)) {
    otascreen::setStatus("已是最新版本");
    recordResult(kOtaOk, 100);
    delay(2500);
    ESP.restart();
  }

  otascreen::setStatus("下載 firmware...");
  esp_http_client_config_t http = {};
  http.url = url.c_str();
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
  esp_err_t err;
  while ((err = esp_https_ota_perform(handle)) == ESP_ERR_HTTPS_OTA_IN_PROGRESS) {
    if (total > 0) {
      int done = esp_https_ota_get_image_len_read(handle);
      otascreen::setProgress((uint8_t)(done * 100 / total));
    }
    lv_timer_handler();  // keep the progress bar painting
  }
  bool ok = (err == ESP_OK) && esp_https_ota_is_complete_data_received(handle) &&
            (esp_https_ota_finish(handle) == ESP_OK);
  if (!ok) {
    if (err != ESP_OK) esp_https_ota_abort(handle);
    otascreen::setStatus("更新失敗 — 維持原版本");
    recordResult(kOtaFail, g_progress);
    delay(2500);
    ESP.restart();
  }
  otascreen::setStatus("更新完成，重啟中...");
  otascreen::setProgress(100);
  recordResult(kOtaOk, 100);
  delay(1500);
  ESP.restart();
}

}  // namespace

void startScan() {
  if (g_scanTask) return;  // already scanning
  g_scanReady = false;
  g_scanCount = 0;
  WiFi.mode(WIFI_STA);
  xTaskCreatePinnedToCore(scanTask, "wifiscan", 4096, nullptr, 1, &g_scanTask, 1);
}

size_t fillScan(uint8_t* out, size_t cap) {
  size_t off = 0;
  if (cap < 3) return 0;
  out[off++] = 3;                       // ver
  out[off++] = g_scanReady ? 1 : 0;     // 1 = results ready, 0 = still scanning
  out[off++] = g_scanReady ? g_scanCount : 0;
  if (!g_scanReady) return off;
  for (uint8_t i = 0; i < g_scanCount; i++) {
    uint8_t len = strlen(g_scanSsids[i]);
    if (off + 1 + len > cap) break;
    out[off++] = len;
    memcpy(out + off, g_scanSsids[i], len);
    off += len;
  }
  return off;
}

void begin() {
  g_prefs.begin("wifi", false);
  // Surface last boot's OTA outcome via WifiStatus
  uint8_t last = g_prefs.getUChar("lastResult", 0);
  if (last == kOtaOk || last == kOtaFail) {
    g_state = last;
    g_progress = g_prefs.getUChar("lastProg", 0);
    g_prefs.remove("lastResult");
    g_prefs.remove("lastProg");
  } else {
    g_state = hasCreds() ? kStored : kUnconfigured;
  }

  if (g_prefs.getUChar("pending", 0) == 2) {
    // One-shot: clear FIRST so a crash mid-OTA reboots into normal BLE mode.
    g_prefs.remove("pending");
    log_i("net-mode boot: OTA pending, BLE stays off");
    runOtaBoot();  // never returns
  }
}

bool handleConfig(const uint8_t* data, size_t len) {
  if (len < 4 || data[0] != 3) return false;
  uint8_t action = data[1];
  uint8_t ssidLen = data[2];
  uint8_t passLen = data[3];
  if (ssidLen > 32 || passLen > 63 || len < (size_t)4 + ssidLen + passLen) return false;

  String ssid((const char*)data + 4, ssidLen);
  String pass((const char*)data + 4 + ssidLen, passLen);

  switch (action) {
    case 1:  // store + live join test + NTP
      if (ssidLen > 0) {
        g_prefs.putString("ssid", ssid);
        g_prefs.putString("pass", pass);
      }
      if (!hasCreds()) return false;
      startLiveJoin();
      return true;
    case 2:  // OTA: arm + reboot into net-mode
      if (ssidLen > 0) {
        g_prefs.putString("ssid", ssid);
        g_prefs.putString("pass", pass);
      }
      if (!hasCreds()) return false;
      g_prefs.putUChar("pending", 2);
      setState(kRebootForOta);
      g_rebootAtMs = millis() + 1500;  // let the notify go out first
      return true;
    case 3:  // forget credentials
      g_prefs.remove("ssid");
      g_prefs.remove("pass");
      setState(kUnconfigured);
      return true;
    case 4:  // join + NTP only (don't overwrite stored creds)
      if (!hasCreds() && ssidLen == 0) return false;
      if (ssidLen > 0 && !hasCreds()) {
        g_prefs.putString("ssid", ssid);
        g_prefs.putString("pass", pass);
      }
      startLiveJoin();
      return true;
    case 5:  // 家用: enable autonomous data fetch (store creds if provided)
      if (ssidLen > 0) {
        g_prefs.putString("ssid", ssid);
        g_prefs.putString("pass", pass);
      }
      netdata::setHomeMode(true);
      return true;
    case 6:  // 車用: disable autonomous data fetch (phone is the bridge)
      netdata::setHomeMode(false);
      return true;
    case 7:  // scan nearby WiFi (app reads the list from UUID_WIFISCAN)
      startScan();
      return true;
    default:
      return false;
  }
}

void fillStatus(uint8_t out[12]) {
  out[0] = 3;  // ver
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
  out[11] = (hasCreds() ? 0x01 : 0) | (g_ntpThisBoot ? 0x02 : 0);
}

bool consumeDirty() {
  if (!g_dirty) return false;
  g_dirty = false;
  return true;
}

void tick() {
  if (g_rebootAtMs != 0 && millis() >= g_rebootAtMs) {
    ESP.restart();
  }
}

}  // namespace wifiota
