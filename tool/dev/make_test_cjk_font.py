#!/usr/bin/env python3
"""Make the Chinese font the widget tests draw with (test/fonts/).

Tests that measure real widths draw Buddy's text in Roboto with Noto Sans CJK
SC behind it, as an Android phone does (test/support/real_fonts.dart). The
whole font is 16 MB, so the repository keeps a subset of its Regular face:

  * every non-ASCII character in lib/, test/ and assets/ (.dart, .arb, .json),
    so what the app and its tests draw is drawn with its real glyph;
  * the 3,755 common Chinese characters (GB 2312 level 1), kana, CJK
    punctuation and full-width forms, for text added later.

Every Chinese character is 1 em wide in the font. One the subset lacks draws
as the 1 em .notdef box beside other Chinese text, but alone it falls back to
Roboto's narrow box, so test/real_fonts_test.dart fails when a character the
repository uses is missing: run this script again. Widths and line heights are
the full font's. Language-specific forms (`locl`: Japanese, Korean and
Traditional shapes) and vertical forms are left out, halving the file; they
change shapes, not widths.

Needs fontTools (`pip install fonttools`). The source is the Regular face of
Noto Sans CJK SC 2.004, in Debian/Ubuntu's fonts-noto-cjk collection by
default, or any copy of it (`NotoSansCJKsc-Regular.otf` from
https://github.com/notofonts/noto-cjk, with `--font-number 0`).

Usage, from the repository root:
  python3 tool/dev/make_test_cjk_font.py [--source FILE] [--font-number N]
"""
import argparse
import os
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

OUT = os.path.join("test", "fonts", "NotoSansCJKsc-Regular-subset.otf")
SCANNED = ("lib", "test", "assets")
SUFFIXES = (".dart", ".arb", ".json")
RANGES = (
    (0x3000, 0x303F),  # CJK symbols and punctuation
    (0x3040, 0x30FF),  # hiragana, katakana
    (0xFF00, 0xFFEF),  # full-width and half-width forms
)

DROPPED_FEATURES = ("locl", "vert", "vrt2", "vkrn", "vpal", "valt", "vhal")


def repo_characters() -> set[int]:
    found = set()
    for top in SCANNED:
        for root, _, files in os.walk(top):
            for name in files:
                if not name.endswith(SUFFIXES):
                    continue
                with open(os.path.join(root, name), encoding="utf-8", errors="ignore") as f:
                    found.update(ord(c) for c in f.read() if ord(c) > 0x7F)
    return found


def gb2312_level1() -> set[int]:
    chars = set()
    for row in range(0xB0, 0xD8):
        for cell in range(0xA1, 0xFF):
            try:
                chars.add(ord(bytes([row, cell]).decode("gb2312")))
            except UnicodeDecodeError:
                pass  # D7FA-D7FE are unassigned
    return chars


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--source",
        default="/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    )
    # The collection's faces are JP, KR, SC, TC, HK.
    parser.add_argument("--font-number", type=int, default=2)
    args = parser.parse_args()

    font = TTFont(args.source, fontNumber=args.font_number)
    name = font["name"].getDebugName(4)
    if name != "Noto Sans CJK SC":
        sys.exit(f"{args.source} face {args.font_number} is {name!r}, not Noto Sans CJK SC")

    unicodes = repo_characters() | gb2312_level1()
    for first, last in RANGES:
        unicodes.update(range(first, last + 1))

    options = subset.Options()
    options.notdef_outline = True  # a visible 1 em box for a missing character
    options.name_IDs = ["*"]  # keep the copyright and licence records
    options.layout_features = [
        f for f in options.layout_features if f not in DROPPED_FEATURES
    ]
    options.drop_tables += ["DSIG"]
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=sorted(unicodes))
    subsetter.subset(font)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    font.save(OUT)
    glyphs = font["maxp"].numGlyphs
    print(f"{OUT}: {glyphs} glyphs, {os.path.getsize(OUT)} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
