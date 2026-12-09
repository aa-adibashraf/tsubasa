#!/usr/bin/env python3
"""Builds Tsubasa's branding files into out/: the app icon from icons/art/sky.png (the globe with
the white wing, made by globe-icon/icons.py), the small monochrome marks from logo.svg.

Needs rsvg-convert (Homebrew librsvg), Pillow, and Xcode 26's actool (through
Chromium's tools/mac/icons/compile_car.py, which needs a Chromium checkout:
pass its src folder with --chromium). Run it again after changing the logo.

  python3 tsubasa/branding/make.py --chromium $TSUBASA_WORK/chromium/ungoogled-macos/build/src

The wordmark uses Geist (SIL OFL 1.1), from tsubasa/retired/tsubasa-ui/fonts/.
"""
import argparse, base64, io, json, re, shutil, subprocess, sys, tempfile
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
OUT = HERE / "out"
FONT = HERE.parent / "retired/tsubasa-ui/fonts/geist.ttf"

# The app icon: Sky, the globe and the white wing on deep blue (icons/art/sky.png, the artwork full
# bleed; globe-icon/icons.py rounds it into a tile). The coloured vector mark takes its blue.
sys.path.insert(0, str(HERE / "globe-icon"))
from icons import tile as icon_tile  # noqa: E402
ART = Image.open(HERE / "icons/art/sky.png").convert("RGB")
SKY = "#0B44C4"
INK = "#FFFFFF"

logo_svg = (HERE / "logo.svg").read_text()
paths = re.findall(r'<path d="([^"]+)"', logo_svg)
tx, ty = map(float, re.search(r'translate\(([-\d.]+) ([-\d.]+)\)', logo_svg).groups())


def glyph(fill, scale=1.0, dx=0.0, dy=0.0):
    """The logo's paths as SVG, in a 512 box moved and scaled."""
    body = "".join(f'<path d="{d}"/>' for d in paths)
    return (f'<g transform="translate({dx} {dy}) scale({scale}) translate({tx} {ty})" '
            f'fill="{fill}">{body}</g>')


