// 急症室等候 small card — hospital name (CardLabels) + HA topWait band.
// Payload (2B): u8 wait_band 1..7 (醫管局「約1小時」..「超過8小時」, 0 NA), u8 flags.
#include "../ui_internal.h"

namespace ui {
namespace {

// HA topWait vocabulary, index = band
const char* kBand[8] = {"--",      "約1小時", "逾1小時", "逾2小時",
                        "逾3小時", "逾4小時", "逾6小時", "逾8小時"};

struct Ctx {
  uint8_t inst;
  lv_obj_t* name;
  lv_obj_t* wait;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "急症室等候");
  lv_obj_set_pos(title, 10, 6);
  c->name = makeLabel(card, &font_cjk_16, COL_TEXT, "未設定");
  lv_obj_set_pos(c->name, 10, 26);
  lv_obj_set_width(c->name, 160);
  lv_label_set_long_mode(c->name, LV_LABEL_LONG_DOT);
  c->wait = makeLabel(card, &font_cjk_20, COL_TEXT_DIM, "--");
  lv_obj_align(c->wait, LV_ALIGN_RIGHT_MID, -10, 0);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardHospital, c->inst);
  if (w && w->label[0] != '\0') lv_label_set_text(c->name, w->label);
  if (!w || w->len < 2 || w->payload[0] > 7) {
    lv_label_set_text(c->wait, "--");
    lv_obj_set_style_text_color(c->wait, C(COL_TEXT_DIM), 0);
    return;
  }
  uint8_t band = w->payload[0];
  lv_label_set_text(c->wait, kBand[band]);
  // colour cue: short waits green, mid amber, long red
  uint32_t col = band <= 2 ? COL_GREEN : (band <= 4 ? COL_AMBER : COL_RED);
  lv_obj_set_style_text_color(c->wait, C(band == 0 ? COL_TEXT_DIM : col), 0);
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardHospitalDef = {proto::kCardHospital, false, "急症室", "急症",
                                  create, update, destroy};

}  // namespace ui
