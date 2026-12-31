// 巴士/港鐵 ETA small card — KMB 站牌style:
//   ┌──────────────────────────────┐
//   │ 270A              15    36   │   route big / eta1 big blue / eta2 dim
//   │ 往粉嶺站(循環線)              │
//   └──────────────────────────────┘
// Label (CardLabels) carries "ROUTE往DEST" — the leading ASCII run is the
// route number, the remainder is the destination line. A label with no ASCII
// prefix (e.g. MTR "將軍澳往寶琳") renders whole as the CJK line.
// Payload (4B): eta1..eta3 minutes (0xFF NA / 0xFE arriving / 0xFD no more
// service), flags (b0 scheduled-not-realtime, b1 last trip, b2 delayed).
#include "../ui_internal.h"

namespace ui {
namespace {

// KMB-display blue, brightened for the dark theme
constexpr uint32_t COL_ETA_BLUE = 0x5B9BF6;

struct Ctx {
  uint8_t inst;
  lv_obj_t* route;   // big ASCII route number (montserrat)
  lv_obj_t* dest;    // 往… destination line (16px CJK)
  lv_obj_t* eta1;    // next bus, big blue
  lv_obj_t* eta2;    // one after, small dim
  lv_obj_t* state;   // 即到 / 尾班已過 / 延誤 (CJK, replaces eta1 when set)
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;

  c->route = makeLabel(card, &lv_font_montserrat_28, COL_TEXT, "--");
  lv_obj_set_pos(c->route, 10, 2);

  c->dest = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "未設定");
  lv_obj_set_pos(c->dest, 10, 33);
  lv_obj_set_width(c->dest, 180);
  lv_label_set_long_mode(c->dest, LV_LABEL_LONG_DOT);

  c->eta2 = makeLabel(card, &lv_font_montserrat_20, COL_TEXT_DIM, "");
  lv_obj_align(c->eta2, LV_ALIGN_RIGHT_MID, -10, 6);

  c->eta1 = makeLabel(card, &lv_font_montserrat_40, COL_ETA_BLUE, "--");
  lv_obj_align(c->eta1, LV_ALIGN_RIGHT_MID, -52, 0);

  c->state = makeLabel(card, &font_cjk_20, COL_AMBER, "");
  lv_obj_align(c->state, LV_ALIGN_RIGHT_MID, -10, 0);
  lv_obj_add_flag(c->state, LV_OBJ_FLAG_HIDDEN);
  return c;
}

// Split "270A往粉嶺站" → route="270A", dest="往粉嶺站". No ASCII prefix →
// route empty, whole label becomes the destination line.
void splitLabel(const char* label, char* route, size_t routeCap, const char** dest) {
  size_t i = 0;
  while (label[i] != '\0' && i < routeCap - 1) {
    char ch = label[i];
    bool ascii = (ch >= '0' && ch <= '9') || (ch >= 'A' && ch <= 'Z') ||
                 (ch >= 'a' && ch <= 'z');
    if (!ascii) break;
    route[i] = ch;
    i++;
  }
  route[i] = '\0';
  *dest = label + i;
}

void showNumbers(Ctx* c, bool show) {
  if (show) {
    lv_obj_remove_flag(c->eta1, LV_OBJ_FLAG_HIDDEN);
    lv_obj_remove_flag(c->eta2, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(c->state, LV_OBJ_FLAG_HIDDEN);
  } else {
    lv_obj_add_flag(c->eta1, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(c->eta2, LV_OBJ_FLAG_HIDDEN);
    lv_obj_remove_flag(c->state, LV_OBJ_FLAG_HIDDEN);
  }
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardTransit, c->inst);

  if (w && w->label[0] != '\0') {
    char route[8];
    const char* dest;
    splitLabel(w->label, route, sizeof(route), &dest);
    if (route[0] != '\0') {
      lv_label_set_text(c->route, route);
      lv_obj_set_style_text_font(c->route, &lv_font_montserrat_28, 0);
    } else {
      // MTR-style all-CJK label: render on the big line in the CJK font
      lv_label_set_text(c->route, w->label);
      lv_obj_set_style_text_font(c->route, &font_cjk_20, 0);
      dest = "";
    }
    lv_label_set_text(c->dest, dest);
  }

  if (!w || w->len < 4) {
    lv_label_set_text(c->eta1, "--");
    lv_obj_set_style_text_color(c->eta1, C(COL_TEXT_DIM), 0);
    lv_label_set_text(c->eta2, "");
    showNumbers(c, true);
    return;
  }

  uint8_t e1 = w->payload[0];
  uint8_t e2 = w->payload[1];
  uint8_t flags = w->payload[3];

  if (e1 == proto::kEtaArriving) {
    lv_label_set_text(c->state, "即到");
    lv_obj_set_style_text_color(c->state, C(COL_GREEN), 0);
    showNumbers(c, false);
  } else if (e1 == proto::kEtaNoService) {
    lv_label_set_text(c->state, "尾班已過");
    lv_obj_set_style_text_color(c->state, C(COL_TEXT_DIM), 0);
    showNumbers(c, false);
  } else if (e1 == proto::kEtaNA) {
    lv_label_set_text(c->eta1, "--");
    lv_obj_set_style_text_color(c->eta1, C(COL_TEXT_DIM), 0);
    lv_label_set_text(c->eta2, "");
    showNumbers(c, true);
  } else {
    lv_label_set_text_fmt(c->eta1, "%u", (unsigned)e1);
    lv_obj_set_style_text_color(c->eta1, C(dim ? COL_TEXT_DIM : COL_ETA_BLUE), 0);
    if (e2 < proto::kEtaNoService) {
      lv_label_set_text_fmt(c->eta2, "%u", (unsigned)e2);
    } else {
      lv_label_set_text(c->eta2, "");
    }
    showNumbers(c, true);
    lv_obj_align(c->eta1, LV_ALIGN_RIGHT_MID, -52, 0);
  }

  // Delay/last-trip flag rides on the destination line colour
  if (flags & 0x04) {
    lv_obj_set_style_text_color(c->dest, C(COL_RED), 0);
  } else if (flags & 0x02) {
    lv_obj_set_style_text_color(c->dest, C(COL_AMBER), 0);
  } else {
    lv_obj_set_style_text_color(c->dest, C(COL_TEXT_DIM), 0);
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTransitDef = {proto::kCardTransit, false, "交通", "交通",
                                 create, update, destroy};

}  // namespace ui
