// 空氣質素 small card — AQHI bands 1-11 (general + roadside)
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* general;
  lv_obj_t* roadside;
  lv_obj_t* risk;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "空氣質素");
  lv_obj_set_pos(title, 10, 6);
  lv_obj_t* lbl_gen = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "一般");
  lv_obj_set_pos(lbl_gen, 10, 26);
  c->general = makeLabel(card, &lv_font_montserrat_20, COL_TEXT, "--");
  lv_obj_set_pos(c->general, 52, 22);
  lv_obj_t* lbl_road = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "路邊");
  lv_obj_set_pos(lbl_road, 10, 48);
  c->roadside = makeLabel(card, &lv_font_montserrat_20, COL_TEXT, "--");
  lv_obj_set_pos(c->roadside, 52, 44);
  c->risk = makeLabel(card, &font_cjk_16, COL_RED, "");
  lv_obj_align(c->risk, LV_ALIGN_RIGHT_MID, -10, 0);
  return c;
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardAQHI, c->inst);
  if (!w || w->len < 4) {
    lv_label_set_text(c->general, "--");
    lv_label_set_text(c->roadside, "--");
    lv_label_set_text(c->risk, "");
    return;
  }
  uint8_t gen = w->payload[0];
  uint8_t road = w->payload[1];
  uint8_t risk = w->payload[2];
  if (gen > 0 && gen <= 11) lv_label_set_text_fmt(c->general, "%u", (unsigned)gen);
  else lv_label_set_text(c->general, "--");
  if (road > 0 && road <= 11) lv_label_set_text_fmt(c->roadside, "%u", (unsigned)road);
  else lv_label_set_text(c->roadside, "--");
  if (risk >= 1 && risk <= 5) lv_label_set_text_fmt(c->risk, "風險%u", (unsigned)risk);
  else lv_label_set_text(c->risk, "");
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardAQHIDef = {proto::kCardAQHI, false, "空氣", "空氣", create, update, destroy};

}  // namespace ui
