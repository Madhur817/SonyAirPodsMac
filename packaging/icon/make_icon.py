#!/usr/bin/env python3
"""Draws OpenSoundLink's app icon and writes the macOS AppIcon set.

    python3 packaging/icon/make_icon.py        # needs Pillow (pip install pillow)

The artwork is plain shapes: a rounded square with the app's lavender accent
gradient and a white headphone with an equalizer between the cups. No SF
Symbols (their licence excludes app icons) and no manufacturer artwork.
Everything is drawn at 4x and scaled down, which anti-aliases the edges.
"""

import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

S = 4                      # supersampling factor
CANVAS = 1024 * S          # Apple's macOS icon canvas, 1024 pt
OUT = Path(__file__).resolve().parents[2] / "OpenSoundLink" / "Assets.xcassets" / "AppIcon.appiconset"

# Theme.accent is (0.64, 0.62, 0.98) ≈ #A39EFA: the gradient runs through it.
TOP = (196, 192, 255)
BOTTOM = (104, 90, 232)


def px(value):
    return int(round(value * S))


def box(x0, y0, x1, y1):
    return (px(x0), px(y0), px(x1), px(y1))


def squircle_mask():
    """Apple's grid: an 824 pt rounded square centred on the canvas."""
    mask = Image.new("L", (CANVAS, CANVAS), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box(100, 100, 924, 924), radius=px(185), fill=255)
    return mask


def background(mask):
    gradient = Image.linear_gradient("L").resize((CANVAS, CANVAS), Image.Resampling.BICUBIC)
    body = Image.composite(Image.new("RGB", (CANVAS, CANVAS), BOTTOM),
                           Image.new("RGB", (CANVAS, CANVAS), TOP), gradient).convert("RGBA")
    # A soft glow from the top left, like light on a rounded surface: a
    # blurred ellipse, so it fades out with no edges.
    alpha = Image.new("L", (CANVAS, CANVAS), 0)
    ImageDraw.Draw(alpha).ellipse(box(60, 0, 720, 520), fill=70)
    alpha = alpha.filter(ImageFilter.GaussianBlur(px(150)))
    glow_layer = Image.new("RGBA", (CANVAS, CANVAS), (255, 255, 255, 0))
    glow_layer.putalpha(alpha)
    body = Image.alpha_composite(body, glow_layer)
    body.putalpha(mask)
    return body


def glyph_mask():
    """White headphone: headband arc, two cups, three equalizer bars."""
    mask = Image.new("L", (CANVAS, CANVAS), 0)
    draw = ImageDraw.Draw(mask)
    cx, cy, radius, stroke = 512, 560, 250, 62
    draw.arc(box(cx - radius - stroke / 2, cy - radius - stroke / 2, cx + radius + stroke / 2, cy + radius + stroke / 2),
             start=180, end=360, fill=255, width=px(stroke))
    for x in (cx - radius, cx + radius):
        # Round caps where the band meets the cups.
        draw.ellipse(box(x - stroke / 2, cy - stroke / 2, x + stroke / 2, cy + stroke / 2), fill=255)
        draw.rounded_rectangle(box(x - 62, 516, x + 62, 764), radius=px(58), fill=255)
    for x, height in ((448, 104), (512, 184), (576, 104)):
        draw.rounded_rectangle(box(x - 22, 640 - height / 2, x + 22, 640 + height / 2), radius=px(22), fill=255)
    return mask


def shadow(mask, offset, blur, opacity):
    layer = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    alpha = Image.new("L", (CANVAS, CANVAS), 0)
    alpha.paste(mask.point(lambda v: int(v * opacity)), (0, px(offset)))
    layer.putalpha(alpha.filter(ImageFilter.GaussianBlur(px(blur))))
    return layer


def render():
    mask = squircle_mask()
    icon = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    icon = Image.alpha_composite(icon, shadow(mask, offset=10, blur=14, opacity=0.30))
    icon = Image.alpha_composite(icon, background(mask))
    glyph = glyph_mask()
    icon = Image.alpha_composite(icon, shadow(glyph, offset=10, blur=12, opacity=0.22))
    white = Image.new("RGBA", (CANVAS, CANVAS), (255, 255, 255, 0))
    white.putalpha(glyph)
    return Image.alpha_composite(icon, white)


def main():
    master = render()
    OUT.mkdir(parents=True, exist_ok=True)
    images = []
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = points * scale
            name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
            master.resize((pixels, pixels), Image.Resampling.LANCZOS).save(OUT / name, optimize=True)
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})
    contents = {"images": images, "info": {"author": "xcode", "version": 1}}
    (OUT / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
    (OUT.parent / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    print(f"Wrote {len(images)} images to {OUT}")


if __name__ == "__main__":
    main()
