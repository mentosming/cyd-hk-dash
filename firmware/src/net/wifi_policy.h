#pragma once
// Pure-logic WiFi/OTA policy, UTF-8 bounds checking, and target-guarded OTA
// manifest parsing. Zero Arduino/FreeRTOS dependencies so it compiles cleanly
// in both ESP32 firmware builds and `pio test -e native`.
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>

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
  kHeapLow = 12,      // live join / scan refused due to low heap
};

// WifiStatus.fail_reason codes (byte 3 of WifiStatus)
enum FailReason : uint8_t {
  kFailNone = 0,
  kFailOtaUnsupportedTarget = 1,  // board has no published OTA target yet (e.g. S3)
  kFailOtaTargetMismatch = 2,     // manifest board/target does not match this board
  kFailHomeUnsupported = 3,       // Home mode requires PSRAM (not supported on CYD)
};

constexpr uint8_t kWifiConfigVersion = 3;
constexpr size_t kMaxSsidBytes = 32;
constexpr size_t kMaxPassBytes = 63;
constexpr size_t kWifiConfigHeaderBytes = 4;
constexpr size_t kWifiConfigMaxBytes = kWifiConfigHeaderBytes + kMaxSsidBytes + kMaxPassBytes;

// Copy UTF-8 bytes into `dst` (capacity `dstCap` including NUL) without
// overflowing or splitting a multi-byte UTF-8 code point. Returns bytes written
// excluding the trailing NUL.
inline size_t utf8SafeCopy(char* dst, size_t dstCap, const char* src, size_t srcLen) {
  if (!dst || dstCap == 0) return 0;
  if (!src || srcLen == 0) {
    dst[0] = '\0';
    return 0;
  }
  const size_t maxBytes = dstCap - 1;
  size_t i = 0;
  while (i < srcLen) {
    unsigned char c = static_cast<unsigned char>(src[i]);
    size_t seq = 1;
    if (c < 0x80) seq = 1;
    else if ((c & 0xE0) == 0xC0) seq = 2;
    else if ((c & 0xF0) == 0xE0) seq = 3;
    else if ((c & 0xF8) == 0xF0) seq = 4;
    else seq = 1;  // invalid lead/continuation byte: copy/bound conservatively
    if (i + seq > srcLen) break;  // incomplete trailing sequence in input
    if (i + seq > maxBytes) break;
    memcpy(dst + i, src + i, seq);
    i += seq;
  }
  dst[i] = '\0';
  return i;
}

inline size_t utf8SafeCopy(char* dst, size_t dstCap, const char* src) {
  return utf8SafeCopy(dst, dstCap, src, src ? strlen(src) : 0);
}

// Build a v3 WifiConfig payload after checking exact UTF-8 byte lengths and
// output buffer capacity BEFORE any copy. Rejects empty SSID when requireSsid
// is true, oversized SSID (>32B), oversized password (>63B), or small buffer.
inline bool buildWifiConfigPayload(uint8_t action, const char* ssid, const char* pass,
                                   uint8_t* out, size_t outCap, size_t& outLen,
                                   bool requireSsid = true) {
  outLen = 0;
  if (!out || !ssid || !pass) return false;
  const size_t ssidLen = strlen(ssid);
  const size_t passLen = strlen(pass);
  if (requireSsid && ssidLen == 0) return false;
  if (ssidLen > kMaxSsidBytes || passLen > kMaxPassBytes) return false;
  const size_t total = kWifiConfigHeaderBytes + ssidLen + passLen;
  if (outCap < total) return false;

  out[0] = kWifiConfigVersion;
  out[1] = action;
  out[2] = static_cast<uint8_t>(ssidLen);
  out[3] = static_cast<uint8_t>(passLen);
  if (ssidLen > 0) memcpy(out + kWifiConfigHeaderBytes, ssid, ssidLen);
  if (passLen > 0) memcpy(out + kWifiConfigHeaderBytes + ssidLen, pass, passLen);
  outLen = total;
  return true;
}

// ---- WiFi ownership & mode-aware action policy ------------------------------

struct OwnershipState {
  bool homeSupported = false;    // true on S3 (BOARD_HAS_PSRAM), false on CYD
  bool otaSupported = false;     // true on CYD, false on S3 until per-board OTA exists
  bool homeEnabled = false;      // persisted 家用 mode preference
  bool hasCreds = false;         // stored WiFi credentials exist in NVS
  bool homeRadioActive = false;  // net_data currently owns WiFi STA
  bool tempScanActive = false;   // wifi_ota manual scan running
  bool tempJoinActive = false;   // wifi_ota Car-mode live join running
};

struct ActionPlan {
  bool accepted = false;
  bool saveCreds = false;
  bool clearCreds = false;
  bool setHomeEnabled = false;
  bool targetHomeEnabled = false;
  bool wakeHome = false;
  bool credsChanged = false;
  bool requestHomeNtp = false;
  bool cancelTempJoin = false;
  bool startTempJoin = false;
  bool useInlineCreds = false;  // action 4 with inline creds when stored creds already exist
  bool startScan = false;
  bool armOta = false;
  bool setStatus = false;
  State nextState = kUnconfigured;
  uint8_t failReason = kFailNone;
  bool clearLinkInfo = false;  // zero out rssi/ip when disconnecting or unconfiguring
};

