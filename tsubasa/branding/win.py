#!/usr/bin/env python3
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
"""Windows' icons, in out/win/, from icons/sky.png: the app's, a web page's, a PDF's, and the Start
menu's tiles. Needs Pillow. Run it after changing the app icon, then apply.sh.

    python tsubasa/branding/win.py
"""
import io
import struct
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
OUT = HERE / "out" / "win"
SIZES = (16, 20, 24, 32, 40, 48, 64, 256)


def app():
    """The tile alone, without the margin macOS leaves round it."""
    im = Image.open(HERE / "icons" / "sky.png").convert("RGBA")
    return im.crop(im.getchannel("A").getbbox())


def paper(tile, band=None):
    """A sheet with a folded corner, the tile on it, and for a PDF a red band."""
    w, h, k = 768, 1000, 200
    im = Image.new("RGBA", (1024, 1024))
    x, y = (1024 - w) // 2, (1024 - h) // 2
    sheet = Image.new("L", im.size)
    d = ImageDraw.Draw(sheet)
    d.rounded_rectangle((x, y, x + w, y + h), 44, fill=255)
    d.polygon([(x + w - k, y), (x + w + 1, y), (x + w + 1, y + k)], fill=0)
    shade = sheet.filter(ImageFilter.GaussianBlur(9)).point(lambda a: a * 90 // 255)
    im.paste((20, 30, 50, 255), (0, 0), shade)
    im.paste((250, 251, 253, 255), (0, 0), sheet)
    d = ImageDraw.Draw(im)
    d.polygon([(x + w - k, y), (x + w - k, y + k), (x + w, y + k)], fill=(205, 213, 226, 255))
    if band:
        strip = Image.new("L", im.size)
        ImageDraw.Draw(strip).rectangle((0, y + h - 210, 1024, 1024), fill=255)
        im.paste(band, (0, 0), Image.composite(sheet, Image.new("L", im.size), strip))
    size = 500
    im.alpha_composite(tile.resize((size, size), Image.LANCZOS), ((1024 - size) // 2, y + (230 if band else 300)))
    return im


def ico(im, path):
    """An .ico: bitmaps up to 64 px (Chromium reads those itself), a PNG at 256."""
    entries, data = [], []
    for s in SIZES:
        small = im.resize((s, s), Image.LANCZOS)
        if s == 256:
            b = io.BytesIO()
            small.save(b, "PNG", optimize=True)
            raw = b.getvalue()
        else:
            row = (s + 31) // 32 * 4
            pixels = small.transpose(Image.FLIP_TOP_BOTTOM)
            alpha = pixels.getchannel("A")
            mask = b"".join(
                sum((alpha.getpixel((x, y)) == 0) << (row * 8 - 1 - x) for x in range(s)).to_bytes(row, "big") for y in range(s))
            raw = struct.pack("<IiiHHIIiiII", 40, s, s * 2, 1, 32, 0, 0, 0, 0, 0, 0) + pixels.tobytes("raw", "BGRA") + mask
        entries.append((s % 256, len(raw)))
        data.append(raw)
    at = 6 + 16 * len(entries)
    head = struct.pack("<HHH", 0, 1, len(entries))
    for s, n in entries:
        head += struct.pack("<BBBBHHII", s, s, 0, 0, 1, 32, n, at)
        at += n
    path.write_bytes(head + b"".join(data))


def tile(im, size, inner, path):
    """A Start menu tile: the icon in the middle of a clear square."""
    out = Image.new("RGBA", (size, size))
    out.alpha_composite(im.resize((inner, inner), Image.LANCZOS), ((size - inner) // 2,) * 2)
    out.save(path, optimize=True)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    a = app()
    ico(a, OUT / "app.ico")
    ico(paper(a), OUT / "page.ico")
    ico(paper(a, (214, 60, 52, 255)), OUT / "pdf.ico")
    # Chromium's are 600 and 176 px with their picture 220 and 118 px.
    tile(a, 600, 220, OUT / "Logo.png")
    tile(a, 176, 118, OUT / "SmallLogo.png")
    print(f"{len(list(OUT.iterdir()))} files in {OUT}")


if __name__ == "__main__":
    main()
