# CYD-DASH BLE Protocol (normative)

`PROTOCOL_VERSION = 3`. All multi-byte integers are **little-endian**.
Firmware (`firmware/src/ble/protocol.h`) and iOS (`ios-app/Shared/DashProtocol.swift`)
must both implement exactly this document.

## Version byte semantics (layout generation vs. protocol version)

The **version byte in payloads** is a *layout generation*, not the `PROTOCOL_VERSION`:
- The five v2 payloads (Journey, TimeSync, Meters, SlotNames, FuelPrices) **kept their byte layout unchanged**, so they **still carry ver byte = 2**. A v2 board accepts them identically; this requires **zero changes to the five legacy decoders on either side** — only the constant name changed from `kProtoVer` to `kVerLegacy`.
- New payloads introduced in v3 (ScreenConfig, WidgetData, CardLabels, WifiConfig, WifiStatus) carry ver byte = 3.
- `Status.protocol_version` reports the board's **app protocol** (2 or 3) — use this to gate v3-only feature writes (`ScreenConfig`, `WidgetData`, etc.). An app on a v2 board still sends the five v2 payloads and everything works; v3 writes are simply skipped with a warning.

## Device

- BLE device name: `CYD-DASH`
- Advertises the primary service UUID below (so iOS can background-scan filtered).
- MTU: firmware requests 512; payloads are all designed to fit in **≤180 bytes**
  so they work at the iOS-typical 185-byte usable MTU without chunking.

## GATT table

Base UUID: `9A3Fxxxx-6D2C-4C8A-9B4E-1F2E3D4C5B6A`

| UUID `xxxx` | Name       | Properties   | Direction   | Payload |
|-------------|------------|--------------|-------------|---------|
| `0001`      | Service    | —            | —           | — |
| `0002`      | Journey    | Write, Read  | phone → ESP | Journey |
| `0003`      | TimeSync   | Write        | phone → ESP | TimeSync |
| `0004`      | Meters     | Write, Read  | phone → ESP | Meters |
| `0005`      | Command    | Notify, Read | ESP → phone | 1-byte opcode |
| `0006`      | Status     | Read         | phone ← ESP | Status |
| `0008`      | SlotNames  | Write        | phone → ESP | SlotNames |
| `0009`      | FuelPrices | Write, Read  | phone → ESP | FuelPrices |
| `000A`      | Auth       | Write(enc)   | phone → ESP | 8-byte pairing token |
| `000B`      | ScreenConfig | Write, Read | phone → ESP | Screen layout (v3) |
| `000C`      | WidgetData | Write, Read | phone → ESP | Generic card data TLV (v3) |
| `000D`      | CardLabels | Write | phone → ESP | Card display labels (v3) |
| `000E`      | WifiConfig | Write(enc) | phone → ESP | WiFi provisioning (v3) |
| `000F`      | WifiStatus | Read, Notify | ESP → phone | WiFi state + OTA progress (v3) |
| `0010`      | DisplayConfig | Write, Read | phone → ESP | Screen orientation (v3). Payload `[ver=3, orientation]`; 0 landscape, 1 portrait, 2 landscape-180, 3 portrait-180. Board maps to its LVGL rotation (CYD panel native portrait, RGB-panel boards native landscape), persists it in NVS, and rebuilds the UI at the new dimensions. READ echoes the active value. |
| `0011`      | WifiScan   | Read         | ESP → phone | Nearby WiFi SSIDs from action 7 (`[ver=3, ready, count, (len, utf8)...]`) |
| `0012`      | CardParams | Write        | phone → ESP | Per-card fetch params for S3 Home mode (`[ver=3, count, (type, inst, len, utf8)...]`) |

(`0007` was the v1 radar MeterMap — removed in v2. Registration order in `gatt_server.cpp` keeps the 8 legacy v2 characteristics `0002, 0003, 0004, 0008, 0009, 000A, 0005, 0006` first so legacy ATT handles remain stable across upgrades; all v3 characteristics `000B–0012` are appended after `0006`.)

## App-layer pairing (QR + token)

On top of BLE bonding, data writes require an **app-layer token**. The device
holds a random 8-byte token (NVS, regenerated when bonds are cleared) and shows
it as an on-screen QR encoding a deep link:

`cyddash://pair?t=<16 hex chars>&n=CYD-DASH`

The phone scans it with the Camera app → the deep link opens CYDDash → the app
stores the token and writes it to the **Auth** characteristic. Until a
connection presents the correct token, the device ignores every data write and
notifies opcode `0x04` (NEED_PAIR); the QR overlay is shown while connected but
unauthorised (also togglable by tapping the on-screen BT dot). Set firmware
`APP_TOKEN_REQUIRED 0` to disable.

## Payloads

