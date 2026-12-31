// 恒生指數 small card — level × 100 + change in bp
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* level;
  lv_obj_t* change;
  lv_obj_t* status;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "恒指");
  lv_obj_set_pos(title, 10, 6);
  c->level = makeLabel(card, &lv_font_montserrat_20, COL_TEXT, "");
  lv_obj_set_pos(c->level, 10, 26);
  c->change = makeLabel(card, &lv_font_montserrat_14, COL_TEXT_DIM, "");
  lv_obj_set_pos(c->change, 10, 48);
  c->status = makeLabel(card, &font_cjk_16, COL_AMBER, "");
  lv_obj_align(c->status, LV_ALIGN_RIGHT_MID, -10, 0);
  return c;
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardHSI, c->inst);
  if (!w || w->len < 7) {
    lv_label_set_text(c->level, "");
    lv_label_set_text(c->change, "");
    lv_label_set_text(c->status, "");
    return;
  }
  uint32_t level = w->payload[0] | (w->payload[1] << 8) | (w->payload[2] << 16) |
                   (w->payload[3] << 24);
  int16_t change = (int16_t)(w->payload[4] | (w->payload[5] << 8));
  uint8_t flags = w->payload[6];
  if (level > 0) {
    lv_label_set_text_fmt(c->level, "%lu", (unsigned long)(level / 100));
  } else {
    lv_label_set_text(c->level, "--");
  }
  if (change != 0) {
    // change is in basis points vs previous close → percent with 2dp
    int abs_bp = change < 0 ? -change : change;
    lv_label_set_text_fmt(c->change, "%s%d.%02d%%", change > 0 ? "+" : "-", abs_bp / 100,
                          abs_bp % 100);
    lv_obj_set_style_text_color(c->change, C(change > 0 ? COL_GREEN : COL_RED), 0);
  } else {
    lv_label_set_text(c->change, "");
  }
  if (flags & 0x02) lv_label_set_text(c->status, "非實時");
  else if (flags & 0x01) lv_label_set_text(c->status, "開市中");
  else lv_label_set_text(c->status, "");
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardHSIDef = {proto::kCardHSI, false, "恒指", "恒指", create, update, destroy};

}  // namespace ui
