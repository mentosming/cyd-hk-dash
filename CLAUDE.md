# CYD-DASH — 開發指引（俾 Claude Code）

香港車載儀錶板：ESP32-2432S028R（「Cheap Yellow Display」CYD，2.8" 320×240 ILI9341 TFT + XPT2046 電阻觸控）長期接車電源，顯示過海隧道行車時間/時變收費、幹道時間、附近咪錶空位、五間油公司油價。用戶母語廣東話，係有經驗嘅 iOS 開發者，UI 用易通行 teal（`#18AD8E`）深色風格。

## 架構

ESP32 經典藍牙冇 PAN，唔可以直接上網。所以：**iPhone companion app 做 BLE bridge** —— ESP32 長開 BLE 廣播（`CYD-DASH`），iPhone app 連接後上網攞 data.gov.hk / 消委會數據、用手機 GPS，推壓縮 binary payload（≤180B）俾板顯示。板只做顯示 + 觸控，零上網。

```
ESP32 (LVGL9 + NimBLE)  ←BLE GATT ≤180B→  iPhone CYDDash (SwiftUI+CoreBluetooth)  ←HTTPS→  data.gov.hk / 消委會
```

協議 normative spec：`docs/ble-protocol.md`（PROTOCOL_VERSION 3 + v2 兼容）。Firmware `src/ble/protocol.h` 同 iOS `Shared/DashProtocol.swift` 係鏡像，**改協議三處要一齊改**（docs + 兩邊）。

## 主要指令

```bash
# Firmware（PlatformIO）— port 會 re-enumerate（11410/11420…），用 glob
export PATH="/opt/homebrew/bin:$PATH"
cd firmware
pio test -e native                                              # toll engine 單元測試，唔使插板
pio run -e cyd -t upload --upload-port $(ls /dev/cu.usbserial-* | head -1)

# iOS（xcodegen 生成 .xcodeproj；改 project.yml/加檔後要 regenerate）
cd ios-app && xcodegen generate
xcodebuild -project HKCarDash.xcodeproj -scheme HKCarDash -destination 'id=<sim-id>' test      # 16 tests
xcodebuild -project HKCarDash.xcodeproj -scheme HKCarDash -destination 'generic/platform=iOS' -allowProvisioningUpdates build
# 裝真機（team NJSNSAHUSJ）
APP=$(ls -td ~/Library/Developer/Xcode/DerivedData/HKCarDash-*/Build/Products/Debug-iphoneos/HKCarDash.app | head -1)
xcrun devicectl device install app --device <iphone-udid> "$APP"

# 端到端測試（Mac 藍牙模擬手機，唔使 iPhone）
uv run --with bleak --with requests python tools/ble_sim.py [--fake] [--token <hex>]
```

## 踩過嘅坑（重要，唔好再中）