def app_icon(path, w, margin=100, radius=185):
    """The Sky app icon, w pixels square: its tile `margin` from the edge of a 1024 canvas, corners
    of `radius` (in an 824 tile's units)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    img = icon_tile(ART, 1024, margin, radius)
    if w != 1024:
        img = img.resize((w, w), Image.LANCZOS)
    img.save(path, optimize=True)


def app_icon_svg(size, radius):
    """The app icon as an SVG (the picture inside, at size), full bleed with corners of radius."""
    buf = io.BytesIO()
    icon_tile(ART, 1024, 0, radius).resize((size * 2, size * 2), Image.LANCZOS).save(buf, "PNG", optimize=True)
    data = base64.b64encode(buf.getvalue()).decode()
    return (f'<svg width="{size}" height="{size}" viewBox="0 0 {size} {size}" xmlns="http://www.w3.org/2000/svg">'
            f'<image width="{size}" height="{size}" href="data:image/png;base64,{data}"/></svg>\n')


def render(svg, path, w, h=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", suffix=".svg", delete=False) as f:
        f.write(svg)
    subprocess.run(["rsvg-convert", "-w", str(w), "-h", str(h or w), f.name, "-o", str(path)], check=True)


def wordmark(path, h, colour):
    """Glyph + "Tsubasa", h pixels high (Helium's are 140x32 and 280x64)."""
    w = int(h * 140 / 32)
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    gl = OUT / "tmp_glyph.png"
    render(f'<svg width="512" height="512" viewBox="0 0 512 512" xmlns="http://www.w3.org/2000/svg">{glyph(colour)}</svg>', gl, h)
    img.alpha_composite(Image.open(gl).convert("RGBA"), (0, 0))
    font = ImageFont.truetype(str(FONT), int(h * 0.72))
    d = ImageDraw.Draw(img)
    box = d.textbbox((0, 0), "Tsubasa", font=font)
    d.text((int(h * 1.12), (h - (box[3] - box[1])) / 2 - box[1]), "Tsubasa", font=font, fill=colour)
    img.save(path, optimize=True)
    gl.unlink()


def vector_icon(canvas, coloured):
    """Chromium's .icon format (components/vector_icons): the logo's cubic paths."""
    s = canvas / 512
    lines = ["// Copyright 2026 Adib Ashraf",
             "// You can use, redistribute, and/or modify this source code under",
             "// the terms of the GPL-3.0 license that can be found in the LICENSE file.", "",
             f"CANVAS_DIMENSIONS, {canvas},"]
    f = lambda v: (f"{v:.2f}".rstrip("0").rstrip(".") + "f") if v != int(v) else str(int(v))
    if coloured:
        lines += ["NEW_PATH,", "PATH_COLOR_ARGB, 0xFF, 0x2B, 0x6B, 0xEE,",
                  f"ROUND_RECT, 0, 0, {canvas}, {canvas}, {f(canvas * 67 / 256)},", "NEW_PATH,",
                  "PATH_COLOR_ARGB, 0xFF, 0xFF, 0xFF, 0xFF,"]
        k, off = s * 0.78, canvas * 0.11
    else:
        k, off = s, 0
    lines.append("FILL_RULE_NONZERO,")
    for d in paths:
        nums = [float(n) for n in re.findall(r"-?[\d.]+", d)]
        pts = [((x + tx) * k + off, (y + ty) * k + off) for x, y in zip(nums[0::2], nums[1::2])]
        lines.append(f"MOVE_TO, {f(pts[0][0])}, {f(pts[0][1])},")
        for i in (1, 4):
            c = pts[i:i + 3]
            lines.append("CUBIC_TO, " + ", ".join(f"{f(x)}, {f(y)}" for x, y in c) + ",")
        lines.append("CLOSE,")
    lines[-1] = "CLOSE"
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chromium", required=True, help="Chromium src folder (for compile_car.py)")
    a = ap.parse_args()
    shutil.rmtree(OUT, ignore_errors=True)
    b = OUT / "branding"
    app_icon(b / "app_icon/raw.png", 1024)
    app_icon(b / "app_icon/file.png", 512, 0, 230)
    for n in (256, 128, 64, 48, 32, 24, 16):
        app_icon(OUT / f"generated/product_icon/{n}x{n}.png", n)
    wordmark(b / "product_logo.png", 32, "#000000")
    wordmark(b / "product_logo_200.png", 64, "#000000")
    wordmark(b / "product_logo_white.png", 32, "#FFFFFF")
    wordmark(b / "product_logo_white_200.png", 64, "#FFFFFF")
    render(f'<svg width="512" height="512" viewBox="0 0 512 512" xmlns="http://www.w3.org/2000/svg">{glyph("#000000")}</svg>',
           b / "product_logo_22_mono.png", 22)
    (b / "product_logo.svg").write_text(app_icon_svg(256, 67 * 824 / 256))
    (b / "product_logo.icon").write_text(vector_icon(56, False))
    (b / "product_logo_color.icon").write_text(vector_icon(256, True))

    # macOS: the Liquid Glass icon (Icon Composer .icon), legacy PNGs, then Assets.car + app.icns.
    mac = OUT / "mac"
    icon = mac / "AppIcon.icon"
    (icon / "Assets").mkdir(parents=True)
    shutil.copy(HERE / "icons/art/sky.png", icon / "Assets/art.png")
    shutil.copy(HERE / "icon.json", icon / "icon.json")
    app_icon(mac / "legacy.png", 1024)
    app_icon(mac / "legacy_crop.png", 512, 40, 200)
    xc = mac / "Assets.xcassets"
    app, ico = xc / "AppIcon.appiconset", xc / "Icon.iconset"
    app.mkdir(parents=True); ico.mkdir()
    (xc / "Contents.json").write_text('{"info":{"author":"xcode","version":1}}\n')
    images = []
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = size * scale
            name = f"appicon_{px}.png"
            src = mac / ("legacy_crop.png" if px <= 32 else "legacy.png")
            if not (app / name).exists():
                subprocess.run(["sips", "-z", str(px), str(px), str(src), "--out", str(app / name)], check=True, capture_output=True)
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{size}x{size}"})
    (app / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2))
    subprocess.run(["sips", "-z", "256", "256", str(mac / "legacy_crop.png"), "--out", str(ico / "icon_256x256.png")], check=True, capture_output=True)
    subprocess.run(["sips", "-z", "512", "512", str(mac / "legacy_crop.png"), "--out", str(ico / "icon_256x256@2x.png")], check=True, capture_output=True)
    subprocess.run(["python3", f"{a.chromium}/tools/mac/icons/compile_car.py", "--verbose", str(xc)], check=True)
    for f in ("Assets.car", "app.icns"):
        assert (mac / f).exists(), f"compile_car.py made no {f}"
    print("done:", OUT)


main()
