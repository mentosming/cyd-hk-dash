// Drop CJK chars the board's 16px font lacks, so a dynamically-pushed label
// (e.g. a free-form traffic-news headline) never renders as a □ box. Kept out of
// the auto-generated GlyphSet.swift so gen_fonts.sh won't overwrite it.
import Foundation

extension GlyphSet {
    /// Keep ASCII/digits/symbols and any CJK char present in the board font;
    /// silently drop CJK the font is missing.
    static func sanitize(_ label: String) -> String {
        String(label.filter { c in
            guard let v = c.unicodeScalars.first?.value,
                  (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
            else { return true }
            return cjk16.contains(c)
        })
    }
}
