// 幹道路線 small card — instance = journey slot (1..12), big minutes.
// Label precedence: CardLabels (v3 WidgetStore) → SlotNames (legacy, NVS) →
// baked default. Converted from the old fixed page_routes.cpp (slots 7-9).
#include "../ui_internal.h"

namespace ui {
namespace {

const char* kSubtitle = "往九龍";

const char* defaultName(uint8_t slot) {
  switch (slot) {
    case 7: return "獅隧";
    case 8: return "大老山";
    case 9: return "青沙";
    default: return "路線";
  }
}

struct Ctx {
  uint8_t slot;
  lv_obj_t* name;
  lv_obj_t* minutes;
  lv_obj_t* arrow;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->slot = (instance >= 1 && instance <= proto::kMaxSlots) ? instance : 7;

  c->name = makeLabel(card, &font_cjk_20, COL_TEXT, defaultName(c->slot));
  lv_obj_set_pos(c->name, 10, 6);
  lv_obj_set_width(c->name, 170);
  lv_label_set_long_mode(c->name, LV_LABEL_LONG_DOT);
  lv_obj_t* sub = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, kSubtitle);
  lv_obj_set_pos(sub, 10, 32);

  lv_obj_t* suffix = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "分鐘");
  lv_obj_align(suffix, LV_ALIGN_RIGHT_MID, -10, 8);

  c->arrow = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_align(c->arrow, LV_ALIGN_RIGHT_MID, -10, -12);

  c->minutes = makeLabel(card, &lv_font_montserrat_40, COL_TEXT_DIM, "--");
  lv_obj_align(c->minutes, LV_ALIGN_RIGHT_MID, -50, 0);
  return c;
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardRoute, c->slot);
  if (w && w->label[0] != '\0') {
    lv_label_set_text(c->name, w->label);
  } else if (s.slotNames[c->slot][0] != '\0') {
    lv_label_set_text(c->name, s.slotNames[c->slot]);
  }
  SlotLookup lk(s);
  setMinutesLabel(c->minutes, lk.mins[c->slot], lk.cols[c->slot], dim, &lv_font_montserrat_40);
  setTrendArrow(c->arrow, lk.mins[c->slot], s.prevMinutes[c->slot]);
  lv_obj_align(c->minutes, LV_ALIGN_RIGHT_MID, -50, 0);
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardRouteDef = {proto::kCardRoute, false, "主要幹道", "幹道",
                               create, update, destroy};

}  // namespace ui
