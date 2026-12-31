#pragma once

namespace ui {

// On-board 設定 overlay: 車用/家用 scenario toggle + WiFi scan/connect.
void settingsToggle();          // open / close (header gear icon)
bool settingsOpen();            // overlay currently shown?
void settingsTick();            // poll async WiFi scan / join state while open

}  // namespace ui
