#!/usr/bin/env python3
"""Fake-phone simulator for CYD-DASH (protocol v2 + v3).

Connects to the ESP32 over BLE from this Mac, pushes TimeSync + Journey
(fetched LIVE from data.gov.hk unless --fake), fuel prices (Consumer
Council) and slot names, and answers 掃一掃 requests with fake meter data.

Note: with BLE_REQUIRE_BONDING firmware, macOS will show a pairing dialog
on the first write — enter the PIN shown on the CYD screen.

Usage:
  uv run --with bleak --with requests python tools/ble_sim.py [--fake] \
      [--token <hex>] [--layout default|demo]

--layout default  pushes the classic four-page ScreenConfig (board must look
                  identical to v2); --layout demo pushes a 6-page layout with
                  every v3 card type + fake TLV data + labels.
"""

import argparse
import asyncio
import struct
import sys
import time
import xml.etree.ElementTree as ET
from datetime import datetime, timezone, timedelta

try:
    from bleak import BleakClient, BleakScanner
except ImportError:
    sys.exit("pip3 install bleak")

PROTO_VER = 2      # legacy payload layout generation
PROTO_V3 = 3       # v3 payloads (ScreenConfig / WidgetData / CardLabels)

UUID_SERVICE = "9a3f0001-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_JOURNEY = "9a3f0002-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_TIMESYNC = "9a3f0003-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_METERS = "9a3f0004-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_COMMAND = "9a3f0005-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_STATUS = "9a3f0006-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_SLOTNAMES = "9a3f0008-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_FUELPRICES = "9a3f0009-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_AUTH = "9a3f000a-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_SCREENCFG = "9a3f000b-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_WIDGETDATA = "9a3f000c-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_CARDLABELS = "9a3f000d-6d2c-4c8a-9b4e-1f2e3d4c5b6a"
UUID_DISPLAYCFG = "9a3f0010-6d2c-4c8a-9b4e-1f2e3d4c5b6a"

# v3 card types
CT_TUNNEL, CT_ROUTE, CT_METERS, CT_FUEL = 0x01, 0x02, 0x03, 0x04
CT_WEATHER, CT_AQHI, CT_TIDE, CT_HOSPITAL, CT_TRANSIT = 0x10, 0x11, 0x12, 0x13, 0x14
CT_WEATHER_SKIN, CT_TOLL_SKIN, CT_CLOCK_SKIN, CT_TIDE_SKIN = 0x1C, 0x1D, 0x1E, 0x1F
CT_CARPARK, CT_BEACH, CT_HSI, CT_FX, CT_HOLIDAY = 0x15, 0x16, 0x17, 0x18, 0x19
CT_TRANSIT_BOARD = 0x1A

JTI_URL = "https://resource.data.one.gov.hk/td/jss/Journeytimev2.xml"
FUEL_URL = "https://www.consumer.org.hk/pricewatch/oilwatch/opendata/oilprice.json"
HKT = timezone(timedelta(hours=8))

# slot -> (LOCATION_ID, DESTINATION_ID), defaults per docs/ble-protocol.md
SLOTS = {
    1: ("H2", "CH"), 2: ("H2", "EH"), 3: ("H2", "WH"),
    4: ("K03", "CH"), 5: ("K03", "EH"), 6: ("K03", "WH"),
    7: ("SJ1", "LRT"), 8: ("SJ2", "TCT"), 9: ("SJ2", "TSCA"),
}
FUEL_BRANDS = ["Sinopec", "PetroChina", "Caltex", "Esso", "Shell"]
FUEL_TYPES = ["Standard Petrol", "Premium Petrol", "Diesel"]

MIN_NA, MIN_CONGESTION, MIN_CLOSED = 0xFF, 0xFE, 0xFD


def timesync_payload() -> bytes:
    # bits 0-3: today/+1/+2/+3 are Sun (PH lookup omitted in the simulator)
    flags = 0
    now = datetime.now(HKT)
    for i in range(4):
        if (now + timedelta(days=i)).weekday() == 6:
            flags |= 1 << i
    return struct.pack("<BIhB", PROTO_VER, int(time.time()), 480, flags)