- **esp32_smartdisplay 唔設 LVGL tick** → 必須 `lv_tick_set_cb([]{return millis();})`，否則畫面凍結 + 觸控死（LVGL timer 唔行）。
- 項目路徑有空格（`ESP 32`）→ `LV_CONF_PATH` 用唔到，改 `-I include` + `LV_CONF_INCLUDE_SIMPLE`。
- CYD board JSON 要用 sunton repo commit `7b53da7c`（新版同 esp32_smartdisplay 2.1.1 唔夾）。
- **政府 CSV 係 CRLF**：Swift `split(separator:"\n")` 當 `\r\n` 一個 Character → 成檔一行，要 `split(whereSeparator:\.isNewline)`。
- JTI XML 有 default namespace → parser 要 strip（Python ET；Swift XMLParser 冇事）。
- **BLE 廣播**：NimBLE 2.x 預設唔含名/service UUID → iOS 見 `name=?`。要明確 `setAdvertisementData`(名入主 packet)+`setScanResponseData`(128-bit UUID)+`enableScanResponse(true)`。App 要 `scanForPeripherals(nil)` + local-name filter（唔好用 128-bit UUID filter）。
- **BLE stale bond**：改過 security 設定會令 client 留 stale bond → `CBError 14 "Peer removed pairing information"`，連 discovery 都 block。解法：板用**穩定靜態隨機位址**（NVS，`setOwnAddrType(BLE_OWN_ADDR_RANDOM)`+`setOwnAddr`，MSB `|=0xC0`），client 當佢全新裝置。**唔好用 CBCentralManager state restoration**（恢復 stale peripheral 搞亂狀態機）。
- **Serial monitor 開 port 預設 assert DTR/RTS 會揦停個板**：要 `s.dtr=False; s.rts=False` 先 `s.open()`。debug 唔好用 `devicectl launch --console`（會焗用戶部機彈 app）。
- 加新 UI 中文字串 → 跑 `tools/gen_fonts.sh` regenerate 字體（見下）。
- **TLS 永不同 NimBLE 共存**（no-PSRAM 板三開爆 RAM）：live WiFi 只做 UDP SNTP + heap guard；OTA 一律 net-mode boot（BLE 唔 init）。
- Arduino core 2.x cert bundle 函數叫 `arduino_esp_crt_bundle_attach`（`esp_crt_bundle_attach` 唔喺 scope）。
- **Flash 90.6%**（WiFi+mbedTLS+esp_https_ota +580KB）：slot 1.98MB 剩 ~190KB，加大字體/新卡前要睇住。

### JC4827W543C（Guition 4.3" 480×272，`pio run -e s3`）專屬坑

- Board JSON 要用 sunton repo **main**（唔係 pinned commit）+ esp32-smartdisplay **git main**（repo 名係 `esp32-smartdisplay` 有 dash；3.0.0 release 同新 JSON/LVGL 9.5 唔夾）。CYD env 照舊 2.1.1，唔好合併。
- 呢塊實測 **4MB flash**（唔係官方 16MB 規格）→ 用返 `partitions_two_ota.csv`。
- **SW1 側邊撥掣 = GPIO0 strap**：撥錯邊會永久入 download mode（點 reset 都黑屏）— 「救磚」第一步係檢查 SW1 位置。真 BOOT/RST 係底邊 FPC 插座旁兩粒微型掣。
- GT911 觸控：I2C addr **0x14**（唔係 JSON 預設 0x5D）；出廠座標空間係 **X 26–207 / Y 4–121**（唔係 480×272）→ main.cpp 有 linear map wrapper（四角實測校準）。
- **S3 log 睇唔到**：`log_i` 出 UART0 針腳唔出 USB CDC。debug 用螢幕（時鐘未同步時 header 顯示 `T+秒數` 心跳）。燒錄可以**直接經 CDC port 唔使撳掣**；但用 pyserial `dtr=False,rts=False` 開 port 會**踢佢入 download mode**（同 CYD CH340 嘅安全組合啱啱相反 — S3 要 `dtr=True,rts=True`）。

## 字體（`firmware/src/ui/fonts/`）

**跑 `tools/gen_fonts.sh` 一鍵重生**（Noto Sans TC 自動下載，已 gitignore）。字集自動抽：舊 .c 檔 Opts 頭（保留 678 街名集）∪ `src/ui`+`src/net` 全部 CJK ∪ SlotConfig/HospitalService/TideService/TransitCatalog 名 ∪ `tools/font_extra_vocab.txt`（假期名）。20px = UI/tab/標題字；16px = 埋晒動態 label 字（卡名 label 用 16px 先有街名級字集）。同時生成 `ios-app/Shared/GlyphSet.swift`（app 端 label 缺字驗證）。加新 UI 字 → 跑 script → `pio run` 檢查 flash。

## 咪錶數據準確性（官方 TD spec）

