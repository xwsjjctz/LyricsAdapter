# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["fonttools==4.59.2", "brotli==1.1.0"]
# ///
"""Refresh the checked-in variable icon font with `npm run assets:icons`."""

import argparse
from io import BytesIO
from pathlib import Path
import re

from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "node_modules/material-symbols/material-symbols-rounded.woff2"
TARGET = ROOT / "assets/material-symbols-rounded.woff2"
SYMBOLS = ROOT / "winui3/Rendering/Symbols.cs"
# Retain ligatures used by the frozen client and recovery app.
EXTRA_ICONS: set[str] = set()
LITERAL = re.compile(r'''[>'"`]\s*([a-z0-9_]+)\s*(?=[<'"`])''')


def ligatures(font):
    # The package's TypeScript list omits aliases such as expand_more.
    chars = {glyph: chr(code) for code, glyph in font.getBestCmap().items() if code < 128}
    for lookup in font["GSUB"].table.LookupList.Lookup:
        for subtable in lookup.SubTable:
            table = getattr(subtable, "ExtSubTable", subtable)
            for first, rules in getattr(table, "ligatures", {}).items():
                for rule in rules:
                    name = "".join(chars[g] for g in [first, *rule.Component])
                    yield name, rule.LigGlyph


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail instead of updating the asset")
    args = parser.parse_args()
    candidates = EXTRA_ICONS.copy()
    for path in (ROOT / "legacy/electron/src").rglob("*"):
        if path.suffix in {".ts", ".tsx", ".css", ".html"}:
            candidates.update(LITERAL.findall(path.read_text(encoding="utf-8")))

    font = TTFont(SOURCE, recalcTimestamp=False)
    # WinUI uses code points directly even when there is no legacy ligature.
    points = {int(c, 16) for c in re.findall(r'\\u([0-9A-Fa-f]{4})', SYMBOLS.read_text("utf-8"))}
    if not points or not points.issubset(font.getBestCmap()):
        raise SystemExit(f"Check WinUI icon code points: {points - font.getBestCmap().keys()}")
    icons = dict(ligatures(font))
    names = candidates & icons.keys()
    if not names or EXTRA_ICONS - names:
        raise SystemExit(f"Check Material Symbols source and extra icons: {EXTRA_ICONS - names}")
    # Keeping just the input letters with default GSUB closure would pull in
    # almost the entire font. Keep only the selected output glyphs as well.
    subsetter = subset.Subsetter(options=subset.Options(layout_closure=False))
    subsetter.populate(unicodes=points, text="".join(sorted(names)), glyphs={icons[name] for name in names})
    subsetter.subset(font)
    output = BytesIO()
    font.save(output)
    data = output.getvalue()
    packed = TTFont(BytesIO(data))
    missing = (names - dict(ligatures(packed)).keys()) | (points - packed.getBestCmap().keys())
    if missing:
        raise SystemExit(f"Missing ligatures: {sorted(missing)}")
    if args.check:
        if not TARGET.exists() or TARGET.read_bytes() != data:
            raise SystemExit("Material Symbols subset is stale. Run npm run assets:icons.")
    else:
        TARGET.write_bytes(data)
    print(f"{len(names)} Material Symbols: {SOURCE.stat().st_size:,} -> {len(data):,} bytes")


if __name__ == "__main__":
    main()
