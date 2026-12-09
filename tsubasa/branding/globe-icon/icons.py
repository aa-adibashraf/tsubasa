#!/usr/bin/env python3
"""The app icon since 2026-12-08: the globe with the white wing, from a picture (source.jpg, the
whole icon on a light grid). Cuts the blue tile out of it and writes, for each colourway:

  ../icons/art/<name>.png  the artwork full bleed (1024; the tile filling it, square corners):
                           Icon Composer's layer, which macOS rounds itself
  ../icons/<name>.png      the finished icon (1024 canvas, the tile at 100..924, corners of 185)

The colourways are the picture with its hues turned (the globe's pale blue turns with the tile's)
or its colour taken out. Needs Pillow.

  python3 tsubasa/branding/globe-icon/icons.py [names]
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
ICONS = HERE.parent / "icons"

# The blue tile in source.jpg (measured): 130..893 on both axes, a lighter rim on its edge; the
# cut stays inside it.
CUT = (137, 137, 887, 887)


def art():
    return Image.open(HERE / "source.jpg").convert("RGB").crop(CUT).resize((1024, 1024), Image.LANCZOS)


def turn(img, degrees=0.0, sat=1.0, dark=0.0, value=1.0):
    """Hue turned by `degrees`; saturation times `sat`; coloured parts darker by `dark` (0..1, by
    how coloured they were: the tile darkens, the white wing doesn't); everything times `value`."""
    hs, ss, vs = img.convert("HSV").split()
    shift = round(degrees / 360 * 256)
    h = hs.point(lambda x: (x + shift) % 256)
    sp, vp = ss.load(), vs.load()
    w, ht = img.size
    out_v = Image.new("L", img.size)
    ov = out_v.load()
    for y in range(ht):
        for x in range(w):
            k = sp[x, y] / 255
            ov[x, y] = max(0, min(255, round(vp[x, y] * (1 - dark * k) * value)))
    s2 = ss.point(lambda x: max(0, min(255, round(x * sat))))
    return Image.merge("HSV", (h, s2, out_v)).convert("RGB")


COLOURWAYS = {
    "sky": {},
    "midnight": {"degrees": 12, "dark": 0.62},
    "amethyst": {"degrees": 52},
    "rose": {"degrees": 118},
    "sunset": {"degrees": 165, "sat": 1.05},
    "jade": {"degrees": -58},
    "graphite": {"sat": 0.06, "dark": 0.52},
    "noir": {"sat": 0.0, "dark": 0.88},
}


def tile(artwork, size=1024, margin=100, radius=185):
    """The finished icon: the artwork in a rounded tile, `margin` from the canvas's edge, corners of
    `radius` (in an 824 tile's units)."""
    inner = size - 2 * margin
    k = 4  # the mask drawn 4x and brought down, for smooth corners
    mask = Image.new("L", (inner * k, inner * k), 0)
    r = radius * inner / 824
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, inner * k - 1, inner * k - 1), radius=r * k, fill=255)
    mask = mask.resize((inner, inner), Image.LANCZOS)
    body = artwork.resize((inner, inner), Image.LANCZOS).convert("RGBA")
    body.putalpha(mask)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.alpha_composite(body, (margin, margin))
    return out


def main():
    names = sys.argv[1:] or list(COLOURWAYS)
    base = art()
    (ICONS / "art").mkdir(parents=True, exist_ok=True)
    for name in names:
        a = turn(base, **COLOURWAYS[name]) if COLOURWAYS[name] else base
        a.save(ICONS / "art" / f"{name}.png", optimize=True)
        tile(a).save(ICONS / f"{name}.png", optimize=True)
        print(name)


if __name__ == "__main__":
    main()