// Pure decision function for WifiConfig actions 1..7.
inline ActionPlan planWifiAction(const OwnershipState& s, uint8_t action, size_t ssidLen,
                                 size_t passLen) {
  ActionPlan p{};
  if (ssidLen > kMaxSsidBytes || passLen > kMaxPassBytes) return p;

  switch (action) {
    case 1: {  // store + join + NTP (Car: temp join; Home: reconfigure home worker)
      const bool willHaveCreds = (ssidLen > 0) || s.hasCreds;
      if (!willHaveCreds) return p;
      p.saveCreds = (ssidLen > 0);
      p.credsChanged = (ssidLen > 0);
      if (s.homeSupported && s.homeEnabled) {
        p.cancelTempJoin = s.tempJoinActive;
        p.wakeHome = true;
        if (ssidLen > 0 || !s.homeRadioActive) {
          p.setStatus = true;
          p.nextState = kJoining;
          p.clearLinkInfo = true;
        }
      } else {
        p.startTempJoin = true;
      }
      p.accepted = true;
      return p;
    }

    case 2: {  // OTA: arm + reboot into net-mode (CYD only until S3 OTA releases exist)
      if (!s.otaSupported) {
        p.setStatus = true;
        p.nextState = kOtaFail;
        p.failReason = kFailOtaUnsupportedTarget;
        p.accepted = false;
        return p;
      }
      const bool willHaveCreds = (ssidLen > 0) || s.hasCreds;
      if (!willHaveCreds) return p;
      p.saveCreds = (ssidLen > 0);
      p.armOta = true;
      p.setStatus = true;
      p.nextState = kRebootForOta;
      p.accepted = true;
      return p;
    }

    case 3: {  // forget credentials
      p.clearCreds = true;
      p.credsChanged = true;
      p.cancelTempJoin = s.tempJoinActive;
      p.wakeHome = s.homeSupported && (s.homeEnabled || s.homeRadioActive);
      p.setStatus = true;
      p.nextState = kUnconfigured;
      p.clearLinkInfo = true;
      p.accepted = true;
      return p;
    }

    case 4: {  // join + NTP only (don't overwrite already-stored creds)
      if (!s.hasCreds && ssidLen == 0) return p;
      const bool firstSave = (ssidLen > 0 && !s.hasCreds);
      p.saveCreds = firstSave;
      p.credsChanged = firstSave;
      if (s.homeSupported && s.homeEnabled) {
        p.cancelTempJoin = s.tempJoinActive;
        p.wakeHome = true;
        p.requestHomeNtp = true;
        if (firstSave || !s.homeRadioActive) {
          p.setStatus = true;
          p.nextState = kJoining;
          p.clearLinkInfo = true;
        }
      } else {
        p.startTempJoin = true;
        p.useInlineCreds = (ssidLen > 0 && s.hasCreds);
      }
      p.accepted = true;
      return p;
    }

    case 5: {  // 家用: enable autonomous data fetch (S3/PSRAM only)
      if (!s.homeSupported) {
        p.accepted = false;
        return p;
      }
      const bool willHaveCreds = (ssidLen > 0) || s.hasCreds;
      p.saveCreds = (ssidLen > 0);
      p.credsChanged = (ssidLen > 0);
      p.setHomeEnabled = true;
      p.targetHomeEnabled = true;
      p.cancelTempJoin = s.tempJoinActive;
      if (willHaveCreds) {
        p.wakeHome = true;
        if (ssidLen > 0 || !s.homeEnabled || !s.homeRadioActive) {
          p.setStatus = true;
          p.nextState = kJoining;
          p.clearLinkInfo = true;
        }
      } else {
        p.setStatus = true;
        p.nextState = kUnconfigured;
        p.clearLinkInfo = true;
      }
      p.accepted = true;
      return p;
    }

    case 6: {  // 車用: disable autonomous data fetch (phone is the bridge)
      if (s.homeSupported) {
        p.setHomeEnabled = true;
        p.targetHomeEnabled = false;
        p.wakeHome = s.homeEnabled || s.homeRadioActive;
        if (s.homeEnabled || s.homeRadioActive) {
          p.setStatus = true;
          p.nextState = s.hasCreds ? kStored : kUnconfigured;
          p.clearLinkInfo = true;
        }
      }
      p.accepted = true;
      return p;
    }

    case 7: {  // scan nearby WiFi
      p.startScan = true;
      p.accepted = true;
      return p;
    }

    default:
      return p;
  }
}

// Serialization + heap guard decisions for manual scan and Car-mode live join.
enum class TempOpDecision : uint8_t {
  kStart = 0,
  kAlreadyRunning = 1,
  kBusyOtherOp = 2,
  kHeapLow = 3,
};

