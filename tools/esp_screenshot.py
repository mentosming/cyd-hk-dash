#!/usr/bin/env python3
"""Capture the ESP32-S3 (JC4827W543C) screen over USB serial.

The firmware (built with -D DASH_SCREENSHOT, S3 only) answers a single 's' byte
with a base64 RGB565 dump framed by SHOT_BEGIN / SHOT_END. This reassembles it
into a PNG so the on-board LVGL UI can be inspected directly.

    uv run --with pyserial --with pillow python tools/esp_screenshot.py [--port /dev/cu.usbmodem*] [--out shot.png]

The S3 uses native USB-CDC (no auto-reset from DTR/RTS), so opening the port is
safe. If the board is mid BLE-connection it still answers — the snapshot is of
whatever is currently on screen.
"""
import argparse
import base64
import glob
import sys
import time

import serial
from PIL import Image


def find_port() -> str:
    for pat in ("/dev/cu.usbmodem*", "/dev/cu.usbserial-*", "/dev/cu.wchusbserial*"):
        hits = sorted(glob.glob(pat))
        if hits:
            return hits[0]
    sys.exit("no serial port found (plug in the S3 board)")


def rgb565_to_png(raw: bytes, w: int, h: int, out: str) -> None:
    # LVGL RGB565 little-endian: each pixel is [lo, hi] -> hi<<8 | lo.
    px = bytearray(w * h * 3)
    for i in range(w * h):
        v = raw[2 * i] | (raw[2 * i + 1] << 8)
        r = (v >> 11) & 0x1F
        g = (v >> 5) & 0x3F
        b = v & 0x1F
        px[3 * i] = (r << 3) | (r >> 2)
        px[3 * i + 1] = (g << 2) | (g >> 4)
        px[3 * i + 2] = (b << 3) | (b >> 2)
    Image.frombytes("RGB", (w, h), bytes(px)).save(out)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default=None)
    ap.add_argument("--out", default="esp_shot.png")
    ap.add_argument("--timeout", type=float, default=8.0)
    args = ap.parse_args()

    port = args.port or find_port()
    ser = serial.Serial(port, 115200, timeout=0.5)
    ser.dtr = True  # native USB-CDC: no reset, just gates output on some stacks
    ser.reset_input_buffer()
    ser.write(b"s")
    ser.flush()

    # Scan for the framing header, tolerating any boot/log lines in between.
    deadline = time.time() + args.timeout
    w = h = 0
    while time.time() < deadline:
        line = ser.readline().decode("ascii", "ignore").strip()
        if line.startswith("SHOT_ERR"):
            sys.exit(f"board error: {line}")
        if line.startswith("SHOT_BEGIN"):
            _, sw, sh, _fmt = line.split()
            w, h = int(sw), int(sh)
            break
    else:
        sys.exit("no SHOT_BEGIN (is the firmware built with -D DASH_SCREENSHOT?)")

    b64 = []
    while time.time() < deadline:
        line = ser.readline().decode("ascii", "ignore").strip()
        if line == "SHOT_END":
            break
        b64.append(line)
    ser.close()

    raw = base64.b64decode("".join(b64))
    want = w * h * 2
    if len(raw) < want:
        sys.exit(f"short read: {len(raw)}/{want} bytes")
    rgb565_to_png(raw[:want], w, h, args.out)
    print(f"saved {args.out} ({w}x{h})")


if __name__ == "__main__":
    main()