### TimeSync (8 bytes) — phone → ESP, written on every connect and journey push

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8  | ver        | = 2 |
| 1 | u32 | epoch_utc  | current Unix time (UTC seconds) |
| 5 | i16 | tz_min     | minutes east of UTC; HK = 480 |
| 7 | u8  | flags      | bits 0–3: today / +1 / +2 / +3 days use the Sun/PH toll schedule (HK local dates) — covers long holiday runs while disconnected |

### Journey (6 + 3n bytes) — phone → ESP

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8  | ver           | = 2 |
| 1 | u32 | capture_epoch | Unix time of the TD `CAPTURE_DATE` |
| 5 | u8  | count         | n ≤ 12 |
| 6+3i | u8 | slot        | see slot registry |
| 7+3i | u8 | minutes     | journey minutes; sentinels: `0xFF` N/A, `0xFE` congestion, `0xFD` closed |
| 8+3i | u8 | colour      | 1 red, 2 amber, 3 green, 0 none |

### Slot registry

Slots 1–6 fixed (harbour page): 1-3 = H2→CH/EH/WH (港→九), 4-6 = K03→CH/EH/WH (九→港).
Slots 7–9 are **user-configurable** in the app (default SJ1→LRT 獅隧, SJ2→TCT 大老山,
SJ2→TSCA 青沙); their display names come via SlotNames. 10–12 reserved.

### Meters (7 + variable) — phone → ESP

The phone searches ≤4 km and reports the nearest streets **with vacant,
currently-parkable, private-car (VehicleType A) meters** (status 0).
If everything in range is full → nearest streets with status 4.
Spaces with PoleId > 90000 (official test meters) are excluded. A space is
"currently parkable" per the official OperatingPeriod table: inside operating
hours = paid parking; outside = free parking allowed EXCEPT explicit
no-parking windows (code P: Sundays; code S: Mon–Fri 08:00–17:00).

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8  | ver         | = 2 |
| 1 | u32 | fetch_epoch | Unix time of the occupancy fetch |
| 5 | u8  | status      | 0 ok, 1 no-GPS, 2 fetch error, 3 no meters ≤4 km, 4 no vacancy ≤4 km |
| 6 | u8  | count       | n ≤ 4 street groups |
| — | per group: | | |
|   | u16 | dist_m      | distance to nearest space in group |
|   | u8  | vacant      | vacant parkable spaces |
|   | u8  | total       | working parkable spaces (`ParkingMeterStatus == N`) |
|   | u8  | lpp         | longest parking period of the vacant spaces, minutes (30/60/120; min over group, 0 unknown) |
|   | u8  | name_len    | ≤ 36 |
|   | u8[name_len] | name | street name UTF-8 (**Chinese**, `Street_tc`), char-boundary truncated |

4 groups ≈ 179 bytes worst case.

### SlotNames (2 + variable) — phone → ESP, written when route config changes

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8 | ver      | = 2 |
| 1 | u8 | count    | n ≤ 12 |
| — | per entry: | | |
|   | u8 | slot     | 1..12 (currently 7-9 used) |
|   | u8 | name_len | ≤ 24 |
|   | u8[name_len] | name | route display name UTF-8 (Chinese, ≤8 chars) |

Firmware persists to NVS; routes page renders these labels.

### FuelPrices (35 bytes) — phone → ESP, on connect + every ~6 h

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8  | ver         | = 2 |
| 1 | u32 | fetch_epoch | Unix time of the Consumer Council fetch |
| 5 | u16×15 | cents    | price × 100, ordered [brand][type]; `0xFFFF` = N/A |

Brand order: 中石化 Sinopec, 中國石油 PetroChina, 加德士 Caltex, 埃索 Esso, 蜆殼 Shell.
Type order: 無鉛 Standard Petrol, 特級無鉛 Premium Petrol, 柴油 Diesel.
Source: Consumer Council Oil Price Watch open data (list/pump prices).

### Command (1 byte) — ESP → phone via Notify

| Opcode | Meaning |
|--------|---------|
| `0x01` | User tapped 掃一掃 — run meters flow, write Meters |
| `0x02` | Journey tick (every 120 s while connected) — refresh journey if stale; also drives meters auto-refresh window and 6-hourly fuel refresh |
| `0x03` | Full resync request (sent when phone subscribes) — write TimeSync, Journey, FuelPrices, SlotNames |

### Status (12 bytes) — phone ← ESP, Read

| Offset | Type | Field |
|--------|------|-------|
| 0 | u8  | protocol_ver (=2) |
| 1 | u8  | fw_major |
| 2 | u8  | fw_minor |
| 3 | u8  | reserved |
| 4 | u32 | uptime_s |
| 8 | u16 | journey_age_s (0xFFFF = never) |
| 10 | u16 | meters_age_s (0xFFFF = never) |