只計 `VehicleType == "A"`（私家車；C=旅遊巴 G=貨車）、排除 `PoleId > 90000`（測試錶）、依 `OperatingPeriod` 26-code 准泊時段（`OperatingPeriod.swift`，P/S 有明示禁泊窗）、`LPP` = 最長可泊 30/60/120 分。

## iOS app（HK CarDash，上架用）

三個 target：`HKCarDash`（app）、`HKCarDashWidgets`（WidgetKit extension）、`HKCarDashTests`。
`Shared/` 入面嘅檔**同時屬於 app 同 widget 兩個 target** —— 加新 shared 檔記住放 `Shared/`，唔好複製。
Widget 讀寫 **App Group**（`group.com.quintonworldproject.hkyaugak`）：`Shared/AppGroup.swift` 係 UserDefaults 入口，
`HolidayService`/`FuelPriceService`/`SlotConfig`/journey cache 全部走呢度，widget 先讀到 app 攞返嚟嘅數據。

- `LiveDataStore` = 唯一 fetch 路徑（journey + fuel），Dashboard 同 BLE push 共用，順手寫 widget cache
- 地圖用**地政總署 CSDI XYZ tiles**（免 key，web-mercator，`MKTileOverlay` 直接用），條款要求地圖面顯示 attribution
- Widget 分兩類：收費 widget 零網絡（`TollEngine` breakpoint 預排 timeline，準時跳價）；journey/fuel 靠 WidgetKit budget
- **licence 分家**：`ios-app/` 係 MIT，其餘 GPL-3.0（GPL 同 App Store 條款唔相容）
- 上架 checklist / Review Notes / metadata：`docs/app-store-submission.md`

## 開源發佈（Track A）

`docs/` = GitHub Pages（https://mentosming.github.io/cyd-hk-dash/）：一鍵瀏覽器燒錄（ESP Web Tools）+ privacy policy。
**merged bin 同 manifest 一定要放 `docs/`（同源）** —— ESP Web Tools 用 `fetch()` 攞 bin，而 GitHub Release asset 冇 CORS header。
`.github/workflows/release.yml` 打 tag `v*` 自動 build + merge + 推上 Pages。esptool 要 pin `>=4,<5`（v5 改咗 `merge_bin` → `merge-bin`）。

## 硬件旋轉 / 觸控

顯示 `LV_DISPLAY_ROTATION_270`。觸控 XPT2046 可長按標題入 3 點校準（`calibrate.cpp`），存 NVS。長按時鐘 = 清 BLE bond + 重生 token。撳 BT dot = 叫配對 QR。

## Milestone 進度

### M1 完成：Widget 框架 + 現有卡片化 ✅

**Firmware**:
- Protocol v3 payload structures (ScreenConfig/WidgetData/CardLabels)，version byte 語意分離（layout gen 2 vs. app proto 3）
- WidgetStore 固定容量存儲，NVS persistence
- GATT 三新特徵（000B/000C/000D）+ apply handlers + ScreenConfig READ 復原
- **UI 完全重構**：CardDef registry → card_tunnel/route/meters/fuel/holiday（各自一檔），動態 buildPages() 取代硬碼四頁，tab bar 自適應 1–6 頁
- v0.3 分區表（partitions_two_ota.csv），nvs offset 不變 → 不擦重燒保留配對 token/位址/校準
- Native test 15/15（protocol v3 decoder + WidgetStore）；firmware 編譯成功（RAM 30%、Flash 57.8%）

**iOS**:
- DashProtocol v3 encoders/decoders，新 UUID 000B–000F
- ScreenLayout Codable model，JSON App Group persist
- ScreenLayoutEditorView：拖排序頁、加/刪/切 large/small、揀卡類型、改路線參數
- WidgetPusher（假期卡完整 TLV 推送）+ DashCoordinator 接線
- ProtocolV3Tests byte-lock（跨平台同步，firmware test_protocol 逐字相同）