def fake_journey_payload() -> bytes:
    entries = [(1, 12, 2), (2, 8, 3), (3, 6, 3), (4, 18, 1), (5, 9, 3),
               (6, 7, 3), (7, 11, 2), (8, 9, 3), (9, 13, 2)]
    out = struct.pack("<BIB", PROTO_VER, int(time.time()), len(entries))
    for slot, mins, col in entries:
        out += struct.pack("<BBB", slot, mins, col)
    return out


def live_journey_payload() -> bytes:
    import requests
    xml = requests.get(JTI_URL, timeout=10).text
    root = ET.fromstring(xml)
    by_pair = {}
    capture_epoch = int(time.time())

    def local(tag):  # the feed uses a default namespace: strip it
        return tag.split("}")[-1]

    for rec in root.iter():
        if local(rec.tag) != "jtis_journey_time":
            continue
        f = {local(ch.tag): (ch.text or "").strip() for ch in rec}
        loc, dest = f.get("LOCATION_ID", ""), f.get("DESTINATION_ID", "")
        cap = f.get("CAPTURE_DATE", "")
        if cap:
            try:
                capture_epoch = int(
                    datetime.fromisoformat(cap).replace(tzinfo=HKT).timestamp())
            except ValueError:
                pass
        by_pair[(loc, dest)] = f

    entries = []
    for slot, pair in SLOTS.items():
        f = by_pair.get(pair)
        if f is None:
            entries.append((slot, MIN_NA, 0))
            continue
        jtype, jdata = f.get("JOURNEY_TYPE", ""), f.get("JOURNEY_DATA", "-1")
        colour = f.get("COLOUR_ID", "-1")
        col = int(colour) if colour in ("1", "2", "3") else 0
        if jtype == "1" and jdata.lstrip("-").isdigit() and int(jdata) >= 0:
            entries.append((slot, min(int(jdata), 250), col))
        elif jtype == "2" and jdata == "1":
            entries.append((slot, MIN_CONGESTION, col))
        elif jtype == "2" and jdata == "3":
            entries.append((slot, MIN_CLOSED, col))
        else:
            entries.append((slot, MIN_NA, 0))
        print(f"  slot {slot} {pair[0]}→{pair[1]}: {entries[-1][1]} min")

    out = struct.pack("<BIB", PROTO_VER, capture_epoch, len(entries))
    for slot, mins, col in entries:
        out += struct.pack("<BBB", slot, mins, col)
    return out


def fake_meters_payload() -> bytes:
    groups = [("軒尼詩道", 120, 3, 16, 120), ("駱克道", 210, 0, 12, 60),
              ("謝斐道", 260, 5, 8, 120), ("盧押道", 300, 2, 6, 30)]
    out = struct.pack("<BIBB", PROTO_VER, int(time.time()), 0, len(groups))
    for name, dist, vac, tot, lpp in groups:
        nb = name.encode()[:36]
        out += struct.pack("<HBBBB", dist, vac, tot, lpp, len(nb)) + nb
    return out


def slotnames_payload() -> bytes:
    names = [(7, "獅隧"), (8, "大老山"), (9, "青沙")]
    out = struct.pack("<BB", PROTO_VER, len(names))
    for slot, name in names:
        nb = name.encode()[:24]
        out += struct.pack("<BB", slot, len(nb)) + nb
    return out


def fuel_payload(fake: bool) -> bytes:
    cents = [[0xFFFF] * 3 for _ in range(5)]
    if fake:
        cents = [[3184, 3364, 3372], [3184, 3184, 3372], [3184, 3364, 3392],
                 [3184, 3364, 3372], [3184, 3364, 3372]]
    else:
        import requests
        data = requests.get(FUEL_URL, timeout=10).json()
        for entry in data:
            t = entry.get("type", {}).get("en")
            if t not in FUEL_TYPES:
                continue
            ti = FUEL_TYPES.index(t)
            for p in entry.get("prices", []):
                v = p.get("vendor", {}).get("en")
                if v in FUEL_BRANDS:
                    try:
                        cents[FUEL_BRANDS.index(v)][ti] = int(round(float(p["price"]) * 100))
                    except (ValueError, KeyError):
                        pass
    out = struct.pack("<BI", PROTO_VER, int(time.time()))
    for b in range(5):
        for t in range(3):
            out += struct.pack("<H", cents[b][t])
    return out



