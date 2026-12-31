#pragma once
#include "../model/app_state.h"

namespace ui {

// Screen orientation the phone can toggle. The abstract value is mapped to the
// board-specific LVGL rotation inside setOrientation() (CYD panel is native
// portrait, RGB-panel boards native landscape).
enum Orientation : uint8_t {
  ORIENT_LANDSCAPE = 0,       // default, current behaviour
  ORIENT_PORTRAIT = 1,        // upright / 直向
  ORIENT_LANDSCAPE_FLIP = 2,  // landscape rotated 180°
  ORIENT_PORTRAIT_FLIP = 3,   // portrait rotated 180°
};

void init();
// Call from the main loop every ~250-500 ms with a fresh snapshot.
void tick(const AppState& s);

// Boot-time: read the stored orientation and apply the rotation + dimensions
// only (call BEFORE init(), before any UI object exists).
void applyStoredOrientation();
// Runtime: rotate the panel, recompute dimensions, rebuild the chrome + pages,
// and persist the choice. Must run in the LVGL/main task (via ui::tick).
void setOrientation(uint8_t orient);
uint8_t orientation();

}  // namespace ui
