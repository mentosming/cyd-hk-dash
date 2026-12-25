#include "widget_store.h"

#include <cstring>

WidgetEntry* WidgetStore::slotFor(uint8_t type, uint8_t inst) {
  WidgetEntry* free_ = nullptr;
  for (auto& e : entries_) {
    if (e.type == type && e.inst == inst) return &e;
    if (e.type == proto::kCardNone && free_ == nullptr) free_ = &e;
  }
  return free_;
}

bool WidgetStore::upsertData(uint8_t type, uint8_t inst, const uint8_t* payload, uint8_t len,
                             uint32_t nowMs) {
  if (type == proto::kCardNone || len > proto::kWidgetPayloadMax) return false;
  WidgetEntry* e = slotFor(type, inst);
  if (!e) return false;
  e->type = type;
  e->inst = inst;
  e->len = len;
  memcpy(e->payload, payload, len);
  e->receivedMs = nowMs | 1;  // non-zero: "have data"
  return true;
}

bool WidgetStore::upsertLabel(uint8_t type, uint8_t inst, const char* label) {
  if (type == proto::kCardNone) return false;
  WidgetEntry* e = slotFor(type, inst);
  if (!e) return false;
  e->type = type;
  e->inst = inst;
  strncpy(e->label, label, proto::kCardLabelMax);
  e->label[proto::kCardLabelMax] = '\0';
  return true;
}

bool WidgetStore::upsertParams(uint8_t type, uint8_t inst, const char* params) {
  if (type == proto::kCardNone) return false;
  WidgetEntry* e = slotFor(type, inst);
  if (!e) return false;
  e->type = type;
  e->inst = inst;
  strncpy(e->params, params, proto::kCardParamMax);
  e->params[proto::kCardParamMax] = '\0';
  return true;
}

const WidgetEntry* WidgetStore::find(uint8_t type, uint8_t inst) const {
  for (const auto& e : entries_) {
    if (e.type == type && e.inst == inst) return &e;
  }
  return nullptr;
}

void WidgetStore::markLoaded(uint32_t nowMs) {
  for (auto& e : entries_) {
    if (e.type != proto::kCardNone && e.len > 0) e.receivedMs = nowMs | 1;
  }
}

void WidgetStore::clear() {
  for (auto& e : entries_) e = WidgetEntry{};
}
