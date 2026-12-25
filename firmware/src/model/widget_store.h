#pragma once
// Board-side store of the latest data + label per configured widget card,
// keyed by (card type, instance). Fixed capacity (kMaxWidgetInstances), plain
// value semantics (lives inside AppState and is copied by snapshot()).
// Pure logic — no Arduino dependencies — so it compiles in the native tests.
#include <cstdint>

#include "../ble/protocol.h"

struct WidgetEntry {
  uint8_t type = proto::kCardNone;  // kCardNone = free slot
  uint8_t inst = 0;
  uint8_t len = 0;                              // payload bytes (0 = no data yet)
  uint8_t payload[proto::kWidgetPayloadMax] = {};
  char label[proto::kCardLabelMax + 1] = {};    // NUL-terminated UTF-8 ("" = none)
  char params[proto::kCardParamMax + 1] = {};   // home-mode fetch params ("" = none)
  uint32_t receivedMs = 0;                      // data arrival, millis(); 0 = never
};

class WidgetStore {
 public:
  // Store/replace a data record. Returns false when the store is full and the
  // key is new (the phone never references more than kMaxWidgetInstances cards).
  bool upsertData(uint8_t type, uint8_t inst, const uint8_t* payload, uint8_t len,
                  uint32_t nowMs);
  // Store/replace a display label for a card. Same capacity rule.
  bool upsertLabel(uint8_t type, uint8_t inst, const char* label);
  // Store/replace home-mode fetch params for a card. Same capacity rule.
  bool upsertParams(uint8_t type, uint8_t inst, const char* params);
  // nullptr when no entry exists for the key.
  const WidgetEntry* find(uint8_t type, uint8_t inst) const;
  // After restoring from NVS: receivedMs values are from a previous power
  // cycle — rebase every entry that has data onto the current clock.
  void markLoaded(uint32_t nowMs);
  void clear();

  // Iterate all slots (home mode scans these for cards with fetch params).
  const WidgetEntry* begin() const { return entries_; }
  const WidgetEntry* end() const { return entries_ + proto::kMaxWidgetInstances; }

 private:
  WidgetEntry entries_[proto::kMaxWidgetInstances];
  WidgetEntry* slotFor(uint8_t type, uint8_t inst);  // existing match or a free slot
};