# ---- protocol v3 -----------------------------------------------------------

def screencfg_payload(pages) -> bytes:
    """pages: list of (flags, [(type, inst) x<=3]). flags may be a bool
    (True=large) or a raw flags int (3 = large|split)."""
    out = struct.pack("<BB", PROTO_V3, len(pages))
    for flags, cards in pages:
        slots = (list(cards) + [(0, 0)] * 3)[:3]
        out += struct.pack("<B", int(flags))
        for t, i in slots:
            out += struct.pack("<BB", t, i)
    return out


LAYOUT_DEFAULT = [
    (False, [(CT_TUNNEL, 0), (CT_TUNNEL, 1), (CT_TUNNEL, 2)]),
    (False, [(CT_ROUTE, 7), (CT_ROUTE, 8), (CT_ROUTE, 9)]),
    (True, [(CT_METERS, 0)]),
    (True, [(CT_FUEL, 0)]),
]

LAYOUT_DEMO = [
    (False, [(CT_TUNNEL, 0), (CT_ROUTE, 7), (CT_HOLIDAY, 0)]),
    (False, [(CT_WEATHER, 0), (CT_AQHI, 0), (CT_HOSPITAL, 0)]),
    (False, [(CT_TRANSIT, 0), (CT_TRANSIT, 1), (CT_CARPARK, 0)]),
    (False, [(CT_TIDE, 0), (CT_HSI, 0), (CT_FX, 0)]),
    (True, [(CT_METERS, 0)]),
    (True, [(CT_FUEL, 0)]),
]


# 巴士站牌 skin: one large TransitBoard page; it renders transit inst 0..3
LAYOUT_BUSPOLE = [(True, [(CT_TRANSIT_BOARD, 0)])]

BUSPOLE_LABELS = [
    (CT_TRANSIT, 0, "270A往粉嶺站(循環線)"),
    (CT_TRANSIT, 1, "270B往奧運站"),
    (CT_TRANSIT, 2, "273A往華明(循環線)"),
    (CT_TRANSIT, 3, "273往粉嶺站(循環線)"),
]

def buspole_records():
    return [
        (CT_TRANSIT, 0, bytes([15, 36, 0xFF, 0])),
        (CT_TRANSIT, 1, bytes([11, 31, 0xFF, 0])),
        (CT_TRANSIT, 2, bytes([5, 13, 0xFF, 0])),
        (CT_TRANSIT, 3, bytes([6, 14, 0xFF, 0])),
    ]

CT_MTR_BOARD = 0x1B
LAYOUT_MTRBOARD = [(True, [(CT_MTR_BOARD, 0)])]

# MTR labels are "站名往總站" (station往terminus) — the skin shows 往terminus.
MTRBOARD_LABELS = [
    (CT_TRANSIT, 0, "調景嶺往寶琳"),
    (CT_TRANSIT, 1, "旺角往中環"),
    (CT_TRANSIT, 2, "太古往柴灣"),
    (CT_TRANSIT, 3, "屯門往烏溪沙"),
]

def mtrboard_records():
    # flags high nibble = line-colour index (3 將軍澳綫 purple, 0 荃灣綫 red,
    # 2 港島綫 blue, 5 屯馬綫 brown). eta1/eta2 minutes (0xFE = arriving).
    return [
        (CT_TRANSIT, 0, bytes([2, 6, 0xFF, (3 << 4)])),
        (CT_TRANSIT, 1, bytes([0xFE, 4, 0xFF, (0 << 4)])),
        (CT_TRANSIT, 2, bytes([3, 9, 0xFF, (2 << 4)])),
        (CT_TRANSIT, 3, bytes([5, 12, 0xFF, (5 << 4)])),
    ]

# Split page (portrait top/bottom): TransitBoard (bus) inst 0 reads transit
# 0..3, MtrBoard inst 1 reads transit 4..7. flags 1|2 = large|split.
LAYOUT_SPLIT = [(3, [(CT_TRANSIT_BOARD, 0), (CT_MTR_BOARD, 1)])]

