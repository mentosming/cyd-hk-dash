// 泳灘水質 small card — beach name (CardLabels) + EPD grade 1..4.
// Payload (2B): u8 grade (1 良好..4 極差, 0 NA), u8 flags.
#include "../ui_internal.h"

namespace ui {
namespace {

const char* kGrade[5] = {"--", "1級 良好", "2級 一般", "3級 欠佳", "4級 極差"};
const uint32_t kGradeCol[5] = {COL_TEXT_DIM, COL_GREEN, COL_TEXT, COL_AMBER, COL_RED};

struct Ctx {
  uint8_t inst;
  lv_obj_t* name;
  lv_obj_t* grade;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "泳灘水質");
  lv_obj_set_pos(title, 10, 6);
  c->name = makeLabel(card, &font_cjk_16, COL_TEXT, "未設定");
  lv_obj_set_pos(c->name, 10, 26);
  lv_obj_set_width(c->name, 160);
  lv_label_set_long_mode(c->name, LV_LABEL_LONG_DOT);
  c->grade = makeLabel(card, &font_cjk_20, COL_TEXT_DIM, "--");
  lv_obj_align(c->grade, LV_ALIGN_RIGHT_MID, -10, 0);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardBeach, c->inst);
  if (w && w->label[0] != '\0') lv_label_set_text(c->name, w->label);
  uint8_t g = (w && w->len >= 1) ? w->payload[0] : 0;
  if (g > 4) g = 0;
  lv_label_set_text(c->grade, kGrade[g]);
  lv_obj_set_style_text_color(c->grade, C(kGradeCol[g]), 0);
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardBeachDef = {proto::kCardBeach, false, "泳灘", "泳灘",
                               create, update, destroy};

}  // namespace ui
