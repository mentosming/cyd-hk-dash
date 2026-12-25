// 匯率 small card — up to 3 pairs (code + rate × 10000)
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* pair[3];
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "匯率");
  lv_obj_set_pos(title, 10, 6);
  for (int i = 0; i < 3; i++) {
    c->pair[i] = makeLabel(card, &font_cjk_16, COL_TEXT, "");
    lv_obj_set_pos(c->pair[i], 10, 26 + i * 16);
  }
  return c;
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardFX, c->inst);
  for (int i = 0; i < 3; i++) lv_label_set_text(c->pair[i], "");
  if (!w || w->len < 1) return;
  uint8_t count = w->payload[0];
  for (int i = 0; i < count && i < 3 && w->len >= 1 + (i + 1) * 5; i++) {
    uint8_t code = w->payload[1 + i * 5];
    uint32_t rate = w->payload[2 + i * 5] | (w->payload[3 + i * 5] << 8) |
                    (w->payload[4 + i * 5] << 16) | (w->payload[5 + i * 5] << 24);
    static const char* codes[] = {"", "USD", "CNY", "EUR", "GBP", "JPY", "AUD", "SGD", "TWD"};
    if (code < 9 && rate > 0) {
      lv_label_set_text_fmt(c->pair[i], "%s %u.%02u", codes[code], (unsigned)(rate / 10000),
                            (unsigned)((rate % 10000) / 100));
    }
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardFXDef = {proto::kCardFX, false, "匯率", "匯率", create, update, destroy};

}  // namespace ui