## Protocol v3 — Widget framework + WiFi provisioning

M1 ships the **screen layout (widget picker)** feature. M3 adds WiFi provisioning + OTA infrastructure (phase 1); phase 2 (board-autonomous data fetch) is future work.

### ScreenConfig (2 + 7n bytes, n ≤ 6 → max 44 B) — phone → ESP

Encodes a phone-authored dashboard: up to 6 pages, each either 3 small cards or 1 large card (full-page). The board renders exactly what the phone sends; layout is persisted to NVS and restored on power-cycle.

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8 | ver | = 3 |
| 1 | u8 | page_count | 1..6 |
| 2+7i | u8 | flags | bit 0 = large (1) or small (0) |
| 3+7i | u8 | card_type[3] | card IDs (0x00 = empty slot) |
| 5+7i | u8 | card_inst[3] | per-card instance number |

Large page: only slot 0 is used (slots 1 and 2 must be 0x00). Small pages require ≥1 card.
Board rejects: page_count = 0 or > 6; large page with card in slot 1/2; all-empty page.

### WidgetData TLV batch (2 + Σ(3 + len_i) bytes, auto-split to ≤ 180 B) — phone → ESP

Generic payload carrier for all content-type cards (weather, AQHI, holiday, etc.). Records are independent; the board merges them into a store keyed by (card_type, instance).

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8 | ver | = 3 |
| 1 | u8 | record_count | ≤ 18 (fits 180 B write) |
| 2+ | per record: | | |
| | u8 | card_type | 0x10–0x19 (0x00 rejected) |
| | u8 | instance | per-type instance |
| | u8 | len | payload length, ≤ 20 |
| | u8[len] | payload | type-specific binary (see card payloads below) |

### CardLabels (2 + Σ(3 + len_i) bytes, auto-split) — phone → ESP

Merge-on-write: each entry is (type, instance, UTF-8 label). Multiple writes with the same key overwrite; labels are stored in the board-side widget store and shown on screen.

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8 | ver | = 3 |
| 1 | u8 | entry_count | ≤ 4 per ≤180-byte write (auto-chunked) |
| 2+ | per entry: | | |
| | u8 | card_type | |
| | u8 | instance | |
| | u8 | name_len | ≤ 40 (`kCardLabelMax`, ~13 CJK), char-boundary truncated |
| | u8[name_len] | name | UTF-8 label |

### Card type registry

| Type | Name | Size | Data source |
|------|------|------|-------------|
| 0x01 | Tunnel | small | Journey 1–6 (toll via toll_engine on board) |
| 0x02 | Route | small | Journey slot (instance = 1..12) |
| 0x03 | Meters | large | Meters characteristic (unchanged) |
| 0x04 | Fuel | large | FuelPrices characteristic (unchanged) |
| 0x10 | Weather | small | WidgetData (temp, RH%, icon, warnings, UV, T_max/min) |
| 0x11 | AQHI | small | WidgetData (general/roadside bands, risk, flags) |
| 0x12 | Tide | small | WidgetData (2 events: high/low + height + HK-local time-of-day) |
| 0x13 | Hospital | small | WidgetData (ER wait band, flags) |
| 0x14 | Transit | small | WidgetData (3 ETAs + flags, e.g. realtime, delay) |
| 0x15 | Carpark | small | WidgetData (vacant, total, flags e.g. closed) |
| 0x16 | Beach | small | WidgetData (water quality grade) |
| 0x17 | HSI | small | WidgetData (Hang Seng level × 100, change in bp, flags) |
| 0x18 | FX | small | WidgetData (up to 3 pairs: code + rate × 10000) |
| 0x19 | Holiday | small | WidgetData (days_until, month, day, name) |
| 0x1A | TransitBoard | large | 巴士站牌 skin — renders Transit instances 0..3 (KMB bus-pole look); data via the Transit (0x14) TLV + CardLabels on instances 0-3 |
| 0x1B | MtrBoard | large | 港鐵月台 skin — renders Transit instances 0..3 (MTR platform PIDS look); same Transit (0x14) TLV + CardLabels, and the **line-colour index rides in the Transit flags byte's high nibble** (`flags >> 4`, 0-9 = 荃灣/觀塘/港島/將軍澳/東涌/屯馬/東鐵/南港島/機場快/迪士尼綫) |
| 0x1C | WeatherSkin | large | 天氣全屏 skin — reads the Weather (0x10) widget inst 0 |
| 0x1D | TollSkin | large | 過海收費全屏 skin — computed on-board (toll engine + clock), no pushed data |
| 0x1E | ClockSkin | large | 時鐘全屏 skin — HK clock + date (+ Weather widget if present) |
| 0x1F | TideSkin | large | 潮汐全屏 skin — reads the Tide (0x12) widget inst 0 |

