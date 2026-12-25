// 停車場空位 small card — carpark name (CardLabels) + vacant/total.
// Payload (5B): u16 vacant (0xFFFF NA), u16 total (0 unknown), u8 flags (b0 closed).
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* name;
  lv_obj_t* vacant;
  lv_obj_t* total;
  lv_obj_t* status;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "停車場空位");
  lv_obj_set_pos(title, 10, 6);
  c->name = makeLabel(card, &font_cjk_16, COL_TEXT, "未設定");
  lv_obj_set_pos(c->name, 10, 26);
  lv_obj_set_width(c->name, 150);
  lv_label_set_long_mode(c->name, LV_LABEL_LONG_DOT);

  c->vacant = makeLabel(card, &lv_font_montserrat_28, COL_GREEN, "--");
  lv_obj_align(c->vacant, LV_ALIGN_RIGHT_MID, -46, 0);
  c->total = makeLabel(card, &lv_font_montserrat_14, COL_TEXT_DIM, "");
  lv_obj_align(c->total, LV_ALIGN_RIGHT_MID, -10, 8);
  c->status = makeLabel(card, &font_cjk_16, COL_RED, "");
  lv_obj_align(c->status, LV_ALIGN_RIGHT_MID, -10, -12);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardCarpark, c->inst);
  if (w && w->label[0] != '\0') lv_label_set_text(c->name, w->label);
  if (!w || w->len < 5) {
    lv_label_set_text(c->vacant, "--");
    lv_label_set_text(c->total, "");
    lv_label_set_text(c->status, "");
    return;
  }
  uint16_t vacant = w->payload[0] | (w->payload[1] << 8);
  uint16_t total = w->payload[2] | (w->payload[3] << 8);
  uint8_t flags = w->payload[4];

  if (vacant == 0xFFFF) {
    lv_label_set_text(c->vacant, "--");
    lv_obj_set_style_text_color(c->vacant, C(COL_TEXT_DIM), 0);
  } else {
    lv_label_set_text_fmt(c->vacant, "%u", (unsigned)vacant);
    lv_obj_set_style_text_color(c->vacant, C(vacant == 0 ? COL_RED : COL_GREEN), 0);
  }
  if (total > 0) lv_label_set_text_fmt(c->total, "/%u", (unsigned)total);
  else lv_label_set_text(c->total, "");
  lv_label_set_text(c->status, (flags & 0x01) ? "閂咗" : "");
  lv_obj_align(c->vacant, LV_ALIGN_RIGHT_MID, -46, 0);
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardCarparkDef = {proto::kCardCarpark, false, "泊車", "泊車",
                                 create, update, destroy};

}  // namespace ui