SPLIT_LABELS = [
    (CT_TRANSIT, 0, "270A往粉嶺站(循環線)"),
    (CT_TRANSIT, 1, "270B往奧運站"),
    (CT_TRANSIT, 2, "273A往華明(循環線)"),
    (CT_TRANSIT, 3, "273往粉嶺站(循環線)"),
    (CT_TRANSIT, 4, "調景嶺往寶琳"),
    (CT_TRANSIT, 5, "旺角往中環"),
    (CT_TRANSIT, 6, "太古往柴灣"),
    (CT_TRANSIT, 7, "屯門往烏溪沙"),
]

def split_records():
    return [
        (CT_TRANSIT, 0, bytes([15, 36, 0xFF, 0])),
        (CT_TRANSIT, 1, bytes([11, 31, 0xFF, 0])),
        (CT_TRANSIT, 2, bytes([5, 13, 0xFF, 0])),
        (CT_TRANSIT, 3, bytes([6, 14, 0xFF, 0])),
        (CT_TRANSIT, 4, bytes([2, 6, 0xFF, (3 << 4)])),
        (CT_TRANSIT, 5, bytes([0xFE, 4, 0xFF, (0 << 4)])),
        (CT_TRANSIT, 6, bytes([3, 9, 0xFF, (2 << 4)])),
        (CT_TRANSIT, 7, bytes([5, 12, 0xFF, (5 << 4)])),
    ]


def widget_batch(records) -> bytes:
    """records: list of (type, inst, payload bytes)"""
    out = struct.pack("<BB", PROTO_V3, len(records))
    for t, i, pl in records:
        out += struct.pack("<BBB", t, i, len(pl)) + pl
    return out


def card_labels(entries) -> bytes:
    """entries: list of (type, inst, label str)"""
    out = struct.pack("<BB", PROTO_V3, len(entries))
    for t, i, label in entries:
        nb = b""  # ≤40 bytes (kCardLabelMax), never splitting a UTF-8 char
        for ch in label:
            cb = ch.encode()
            if len(nb) + len(cb) > 40:
                break
            nb += cb
        out += struct.pack("<BBB", t, i, len(nb)) + nb
    return out


def demo_widget_records():
    return [
        (CT_HOLIDAY, 0, struct.pack("<BBBB", 3, 10, 1, 6) + "國慶日".encode()[:6]),
        (CT_WEATHER, 0, struct.pack("<bBBHBbb", 31, 78, 63, 1 << 5, 55, 33, 27)),
        (CT_AQHI, 0, bytes([4, 7, 2, 0])),
        (CT_HOSPITAL, 0, bytes([3, 0])),
        (CT_TRANSIT, 0, bytes([3, 11, 23, 0])),
        (CT_TRANSIT, 1, bytes([0xFE, 8, 0xFF, 0])),
        (CT_CARPARK, 0, struct.pack("<HHB", 42, 389, 0)),
        (CT_TIDE, 0, struct.pack("<BHB", 0, 8 * 60 + 32, 21) + struct.pack("<BHB", 1, 15 * 60 + 4, 6)),
        (CT_HSI, 0, struct.pack("<IhB", 2450050, 209, 1)),
        (CT_FX, 0, struct.pack("<B", 2) + struct.pack("<BI", 1, 78394) + struct.pack("<BI", 5, 48335)),
    ]


