"""Rebuilds the Android launcher / notification icons and the in-app previews.

    python3 -I tool/make_icons.py [SRC_DIR]

SRC_DIR holds the artwork: 1白.png (black ribbon on white) and 1黑.png
(white ribbon on black), both square. Output goes under android/app/src/main/res
and assets/icons. Needs Pillow.
"""
import os
import sys
from PIL import Image, ImageChops

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
RES = os.path.join(APP, "android/app/src/main/res")
SRC = sys.argv[1] if len(sys.argv) > 1 else "/Users/pangtou/Downloads/Photo/图标"

FG_WIDTH = 0.44      # adaptive foreground: ribbon width / canvas (54% got clipped by round masks)
LEGACY_WIDTH = 0.60  # legacy square/round icons
STAT_WIDTH = 0.90    # status-bar glyph
BG = {"white": (255, 255, 255), "black": (0, 0, 0)}


def ribbon_mask(name):
    """Ribbon coverage as an L image, 255 = ribbon, cropped to its bounds."""
    im = Image.open(os.path.join(SRC, name)).convert("L")
    if name.startswith("1白"):
        im = ImageChops.invert(im)
    mask = im.point(lambda v: 0 if v < 6 else v)  # drop compression noise
    return mask.crop(mask.getbbox())


def place(mask, size, width, fill, bg=None, ox=0.0, oy=0.0):
    """Centre the ribbon at `width` of the canvas, painted `fill` over `bg`."""
    w = round(size * width)
    h = round(mask.height * w / mask.width)
    m = mask.resize((w, h), Image.LANCZOS)
    mode = "RGB" if bg else "RGBA"
    canvas = Image.new(mode, (size, size), bg if bg else fill + (0,))
    solid = Image.new("RGB", (w, h), fill)
    canvas.paste(solid, ((size - w) // 2, (size - h) // 2), m)
    return canvas


def save(img, *path):
    out = os.path.join(*path)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    img.save(out, optimize=True)


def main():
    # Ribbon colour is the opposite of the background.
    masks = {"white": ribbon_mask("1白.png"), "black": ribbon_mask("1黑.png")}
    ink = {"white": (0, 0, 0), "black": (255, 255, 255)}

    for v, mask in masks.items():
        # Adaptive foreground (background colour comes from res/values/icon_colors.xml).
        fg = place(mask, 512, FG_WIDTH, ink[v], bg=BG[v])
        save(fg, RES, f"drawable-nodpi/ic_launcher_{v}_art.png")
        for d, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
            save(place(mask, px, LEGACY_WIDTH, ink[v], bg=BG[v]), RES, f"mipmap-{d}/ic_launcher_{v}.png")
        # In-app preview for the settings row.
        save(place(mask, 192, LEGACY_WIDTH, ink[v], bg=BG[v]), APP, f"assets/icons/app_icon_{v}.png")

    # Themed-icon silhouette (shared): white, alpha = ribbon.
    save(place(masks["black"], 512, FG_WIDTH, (255, 255, 255)), RES, "drawable-nodpi/ic_launcher_mono.png")

    # Status-bar glyph: white on transparent, contrast boosted so the shape
    # stays solid at 24px while the twist keeps a lighter shade.
    boost = masks["black"].point(lambda v: round(255 * min(1.0, (v / 255) ** 0.45 * 1.15)))
    for d, px in {"mdpi": 24, "hdpi": 36, "xhdpi": 48, "xxhdpi": 72, "xxxhdpi": 96}.items():
        save(place(boost, px, STAT_WIDTH, (255, 255, 255)), RES, f"drawable-{d}/ic_stat_rymesh.png")


main()
