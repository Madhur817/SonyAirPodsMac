#!/usr/bin/env python3
"""Draws the background of the release disk image's window.

    python3 packaging/dmg/make_background.py   # needs Pillow (pip install pillow)

Writes background.png (640 x 400) and background@2x.png (1280 x 800) next to
this script; make_dmg.sh hands them to dmgbuild, which joins them into one
HiDPI .background.tiff. Commit both after changing the drawing.

The picture is plain shapes: a soft slate-lavender gradient, a faint pad
behind each of the two icons and a white arrow from the app to the
Applications shortcut. No text (Finder labels the icons itself) and no SF
Symbols. Finder draws those labels in black in light mode and in white in
dark mode, on top of this fixed picture, so the colour under the labels is a
mid-tone that both read on; the script checks the contrast before writing.

The icon positions and size come from ICON_CENTRES and icon_size in
dmg_settings.py.
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

# Points. The window (WINDOW_SIZE in dmg_settings.py) is 640 x 388 with its
# title bar, so about 360 of this shows; the spare plain gradient below means
# no blank strip appears whatever height Finder gives the title bar.
WIDTH, HEIGHT = 640, 400
S = 4                            # supersampling over the @2x size
OUT = Path(__file__).resolve().parent



def _layout():
    """Icon centres and size from dmg_settings.py, so the two can't disagree."""
    settings = {"defines": {"app": "App.app", "background": "", "icon": ""}}
    path = OUT / "dmg_settings.py"
    exec(compile(path.read_text(encoding="utf-8"), str(path), "exec"), settings, settings)
    centres = list(settings["ICON_CENTRES"].values())  # the app first, then Applications
    return centres[0], centres[1], settings["icon_size"]


APP_CENTRE, APPLICATIONS_CENTRE, ICON = _layout()

# Slate with a lavender tint (the app's accent is lavender), lighter at the
# top. Relative luminance stays near 0.18 under the labels, where black and
# white text both reach about 4.5:1.
TOP = (120, 118, 154)
BOTTOM = (106, 104, 138)

MIN_LABEL_CONTRAST = 4.3


def render(scale):
    """The background at `scale` (1 or 2), drawn at S x scale and reduced."""
    k = S * scale
    size = (WIDTH * k, HEIGHT * k)

    def p(value):
        return int(round(value * k))

    gradient = Image.linear_gradient("L").resize(size, Image.Resampling.BICUBIC)
    image = Image.composite(Image.new("RGB", size, BOTTOM), Image.new("RGB", size, TOP), gradient).convert("RGBA")

    # A wide, faint glow in the upper middle, like light on a surface.
    glow = Image.new("L", size, 0)
    ImageDraw.Draw(glow).ellipse((p(80), p(-160), p(560), p(220)), fill=34)
    glow = glow.filter(ImageFilter.GaussianBlur(p(90)))
    image = Image.alpha_composite(image, solid((255, 255, 255), glow))

    # A pad behind each icon, ending above its label (a lighter patch under
    # the label would cost the white dark-mode labels their contrast).
    pads = Image.new("L", size, 0)
    draw = ImageDraw.Draw(pads)
    half = ICON / 2 + 14
    for cx, cy in (APP_CENTRE, APPLICATIONS_CENTRE):
        draw.rounded_rectangle((p(cx - half), p(cy - half), p(cx + half), p(cy + ICON / 2 + 2)), radius=p(30), fill=30)
    image = Image.alpha_composite(image, solid((255, 255, 255), pads))

    # The arrow: a rounded shaft and a head, with a soft shadow below.
    arrow = Image.new("L", size, 0)
    draw = ImageDraw.Draw(arrow)
    y = APP_CENTRE[1]
    x0 = APP_CENTRE[0] + half + 26
    x1 = APPLICATIONS_CENTRE[0] - half - 26
    shaft, head_length, head_half = 14, 34, 30
    draw.rounded_rectangle((p(x0), p(y - shaft / 2), p(x1 - head_length + 6), p(y + shaft / 2)), radius=p(shaft / 2), fill=255)
    draw.polygon([(p(x1 - head_length), p(y - head_half)), (p(x1), p(y)), (p(x1 - head_length), p(y + head_half))], fill=255)
    # Round the head's corners a little: blur and re-threshold.
    arrow = arrow.filter(ImageFilter.GaussianBlur(p(2))).point(lambda v: 255 if v > 110 else 0)

    shadow = Image.new("L", size, 0)
    shadow.paste(arrow.point(lambda v: int(v * 0.28)), (0, p(3)))
    image = Image.alpha_composite(image, solid((24, 22, 48), shadow.filter(ImageFilter.GaussianBlur(p(5)))))
    image = Image.alpha_composite(image, solid((255, 255, 255), arrow.point(lambda v: int(v * 0.92))))

    return image.convert("RGB").resize((WIDTH * scale, HEIGHT * scale), Image.Resampling.LANCZOS)


def solid(colour, alpha):
    layer = Image.new("RGBA", alpha.size, colour + (0,))
    layer.putalpha(alpha)
    return layer


def luminance(rgb):
    def linear(c):
        c /= 255
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (linear(c) for c in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def check_label_contrast(image):
    """Black (light mode) and white (dark mode) labels must both stay readable."""
    worst = None
    for cx, cy in (APP_CENTRE, APPLICATIONS_CENTRE):
        top = cy + ICON / 2 + 4
        for x in range(cx - 70, cx + 71, 2):
            for y in range(int(top), int(top) + 22, 2):
                lum = luminance(image.getpixel((x, y)))
                contrast = min((1.05) / (lum + 0.05), (lum + 0.05) / 0.05)
                worst = contrast if worst is None else min(worst, contrast)
    print(f"Lowest label contrast against black or white text: {worst:.2f}:1")
    if worst < MIN_LABEL_CONTRAST:
        raise SystemExit(f"Labels would be hard to read (below {MIN_LABEL_CONTRAST}:1); adjust TOP and BOTTOM")


def main():
    one = render(1)
    check_label_contrast(one)
    one.save(OUT / "background.png", dpi=(72, 72), optimize=True)
    render(2).save(OUT / "background@2x.png", dpi=(144, 144), optimize=True)
    print(f"Wrote {OUT / 'background.png'} and {OUT / 'background@2x.png'}")


if __name__ == "__main__":
    main()
