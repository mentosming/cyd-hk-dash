// 特別交通消息 small card — active-incident count (payload[0]) + newest headline
// (CardLabels, truncated to ~13 CJK by the phone). 0 incidents shows 正常.
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* count;
  lv_obj_t* text;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;

  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "特別交通消息");
  lv_obj_set_pos(title, 10, 6);

  c->text = makeLabel(card, &font_cjk_16, COL_TEXT, "載入中…");
  lv_obj_set_pos(c->text, 10, 28);
  lv_obj_set_width(c->text, lv_pct(62));
  lv_label_set_long_mode(c->text, LV_LABEL_LONG_DOT);

  c->count = makeLabel(card, &font_cjk_20, COL_AMBER, "");
  lv_obj_align(c->count, LV_ALIGN_RIGHT_MID, -10, 0);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardTrafficNews, c->inst);
  if (!w || w->len < 1) {
    lv_label_set_text(c->count, "");
    lv_label_set_text(c->text, "載入中…");
    lv_obj_set_style_text_color(c->text, C(COL_TEXT_DIM), 0);
    return;
  }
  uint8_t count = w->payload[0];
  if (count == 0) {
    lv_obj_set_style_text_color(c->count, C(COL_GREEN), 0);
    lv_label_set_text(c->count, "正常");
    lv_label_set_text(c->text, "冇特別交通消息");
    lv_obj_set_style_text_color(c->text, C(COL_TEXT_DIM), 0);
  } else {
    lv_obj_set_style_text_color(c->count, C(COL_AMBER), 0);
    lv_label_set_text_fmt(c->count, "%u宗", (unsigned)count);
    lv_label_set_text(c->text, w->label[0] ? w->label : "有交通消息");
    lv_obj_set_style_text_color(c->text, C(COL_TEXT), 0);
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTrafficNewsDef = {proto::kCardTrafficNews, false, "特別交通消息",
                                     "路面", create, update, destroy};

}  // namespace ui