**文檔**:
- docs/ble-protocol.md v3 完整更新（GATT table + 新 payload spec + card registry + 版本 byte 語意）
- ble_sim.py 支持 `--layout default`（驗證版面還原）

### M2 完成：新內容卡 + services ✅

- Firmware 10 張新卡（`src/ui/cards/`）：weather/AQHI/tide/hospital/transit/carpark/beach/HSI/FX/holiday，全部讀 WidgetStore (type,instance)
- iOS 8 個 services（`Shared/`，全部 static parse + fixture 測試 + AppGroup cache）：Weather(HKO rhrread/warnsum/fnd)、AQHI(dashboard.data.gov.hk，**aqhi 係 Int，"10+"係 String**)、Hospital(**aedwtdata2** 新版，t45p50 中位數→band 1-7)、Finance(Yahoo ^HSI best-effort + **api.frankfurter.dev/v1** base=HKD 反轉)、Tide(HKO HHOT 逐時高度→極值)、Carpark(carpark-info-vacancy)、Transit(KMB/CTB/MTR)
- **泳灘冇 machine-readable feed**（EPD 只有 HTML）→ `.beach` 唔喺 selectable，firmware renderer 留位
- `WidgetPusher` 每 journeyTick 只 fetch 已配置 instance；carpark 一個 request 批晒
- `TransitCatalog`：MTR 9 綫靜態站表；KMB/CTB 按 route 惰性 fetch stop 名
- `tools/gen_fonts.sh`：字集自動抽（舊 .c Opts 頭保留街名集 ∪ src/ui+src/net CJK ∪ SlotConfig/醫院/潮汐站/TransitCatalog ∪ font_extra_vocab.txt）+ 生成 `GlyphSet.swift`

### M3 Phase 1 完成：WiFi + NTP + OTA ✅

- `src/net/wifi_ota.cpp`：NVS `wifi` namespace（ssid/pass 明文/pending/lastResult）；live join（heap guard 95K/50K → 唔過就 state 12）→ SNTP（stdtime.gov.hk）→ `hkclock::onNtpSync`（**保留 phone PH flags**）→ WiFi off
- **OTA = net-mode boot**：`wifiota::begin()` 喺 setup 早期接管，`pending` 先清（防 OTA 途中 crash 變磚循環），BLE 完全唔 init；`ota_screen.cpp` 進度條；esp_https_ota + `arduino_esp_crt_bundle_attach`（**唔係** `esp_crt_bundle_attach` — Arduino core 2.x wrapper 名）
- GATT 000E WifiConfig(write,token-gated) + 000F WifiStatus(read+notify，dirty flag 經 ble::tick 推)
- iOS：`WifiSetupView`（SSID/密碼 → action 1；OTA 確認對話 → action 2；忘記 → action 3），wifiStatus @Published 實時
- release.yml 加 OTA 產物：`docs/firmware/firmware.bin`（裸 app image）+ `ota.json`（major/minor/size/sha256/url）
- **無 auto-rollback**（arduino bootloader 冇 rollback config）— 舊 slot 完整，recovery = web flasher

### M3 Phase 2 未實施

Board-autonomous data fetch（設計喺 plan，未做）。

## 版本兼容性

- **v2 app + v3 board**：五個 legacy payload 繼續發 ver=2，board 零改動，v3 writes 自動 skip
- **v3 app + v2 board**：app gate `Status.protocolVersion >= 3` 後推 v3 features；v2 board 用 default layout，功能完整
- **協議一致性**：docs/ble-protocol.md + protocol.h + DashProtocol.swift 三者同步檢查點（commit msg 規則 "coordinate: protocol v3 GATT 000B–000F"）

## 驗證狀態（v2.x）

全部真機實測通過（v2.1 git `892a576`）。iPhone 0 斷線穩定連接，QR 配對（掃一次記 token，以後自動連）+ token 授權 + 全部數據流通。生成檔（`.xcodeproj`、字體 `.c`）已 commit。
