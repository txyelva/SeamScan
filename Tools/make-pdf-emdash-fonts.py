#!/usr/bin/env python3
"""Derive the two one-glyph export faces from the bundled Noto Serif SC subsets.

Run with fontTools installed when updating those subsets. No runtime dependency.
"""
from io import BytesIO
from pathlib import Path
import struct
import zlib

from fontTools import subset
from fontTools.ttLib import TTFont


FONTS = Path(__file__).resolve().parents[1] / "Packages/ScanSewKit/Sources/ScanKit/Resources/Fonts"
EM_DASH = 0x2014
HORIZONTAL_BAR = 0x2015


def derive(weight):
    source_name = f"ScanSewNotoSerifSC-{weight}"
    bundled = (FONTS / f"{source_name}.ttf.deflate").read_bytes()
    font = TTFont(BytesIO(zlib.decompress(bundled[4:], -15)), recalcTimestamp=False)
    cmap = font.getBestCmap()
    em_dash, localized = cmap[EM_DASH], cmap[HORIZONTAL_BAR]
    # The upstream zh-Hans locl substitution paints the horizontal bar glyph for
    # an em dash. Keep those outlines and metrics while giving the glyph one code point.
    assert any(
        getattr(getattr(table, "ExtSubTable", table), "mapping", {}).get(em_dash) == localized
        for lookup in font["GSUB"].table.LookupList.Lookup for table in lookup.SubTable
    ), "The source font changed its em dash substitution; recheck the export face."
    for table in font["cmap"].tables:
        if table.isUnicode() and table.cmap.get(EM_DASH) == em_dash:
            table.cmap[EM_DASH] = localized

    options = subset.Options()
    options.layout_features = []
    options.name_IDs = ["*"]
    subsetter = subset.Subsetter(options=options)
    subsetter.populate(unicodes=[EM_DASH])
    subsetter.subset(font)
    assert set(font.getBestCmap()) == {EM_DASH}
    for record in font["name"].names:
        record.string = record.toUnicode().replace("ScanSew Noto Serif SC", "ScanSew PDF Em Dash").replace(
            "ScanSewNotoSerifSC", "ScanSewPDFEmDash"
        )
    target = BytesIO()
    font.save(target)
    data = target.getvalue()
    compressor = zlib.compressobj(level=9, wbits=-15)
    encoded = struct.pack("<I", len(data)) + compressor.compress(data) + compressor.flush()
    (FONTS / f"ScanSewPDFEmDash-{weight}.ttf.deflate").write_bytes(encoded)


if __name__ == "__main__":
    for face in ("Regular", "SemiBold"):
        derive(face)