inline TempOpDecision decideTempScan(const OwnershipState& s, bool checkHeapGuard, bool heapOk) {
  if (s.tempScanActive) return TempOpDecision::kAlreadyRunning;
  if (s.tempJoinActive) return TempOpDecision::kBusyOtherOp;
  if (checkHeapGuard && !heapOk) return TempOpDecision::kHeapLow;
  return TempOpDecision::kStart;
}

inline TempOpDecision decideTempJoin(const OwnershipState& s, bool checkHeapGuard, bool heapOk) {
  if (s.tempJoinActive) return TempOpDecision::kAlreadyRunning;
  if (s.tempScanActive) return TempOpDecision::kBusyOtherOp;
  if (checkHeapGuard && !heapOk) return TempOpDecision::kHeapLow;
  return TempOpDecision::kStart;
}

// After a temporary scan or Car-mode live join finishes, only shut WiFi off if
// S3 Home mode is NOT actively owning or requesting the radio.
inline bool shouldShutWifiOffAfterTempOp(const OwnershipState& s) {
  if (s.homeRadioActive) return false;
  if (s.homeSupported && s.homeEnabled && s.hasCreds) return false;
  return true;
}

// When Home mode stops or loses credentials, only shut WiFi off if no manual
// temporary scan or Car-mode join currently owns the radio.
inline bool shouldShutWifiOffWhenHomeStops(const OwnershipState& s) {
  return !s.tempScanActive && !s.tempJoinActive;
}

// ---- Target-guarded OTA manifest parser -------------------------------------

struct OtaManifest {
  uint32_t major = 0;
  uint32_t minor = 0;
  char url[256] = {};
  char board[32] = {};
  bool hasBoard = false;
};

namespace detail {

inline const char* findJsonValue(const char* json, const char* key) {
  if (!json || !key || !key[0]) return nullptr;
  const size_t klen = strlen(key);
  const char* p = json;
  while ((p = strchr(p, '"')) != nullptr) {
    ++p;
    if (strncmp(p, key, klen) == 0 && p[klen] == '"') {
      const char* q = p + klen + 1;
      while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') ++q;
      if (*q == ':') {
        ++q;
        while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') ++q;
        return q;
      }
    }
    while (*p && *p != '"') {
      if (*p == '\\' && p[1]) ++p;
      ++p;
    }
    if (*p == '"') ++p;
  }
  return nullptr;
}

inline bool parseJsonUint(const char* json, const char* key, uint32_t& out) {
  const char* v = findJsonValue(json, key);
  if (!v || *v < '0' || *v > '9') return false;
  char* end = nullptr;
  unsigned long val = strtoul(v, &end, 10);
  if (end == v) return false;
  out = static_cast<uint32_t>(val);
  return true;
}

inline bool parseJsonString(const char* json, const char* key, char* out, size_t outCap) {
  if (!out || outCap == 0) return false;
  const char* v = findJsonValue(json, key);
  if (!v || *v != '"') return false;
  ++v;
  const char* end = strchr(v, '"');
  if (!end) return false;
  const size_t n = static_cast<size_t>(end - v);
  if (n >= outCap) return false;  // never silently truncate URLs or board IDs
  memcpy(out, v, n);
  out[n] = '\0';
  return true;
}

}  // namespace detail

// Parse an OTA manifest JSON string and enforce target board compatibility.
// - Legacy CYD manifests have no "board"/"target" field; accepted ONLY when
//   `allowLegacyUntargeted` is true.
// - If a "board" or "target" field is present, it MUST exactly match
//   `expectedBoard` (e.g. "cyd" or "s3").
inline bool parseOtaManifest(const char* json, const char* expectedBoard,
                             bool allowLegacyUntargeted, OtaManifest& out,
                             uint8_t& failReason) {
  out = OtaManifest{};
  failReason = kFailNone;
  if (!json || !json[0] || !expectedBoard || !expectedBoard[0]) return false;

  if (!detail::parseJsonUint(json, "major", out.major) ||
      !detail::parseJsonUint(json, "minor", out.minor) ||
      !detail::parseJsonString(json, "url", out.url, sizeof(out.url))) {
    return false;
  }
  if (strncmp(out.url, "https://", 8) != 0 || out.url[8] == '\0') return false;

  if (detail::parseJsonString(json, "board", out.board, sizeof(out.board)) ||
      detail::parseJsonString(json, "target", out.board, sizeof(out.board))) {
    out.hasBoard = true;
    if (strcmp(out.board, expectedBoard) != 0) {
      failReason = kFailOtaTargetMismatch;
      return false;
    }
  } else if (!allowLegacyUntargeted) {
    failReason = kFailOtaTargetMismatch;
    return false;
  }
  return true;
}

inline bool isOtaNewer(uint32_t major, uint32_t minor, uint32_t curMajor, uint32_t curMinor) {
  return major > curMajor || (major == curMajor && minor > curMinor);
}

}  // namespace wifiota
