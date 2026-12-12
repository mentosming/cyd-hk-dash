#!/bin/bash
# 重新生成 firmware CJK 字體 subset + iOS GlyphSet.swift。
#
# 字集規則(見 CLAUDE.md「字體」):
#   20px = 舊 20px 字集 ∪ firmware src/ui/**/*.cpp 全部 CJK ∪ SlotConfig 路線名 ∪ extra vocab
#   16px = 舊 16px 字集(內含 678 街名) ∪ 20px 字集 ∪ catalog 名(車站/醫院/潮汐站)
# 舊字集直接由現有 .c 檔 "Opts:" 頭抽取,所以唔使原始街名 CSV。
#
# 用法: tools/gen_fonts.sh   (要 node/npx;字體檔自動下載去 tools/,已 gitignore)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
FONT="$ROOT/tools/NotoSansTC-Regular.otf"
FONTS_DIR="$ROOT/firmware/src/ui/fonts"

export PATH="/opt/homebrew/bin:$PATH"

if [ ! -f "$FONT" ]; then
  echo "下載 NotoSansTC-Regular.otf…"
  curl -fL -o "$FONT" \
    "https://github.com/notofonts/noto-cjk/raw/main/Sans/SubsetOTF/TC/NotoSansTC-Regular.otf"
fi

python3 - "$ROOT" <<'PY'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1])

def cjk(text):
    return {c for c in text if 0x3400 <= ord(c) <= 0x9FFF or 0xF900 <= ord(c) <= 0xFAFF}

def old_symbols(cfile):
    text = cfile.read_text(errors="ignore")
    m = re.search(r"--symbols (.*?) --size", text, re.S)
    return cjk(m.group(1)) if m else set()

fonts = root / "firmware/src/ui/fonts"
old16 = old_symbols(fonts / "font_cjk_16.c")
old20 = old_symbols(fonts / "font_cjk_20.c")

# firmware UI sources (incl. cards/ and the net-mode OTA screen)
ui = set()
for sub in ["firmware/src/ui", "firmware/src/net"]:
    for pat in ["*.cpp", "*.h"]:
        for p in (root / sub).rglob(pat):
            ui |= cjk(p.read_text(errors="ignore"))

# iOS sources whose CJK strings end up on the board (labels / vocab)
ios = set()
for name in ["SlotConfig.swift", "HospitalService.swift", "TideService.swift"]:
    ios |= cjk((root / "ios-app/Shared" / name).read_text(errors="ignore"))
ios |= cjk((root / "ios-app/HKCarDash/Services/TransitCatalog.swift").read_text(errors="ignore"))
vocab = cjk((root / "tools/font_extra_vocab.txt").read_text(errors="ignore"))

set20 = old20 | ui | ios | vocab          # titles/tabs/labels render at 20px too
set16 = old16 | set20                     # 16px additionally keeps the street names

(fonts / "charset_20.txt").write_text("".join(sorted(set20)))
(fonts / "charset_16.txt").write_text("".join(sorted(set16)))
print(f"20px: {len(set20)} 字  16px: {len(set16)} 字")

# GlyphSet.swift — the app validates custom labels against the REAL board font
glyphs = "".join(sorted(set16)).replace("\\", "\\\\").replace('"', '\\"')
swift = (
    "// 由 tools/gen_fonts.sh 自動生成 — 唔好手改。\n"
    "// 板上 16px 字體嘅完整 CJK 字集;label 驗證用(缺字會顯示方格)。\n"
    "import Foundation\n\n"
    "enum GlyphSet {\n"
    f"    static let cjk16: Set<Character> = Set(\"{glyphs}\")\n\n"
    "    /// True when every CJK char in the label exists in the board font.\n"
    "    static func canRender(_ label: String) -> Bool {\n"
    "        label.allSatisfy { c in\n"
    "            guard let v = c.unicodeScalars.first?.value,\n"
    "                  (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)\n"
    "            else { return true }  // ASCII/symbols always available\n"
    "            return cjk16.contains(c)\n"
    "        }\n"
    "    }\n"
    "}\n"
)
(root / "ios-app/Shared/GlyphSet.swift").write_text(swift)
print("GlyphSet.swift 已生成")
PY

gen() {  # size, charset file, output
  npx --yes lv_font_conv --font "$FONT" \
    -r 0x20-0x7E -r 0x00B0 -r 0x00B7 -r 0x2190-0x2193 \
    --symbols "$(cat "$FONTS_DIR/charset_$1.txt")" \
    --size "$1" --bpp 4 --format lvgl --no-compress \
    --lv-font-name "font_cjk_$1" -o "$FONTS_DIR/font_cjk_$1.c"
  echo "font_cjk_$1.c $(du -h "$FONTS_DIR/font_cjk_$1.c" | cut -f1)"
}
gen 16
gen 20
rm -f "$FONTS_DIR"/charset_*.txt
echo "完成 — 記住 pio run 重新編譯驗證 flash 用量"
