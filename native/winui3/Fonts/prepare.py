# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["fonttools==4.59.2", "brotli==1.1.0"]
# ///
# SPDX-License-Identifier: GPL-3.0-only
"""Prepare the existing Electron icon subset for DirectWrite, in obj only."""
from pathlib import Path
import re

from fontTools import subset
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

PROJECT = Path(__file__).resolve().parents[1]
SOURCE = PROJECT.parents[1] / "assets/material-symbols-rounded.woff2"
OUTPUT = PROJECT / "obj/Fonts/MaterialSymbolsRounded.ttf"
SYMBOLS = PROJECT / "Rendering/Symbols.cs"


def prepare():
    font = TTFont(SOURCE, recalcTimestamp=False)
    font.flavor = None
    points = {int(c, 16) for c in re.findall(r'\\u([0-9A-F]{4})', SYMBOLS.read_text("utf-8"))}
    cmap = font.getBestCmap()
    if not points or not points.issubset(cmap):
        raise ValueError(f"Missing Material Symbols code points: {points - cmap.keys()}")
    subsetter = subset.Subsetter(options=subset.Options(layout_features=[]))
    subsetter.populate(unicodes=points)
    subsetter.subset(font)
    axes = {a.axisTag: a.defaultValue for a in font["fvar"].axes}
    # Electron uses FILL=1 for the transport and the default strokes elsewhere.
    filled = instantiateVariableFont(font, {**axes, "FILL": 1})
    normal = instantiateVariableFont(font, axes)
    for code in (0xE034, 0xE037, 0xE044, 0xE045):
        name = normal.getBestCmap()[code]
        normal["glyf"][name] = filled["glyf"][name]
        normal["hmtx"][name] = filled["hmtx"][name]
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    normal.save(OUTPUT)
    # The unpackaged Win2D URI loader cannot resolve an ms-appx font.
    # Use the exact same glyphs and metrics on the Direct2D drawing surface.
    paths = ['<svg xmlns="http://www.w3.org/2000/svg">']
    glyphs = normal.getGlyphSet()
    em = normal["head"].unitsPerEm
    for code in sorted(points):
        glyph = glyphs[normal.getBestCmap()[code]]
        pen = SVGPathPen(glyphs)
        glyph.draw(TransformPen(pen, (1, 0, 0, -1, -glyph.width / 2, em / 2)))
        paths.append(f'<path id="g{code:04X}" d="{pen.getCommands()}"/>')
    paths.append("</svg>")
    OUTPUT.with_suffix(".svg").write_text("\n".join(paths), encoding="utf-8")


if __name__ == "__main__":
    prepare()
