// 潮汐 small card — next high/low + height
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* event[2];
  lv_obj_t* time[2];
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "潮汐");
  lv_obj_set_pos(title, 10, 6);
  for (int i = 0; i < 2; i++) {
    c->event[i] = makeLabel(card, &font_cjk_16, COL_TEXT, i == 0 ? "高" : "低");
    lv_obj_set_pos(c->event[i], 10, 26 + i * 22);
    c->time[i] = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
    lv_obj_set_pos(c->time[i], 52, 26 + i * 22);
  }
  return c;
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardTide, c->inst);
  if (!w || w->len < 8) {
    for (int i = 0; i < 2; i++) lv_label_set_text(c->time[i], "");
    return;
  }
  for (int i = 0; i < 2; i++) {
    uint8_t kind = w->payload[i * 4];
    uint16_t min_of_day = w->payload[i * 4 + 1] | (w->payload[i * 4 + 2] << 8);
    uint8_t height = w->payload[i * 4 + 3];
    lv_label_set_text(c->event[i], kind == 0 ? "高" : "低");
    // ≥1440 = tomorrow's event; show the wall-clock time either way
    uint16_t mod = min_of_day % 1440;
    lv_label_set_text_fmt(c->time[i], "%s%02u:%02u %u.%um",
                          min_of_day >= 1440 ? "明日" : "", (unsigned)(mod / 60),
                          (unsigned)(mod % 60), (unsigned)(height / 10),
                          (unsigned)(height % 10));
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTideDef = {proto::kCardTide, false, "潮汐", "潮汐", create, update, destroy};

}  // namespace ui
