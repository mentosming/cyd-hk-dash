#pragma once
// Minimal LVGL screen for the net-mode OTA boot (the full UI never loads).
#include <cstdint>

namespace otascreen {

void show();                       // build the screen (display already up)
void setStatus(const char* text);  // status line (Chinese OK — CJK font baked)
void setProgress(uint8_t pct);     // 0-100

}  // namespace otascreen
