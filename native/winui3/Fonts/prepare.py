# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["fonttools==4.59.2", "brotli==1.1.0"]
# ///
# SPDX-License-Identifier: GPL-3.0-only
"""Prepare the existing Electron icon subset for DirectWrite, in obj only."""
from pathlib import Path
from math import copysign
import re

from fontTools import subset
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

PROJECT = Path(__file__).resolve().parents[1]
SOURCE = PROJECT.parents[1] / "assets/material-symbols-rounded.woff2"
OUTPUT = PROJECT / "obj/Fonts/MaterialSymbolsRounded.ttf"
SYMBOLS = PROJECT / "Rendering/Symbols.cs"

# Visible width and height relative to a 24-unit playback icon box. The
# Material glyphs have different bearings, so em sizing alone makes play
# much smaller than pause and leaves the skip arrows too far from the stop.
TRANSPORT = {
    0xE037: (21, 24), 0xE034: (17, 24),  # play, pause
    0xE044: (24, 20), 0xE045: (24, 20),  # skip
    0xE01F: (24, 13), 0xE020: (24, 13),  # portrait double arrows
    0xE050: (24, 19.5), 0xE04F: (21, 20),
    0xE040: (24, 20), 0xE041: (24, 20), 0xE043: (24, 20),
}
# The two speakers share a cone. Use the two-wave glyph's scale for both.
SHARED_SCALE = {0xE04D: 0xE050}


def shape_pause(outline, em):
    # Push the curved ends toward the corners of each stem and narrow
    # the centre gap to about one fifth of the visible glyph width.
    mid = em / 2
    coords = outline.coordinates
    inner = min(abs(x - mid) for x, y in coords)
    outer = max(abs(x - mid) for x, y in coords)
    height = max(abs(y - mid) for x, y in coords)
    centre = (inner + outer) / 2
    radius = (outer - inner) / 2
    for i, (x, y) in enumerate(coords):
        dx = abs(x - mid) - centre
        edge = 0 if abs(dx) < 1 else copysign(.65 + .35 * abs(dx) / radius, dx)
        u = outer * (.60 + .40 * edge)
        v = .68 * height + .32 * abs(y - mid)
        coords[i] = round(mid + copysign(u, x - mid)), round(mid + copysign(v, y - mid))


def tighten_arrows(code, outline, em):
    # Keep the original Bézier contours. Close the space between the two
    # parts symmetrically for forward and reverse, including inner contours.
    if code not in (0xE044, 0xE045, 0xE01F, 0xE020):
        return
    direction = 1 if code in (0xE044, 0xE01F) else -1
    mid = em / 2
    for i, (x, y) in enumerate(outline.coordinates):
        u = (x - mid) * direction
        if code in (0xE01F, 0xE020):
            u += 36 if u < 0 else -36
        elif u > 130:  # stop bar
            u = 285 - (285 - u) * 1.50
        else:
            u = (u + 285) * 1.19 - 285
            y = mid + (y - mid) * 1.17
        outline.coordinates[i] = (round(mid + direction * u), round(y))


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
    filled = instantiateVariableFont(font, {**axes, "FILL": 1, "wght": 550})
    normal = instantiateVariableFont(font, {**axes, "wght": 450})
    em = normal["head"].unitsPerEm
    for code in (*TRANSPORT, *SHARED_SCALE):
        name = normal.getBestCmap()[code]
        outline = filled["glyf"][name]
        if code == 0xE034:
            shape_pause(outline, em)
        else:
            tighten_arrows(code, outline, em)
        normal["glyf"][name] = outline
        normal["hmtx"][name] = filled["hmtx"][name]
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    normal.save(OUTPUT)
    # The unpackaged Win2D URI loader cannot resolve an ms-appx font.
    # Preserve font metrics for text. The player sizes by visible ink.
    paths = ['<svg xmlns="http://www.w3.org/2000/svg">']
    glyphs = normal.getGlyphSet()

    def ink_bounds(code):
        pen = BoundsPen(glyphs)
        glyphs[normal.getBestCmap()[code]].draw(pen)
        return pen.bounds

    for code in sorted(points):
        glyph = glyphs[normal.getBestCmap()[code]]
        # A tenth of a font unit is under 0.005 px at the largest icon size.
        pen = SVGPathPen(glyphs, ntos=lambda n: f"{n:.1f}".removesuffix(".0"))
        transform = (1, 0, 0, -1, -glyph.width / 2, em / 2)
        reference = SHARED_SCALE.get(code, code)
        if reference in TRANSPORT:
            bounds = ink_bounds(code)
            left, bottom, right, top = bounds
            x0, y0, x1, y1 = bounds if reference == code else ink_bounds(reference)
            width, height = TRANSPORT[reference]
            sx = em * width / (24 * (x1 - x0))
            sy = em * height / (24 * (y1 - y0))
            # Play's visual centre lies slightly left of its bounding centre.
            offset = em * .055 if code == 0xE037 else 0
            transform = (sx, 0, 0, -sy, offset - sx * (left + right) / 2, sy * (bottom + top) / 2)
        glyph.draw(TransformPen(pen, transform))
        paths.append(f'<path id="g{code:04X}" d="{pen.getCommands()}"/>')
    paths.append("</svg>")
    OUTPUT.with_suffix(".svg").write_text("\n".join(paths), encoding="utf-8")


if __name__ == "__main__":
    prepare()
