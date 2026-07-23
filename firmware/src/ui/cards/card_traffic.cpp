// 特別交通消息 small card — cycles through every active incident. Instance 0's
// payload = {total_count, pushed_count}; each incident's headline is the label
// on instances 0..pushed-1 (CardLabels, board-glyph-filtered + truncated by the
// phone). Rotates one headline every ~4.5s so all N can be read. 0 → 正常.
#include <Arduino.h>

#include "../ui_internal.h"

namespace ui {
namespace {

constexpr uint32_t kRotateMs = 8000;  // dwell long enough to scroll a full headline

struct Ctx {
  uint8_t idx;
  uint32_t lastMs;
  lv_obj_t* count;
  lv_obj_t* text;
};

void* create(lv_obj_t* card, uint8_t) {
  Ctx* c = new Ctx();
  c->idx = 0;
  c->lastMs = 0;

  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "特別交通消息");
  lv_obj_set_pos(title, 10, 6);

  // Count sits on the title row (top-right) so the headline gets the full width.
  c->count = makeLabel(card, &font_cjk_20, COL_AMBER, "");
  lv_obj_align(c->count, LV_ALIGN_TOP_RIGHT, -10, 4);

  // Full-width headline that scrolls (marquee) when it overflows, so the whole
  // message can be read one incident at a time.
  c->text = makeLabel(card, &font_cjk_16, COL_TEXT, "載入中…");
  lv_obj_set_pos(c->text, 10, 30);
  lv_obj_set_width(c->text, lv_pct(94));
  lv_label_set_long_mode(c->text, LV_LABEL_LONG_SCROLL_CIRCULAR);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* base = s.widgets.find(proto::kCardTrafficNews, 0);
  if (!base || base->len < 1) {
    lv_label_set_text(c->count, "");
    lv_obj_set_style_text_color(c->text, C(COL_TEXT_DIM), 0);
    lv_label_set_text(c->text, "載入中…");
    return;
  }
  uint8_t total = base->payload[0];
  uint8_t pushed = base->len >= 2 ? base->payload[1] : 1;
  if (pushed < 1) pushed = 1;

  if (total == 0) {
    lv_obj_set_style_text_color(c->count, C(COL_GREEN), 0);
    lv_label_set_text(c->count, "正常");
    lv_obj_set_style_text_color(c->text, C(COL_TEXT_DIM), 0);
    lv_label_set_text(c->text, "冇特別交通消息");
    c->idx = 0;
    return;
  }

  lv_obj_set_style_text_color(c->count, C(COL_AMBER), 0);
  lv_label_set_text_fmt(c->count, "%u宗", (unsigned)total);

  // Rotate through the pushed incidents so all can be read at a glance.
  uint32_t nowMs = millis();
  if (nowMs - c->lastMs >= kRotateMs) {
    c->idx = (c->idx + 1) % pushed;
    c->lastMs = nowMs;
  }
  if (c->idx >= pushed) c->idx = 0;

  const WidgetEntry* w = s.widgets.find(proto::kCardTrafficNews, c->idx);
  lv_obj_set_style_text_color(c->text, C(COL_TEXT), 0);
  if (w && w->label[0]) {
    if (pushed > 1)
      lv_label_set_text_fmt(c->text, "%u/%u %s", (unsigned)(c->idx + 1), (unsigned)pushed, w->label);
    else
      lv_label_set_text(c->text, w->label);
  } else {
    lv_label_set_text(c->text, "有交通消息");
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTrafficNewsDef = {proto::kCardTrafficNews, false, "特別交通消息",
                                     "路面", create, update, destroy};

}  // namespace ui