DEMO_LABELS = [
    (CT_ROUTE, 7, "獅隧"),
    (CT_HOSPITAL, 0, "將軍澳"),
    (CT_TRANSIT, 0, "296D往尚德"),
    (CT_TRANSIT, 1, "將軍澳往寶琳"),
    (CT_CARPARK, 0, "淘大商場"),
    (CT_TIDE, 0, "鰂魚涌"),
]


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fake", action="store_true", help="use fake data, no network")
    ap.add_argument("--token", help="pairing token hex (from the boot 'Pair URL' log or QR)")
    ap.add_argument("--layout",
                    choices=["default", "demo", "buspole", "mtrboard", "split", "stack",
                             "heavy", "skins"],
                    help="push a v3 ScreenConfig (requires proto>=3 firmware)")
    ap.add_argument("--orient", type=int, choices=[0, 1, 2, 3],
                    help="set screen orientation: 0 landscape, 1 portrait, "
                         "2 landscape-180, 3 portrait-180")
    args = ap.parse_args()

    print("Scanning for CYD-DASH ...")
    dev = await BleakScanner.find_device_by_name("CYD-DASH", timeout=15)
    if not dev:
        sys.exit("CYD-DASH not found — is the board powered?")
    print(f"Found {dev.address}, connecting ...")

    async with BleakClient(dev) as client:
        status = await client.read_gatt_char(UUID_STATUS)
        proto_ver, fw_maj, fw_min = status[0], status[1], status[2]
        print(f"Connected. fw {fw_maj}.{fw_min} proto {proto_ver}")
        assert proto_ver in (PROTO_VER, PROTO_V3), f"unknown protocol {proto_ver}"
        if args.layout and proto_ver < PROTO_V3:
            sys.exit("--layout needs a v3 board (flash v0.3 firmware first)")

        loop = asyncio.get_running_loop()
        wants_meters = asyncio.Event()
        wants_journey = asyncio.Event()

        def on_command(_, data: bytearray):
            op = data[0] if data else 0
            print(f"<< command 0x{op:02x}")
            if op == 0x01:
                loop.call_soon_threadsafe(wants_meters.set)
            elif op in (0x02, 0x03):
                loop.call_soon_threadsafe(wants_journey.set)

        await client.start_notify(UUID_COMMAND, on_command)

        # App-layer auth: present the token BEFORE any data write, or the
        # firmware (APP_TOKEN_REQUIRED) rejects everything and shows its QR.
        if args.token:
            await client.write_gatt_char(UUID_AUTH, bytes.fromhex(args.token), response=True)
            print(f">> auth token ({len(args.token)//2} B)")
        else:
            print("!! no --token given; firmware will reject writes and show the QR")

        wants_journey.set()

        async def push_journey():
            await client.write_gatt_char(UUID_TIMESYNC, timesync_payload(), response=True)
            print(">> timesync")
            payload = fake_journey_payload() if args.fake else live_journey_payload()
            await client.write_gatt_char(UUID_JOURNEY, payload, response=True)
            print(f">> journey ({len(payload)} B)")

        # initial extras
        await client.write_gatt_char(UUID_SLOTNAMES, slotnames_payload(), response=True)
        print(">> slotnames")
        fp = fuel_payload(args.fake)
        await client.write_gatt_char(UUID_FUELPRICES, fp, response=True)
        print(f">> fuelprices ({len(fp)} B)")

        if args.layout:
            pages = {"default": LAYOUT_DEFAULT, "demo": LAYOUT_DEMO,
                     "buspole": LAYOUT_BUSPOLE, "mtrboard": LAYOUT_MTRBOARD,
                     "split": LAYOUT_SPLIT,
                     "stack": [(3, [(CT_TRANSIT_BOARD, 0), (CT_WEATHER, 0),
                                    (CT_MTR_BOARD, 1)])],
                     # Stress test: 6 pages, 4 skins + many small cards, to check
                     # the LVGL heap can't be exhausted into a hang.
                     "heavy": [
                         (3, [(CT_TRANSIT_BOARD, 0), (CT_MTR_BOARD, 1)]),
                         (3, [(CT_TRANSIT_BOARD, 2), (CT_WEATHER, 0), (CT_MTR_BOARD, 3)]),
                         (False, [(CT_TUNNEL, 0), (CT_TUNNEL, 1), (CT_TUNNEL, 2)]),
                         (False, [(CT_WEATHER, 0), (CT_AQHI, 0), (CT_HOSPITAL, 0)]),
                         (False, [(CT_TIDE, 0), (CT_CARPARK, 0), (CT_HSI, 0)]),
                         (True, [(CT_FUEL, 0)]),
                     ],
                     # The four new full-screen skins, one per page.
                     "skins": [
                         (True, [(CT_WEATHER_SKIN, 0)]),
                         (True, [(CT_TOLL_SKIN, 0)]),
                         (True, [(CT_CLOCK_SKIN, 0)]),
                         (True, [(CT_TIDE_SKIN, 0)]),
                     ]}[args.layout]
            cfg = screencfg_payload(pages)
            await client.write_gatt_char(UUID_SCREENCFG, cfg, response=True)
            print(f">> screenconfig {args.layout} ({len(pages)} pages, {len(cfg)} B)")
            echo = await client.read_gatt_char(UUID_SCREENCFG)
            print(f"<< screenconfig echo {'OK' if bytes(echo) == cfg else 'MISMATCH!'}")
            if args.layout == "skins":
                wd = widget_batch([
                    (CT_WEATHER, 0, struct.pack("<bBBHBbb", 31, 78, 63, 1 << 5, 55, 33, 27)),
                    (CT_TIDE, 0, struct.pack("<BHB", 0, 8 * 60 + 32, 21)
                                 + struct.pack("<BHB", 1, 15 * 60 + 4, 6)),
                ])
                await client.write_gatt_char(UUID_WIDGETDATA, wd, response=True)
                print(">> widgetdata skins (weather + tide)")
            elif args.layout == "buspole":
                lb = card_labels(BUSPOLE_LABELS)
                await client.write_gatt_char(UUID_CARDLABELS, lb, response=True)
                print(f">> cardlabels ({len(BUSPOLE_LABELS)} bus routes)")
                wd = widget_batch(buspole_records())
                await client.write_gatt_char(UUID_WIDGETDATA, wd, response=True)
                print(f">> widgetdata bus-pole ({len(wd)} B)")
            elif args.layout == "mtrboard":
                lb = card_labels(MTRBOARD_LABELS)
                await client.write_gatt_char(UUID_CARDLABELS, lb, response=True)
                print(f">> cardlabels ({len(MTRBOARD_LABELS)} MTR lines)")
                wd = widget_batch(mtrboard_records())
                await client.write_gatt_char(UUID_WIDGETDATA, wd, response=True)
                print(f">> widgetdata mtr-board ({len(wd)} B)")
            elif args.layout in ("split", "stack"):
                for chunk_start in range(0, len(SPLIT_LABELS), 4):
                    lb = card_labels(SPLIT_LABELS[chunk_start:chunk_start + 4])
                    await client.write_gatt_char(UUID_CARDLABELS, lb, response=True)
                print(f">> cardlabels ({len(SPLIT_LABELS)} bus+MTR)")
                recs = split_records()
                if args.layout == "stack":
                    recs = recs + [(CT_WEATHER, 0,
                                    struct.pack("<bBBHBbb", 31, 78, 63, 1 << 5, 55, 33, 27))]
                for rec_start in range(0, len(recs), 4):
                    wd = widget_batch(recs[rec_start:rec_start + 4])
                    await client.write_gatt_char(UUID_WIDGETDATA, wd, response=True)
                print(f">> widgetdata {args.layout} (bus 0-3 + MTR 4-7"
                      + (" + weather" if args.layout == "stack" else "") + ")")
            elif args.layout == "demo":
                lb = card_labels(DEMO_LABELS)
                await client.write_gatt_char(UUID_CARDLABELS, lb, response=True)
                print(f">> cardlabels ({len(DEMO_LABELS)} labels)")
                wd = widget_batch(demo_widget_records())
                await client.write_gatt_char(UUID_WIDGETDATA, wd, response=True)
                print(f">> widgetdata ({len(wd)} B, all card types)")

        if args.orient is not None:
            if proto_ver < PROTO_V3:
                sys.exit("--orient needs a v3 board")
            await client.write_gatt_char(UUID_DISPLAYCFG,
                                         bytes([PROTO_V3, args.orient]), response=True)
            names = {0: "landscape", 1: "portrait", 2: "landscape-180", 3: "portrait-180"}
            print(f">> displaycfg orient={args.orient} ({names[args.orient]})")

        print("Running. Tap 掃一掃 on the board to test meters. Ctrl-C to quit.")
        while True:
            done, _ = await asyncio.wait(
                [asyncio.create_task(wants_journey.wait()),
                 asyncio.create_task(wants_meters.wait())],
                timeout=130, return_when=asyncio.FIRST_COMPLETED)
            if wants_journey.is_set():
                wants_journey.clear()
                await push_journey()
            if wants_meters.is_set():
                wants_meters.clear()
                await client.write_gatt_char(UUID_METERS, fake_meters_payload(), response=True)
                print(">> meters (fake, Chinese names + LPP)")
            if not done:
                await push_journey()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