Unknown types (future firmware): board shows "update firmware" placeholder.

### Card payload layouts (all little-endian)

**Weather (8 B)**: `i8 temp_c, u8 rh_pct, u8 hko_icon, u16 warn_mask, u8 uv_x10, i8 tmax, i8 tmin`
- `warn_mask` bits: 0-4 = T1/T3/T8/T9/T10, 5-7 = yellow/red/black rain, 8 = thunder, 9 = wind, 10 = cold, 11 = heat, 12 = frost, 13 = fire, 14 = flood/landslide, 15 = earthquake

**AQHI (4 B)**: `u8 general_band, u8 roadside_band, u8 risk, u8 flags`
- bands 1–11 (11 = "10+"), 0 = N/A; risk 1–5; flags bit 0 = realtime

**Tide (8 B)**: 2 × { `u8 kind (0 high / 1 low), u16 min_of_day_hk, u8 height_dm` }

**Hospital (2 B)**: `u8 wait_band (1–7 for <1h to ≥8h, 0 N/A), u8 flags`

**Transit (4 B)**: `u8 eta1, u8 eta2, u8 eta3, u8 flags` (0xFF = N/A, 0xFE = arriving, 0xFD = no service; flags **low nibble**: bit 0 = non-realtime, 1 = last trip, 2 = delayed; flags **high nibble** = MTR line-colour index for the MtrBoard skin, `flags >> 4`)

**Carpark (5 B)**: `u16 vacant, u16 total, u8 flags` (flags bit 0 = closed)

**Beach (2 B)**: `u8 grade (1–4, 0 = N/A), u8 flags`

**HSI (7 B)**: `u32 level_x100, i16 change_bp, u8 flags` (flags bit 0 = open, 1 = stale)

**FX (1+5n B, n ≤ 3)**: `u8 count; [count] × {u8 pair_code, u32 rate_x10000}` (codes: 1 USD, 2 CNY, 3 EUR, 4 GBP, 5 JPY/100, 6 AUD, 7 SGD, 8 TWD)

**Holiday (4 + name_len B)**: `u8 days_until, u8 month, u8 day, u8 name_len ≤ 12; UTF-8 name`
- Days: 0 = today, 0xFF = none in window. Names are fixed statutory-holiday vocabulary (焗字體).

### WifiConfig (3 + variable, max 99 B) — phone → ESP (v3, M3+)

Encodes a WiFi SSID + password + action. Gated by Auth token.

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8 | ver | = 3 |
| 1 | u8 | action | 1=store+join+NTP (Home mode reconfigures Home worker), 2=OTA (CYD only until S3 OTA manifests exist; S3 reports `kOtaFail` with `fail_reason=1`), 3=forget, 4=join+NTP only (Home mode syncs NTP without stopping Home WiFi), 5=家用 (S3/PSRAM only; rejected on CYD), 6=車用 (disable Home mode), 7=scan nearby WiFi |
| 2 | u8 | ssid_len | 0..32 (0 = use stored) |
| 3 | u8 | pass_len | 0..63 |
| 4+ | utf8 | ssid, pass | |

### WifiStatus (12 B) — ESP → phone, Read + Notify (v3, M3+)

| Offset | Type | Field | Notes |
|--------|------|-------|-------|
| 0 | u8 | ver | = 3 |
| 1 | u8 | state | 0 unconfigured, 1 stored, 2 joining, 3 joined, 4 auth fail, 5 AP not found, 6 IP fail, 7 NTP done (WiFi off), 8 reboot for OTA, 10 OTA ok, 11 OTA fail, 12 heap too low |
| 2 | i8 | rssi | WiFi signal strength |
| 3 | u8 | fail_reason | last error code (`0`=none, `1`=OTA unsupported on this board, `2`=OTA manifest target mismatch) |
| 4 | u32 | ip | local IP (network byte order) |
| 8 | u8 | ota_progress | 0–100 % |
| 9 | u8 | avail_fw_major | 0xFF = unknown |
| 10 | u8 | avail_fw_minor | |
| 11 | u8 | flags | bit 0 = has credentials, bit 1 = NTP done this boot |

## Connect sequence (phone side)

1. Connect, discover service, subscribe to Command.
2. **Write the stored pairing token to Auth FIRST** (writes are FIFO, so it lands
   before any data write). If no token stored, prompt the user to scan the QR.
3. Read Status → check `protocol_ver == 2` (mismatch: show update prompt, stop).
4. Write TimeSync → fetch JTI XML → write Journey.
5. Write FuelPrices (cached ok) and SlotNames (if configured).
6. Handle notifies: `0x02` → journey if >110 s; meters auto-refresh if window open;
   fuel if >6 h. `0x01` → meters flow. `0x04` → (re)write token or prompt to scan QR.
