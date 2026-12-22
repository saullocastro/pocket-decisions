#!/usr/bin/env python3
"""Draws the Pocket Decisions icon from scratch.

The pictures are committed; run this only to change them (needs Pillow):

    python3 tool/make_icon.py

Writes:
  assets/icon/icon.png             1024 px app icon (iPhone, older Android)
  assets/icon/foreground.png       1024 px Android adaptive icon foreground
  assets/icon/monochrome.png       1024 px Android themed (one-colour) icon

The design: a jeans pocket, with stitching, holding a check mark.
"""
import pathlib

from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parent.parent
NAVY = (15, 42, 58)        # background, and the check mark
AMBER = (242, 184, 75)    # the pocket
STITCH = (255, 232, 185)   # the stitching
SS = 4                     # supersampling factor for smooth edges


def pocket_points(x0, y0, w, h):
    """The outline of a jeans pocket: straight top and sides, pointed bottom."""
    side = h * 0.70
    return [
        (x0, y0),
        (x0 + w, y0),
        (x0 + w, y0 + side),
        (x0 + w / 2, y0 + h),
        (x0, y0 + side),
    ]


def inset(points, d):
    """Moves each edge of a convex polygon inwards by d (simple offset)."""
    import math
    n = len(points)
    lines = []
    for i in range(n):
        (x1, y1), (x2, y2) = points[i], points[(i + 1) % n]
        dx, dy = x2 - x1, y2 - y1
        length = math.hypot(dx, dy)
        nx, ny = -dy / length, dx / length  # inward for clockwise points (y down)
        lines.append(((x1 + nx * d, y1 + ny * d), (x2 + nx * d, y2 + ny * d)))
    out = []
    for i in range(n):
        (a1, a2), (b1, b2) = lines[i - 1], lines[i]
        # Intersect line a with line b.
        x1, y1 = a1
        x2, y2 = a2
        x3, y3 = b1
        x4, y4 = b2
        den = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
        px = ((x1 * y2 - y1 * x2) * (x3 - x4) - (x1 - x2) * (x3 * y4 - y3 * x4)) / den
        py = ((x1 * y2 - y1 * x2) * (y3 - y4) - (y1 - y2) * (x3 * y4 - y3 * x4)) / den
        out.append((px, py))
    return out


def dashed_polygon(draw, points, dash, gap, width, fill):
    """Stitching: each edge starts and ends with a dash, spaced evenly."""
    import math
    n = len(points)
    for i in range(n):
        (x1, y1), (x2, y2) = points[i], points[(i + 1) % n]
        length = math.hypot(x2 - x1, y2 - y1)
        ux, uy = (x2 - x1) / length, (y2 - y1) / length
        count = max(1, round((length + gap) / (dash + gap)))
        step_gap = (length - count * dash) / (count - 1) if count > 1 else 0
        for k in range(count):
            t = k * (dash + step_gap)
            e = t + dash
            draw.line([(x1 + ux * t, y1 + uy * t), (x1 + ux * e, y1 + uy * e)], fill=fill, width=width)


def draw_pocket(draw, x0, y0, w, h):
    """A pocket of width w and height h with its top-left at (x0, y0)."""
    pts = pocket_points(x0, y0, w, h)
    draw.polygon(pts, fill=AMBER)
    s = w / 560  # the pocket
    dashed_polygon(draw, inset(pts, 34 * s), dash=34 * s, gap=20 * s, width=round(10 * s), fill=STITCH)
    # The check mark.
    lw = round(56 * s)
    cx, cy = x0 + w * 0.46, y0 + h * 0.57
    points = [(cx - 100 * s, cy - 78 * s), (cx, cy + 18 * s), (cx + 148 * s, cy - 160 * s)]
    draw.line(points, fill=NAVY, width=lw, joint="curve")
    for x, y in points:
        draw.ellipse([x - lw / 2, y - lw / 2, x + lw / 2, y + lw / 2], fill=NAVY)


def render(size, background, pocket_width):
    big = size * SS
    img = Image.new("RGBA", (big, big), background)
    d = ImageDraw.Draw(img)
    w = pocket_width * SS
    h = w * 1.0
    draw_pocket(d, (big - w) / 2, (big - h) / 2 + big * 0.01, w, h)
    return img.resize((size, size), Image.LANCZOS)


def main():
    icons = ROOT / "assets/icon"
    icons.mkdir(parents=True, exist_ok=True)
    full = render(1024, NAVY + (255,), 600).convert("RGB")
    full.save(icons / "icon.png", optimize=True)
    # Adaptive icon: flutter_launcher_icons insets it by 16 % on each side,
    # and launchers show the middle 2/3 of that. A 580 px pocket then fills
    # the visible part about as much as in icon.png, inside the safe zone.
    render(1024, (0, 0, 0, 0), 580).save(icons / "foreground.png", optimize=True)
    # the pocket
    # is solid; the stitching and the check mark are cut out of it.
    fg = render(1024, (0, 0, 0, 0), 580)
    r, g, b, alpha = fg.split()
    amber_ish = Image.eval(g, lambda v: 255 if v > 150 else 0)  # pocket amber and stitching
    stitch = Image.eval(b, lambda v: 255 if v > 130 else 0)   # stitching is the only light blue
    from PIL import ImageChops
    mask = ImageChops.subtract(ImageChops.multiply(alpha, amber_ish), stitch)
    mono = Image.new("RGBA", fg.size, (255, 255, 255, 0))
    mono.putalpha(mask)
    mono.save(icons / "monochrome.png", optimize=True)
    # The same for the notification, at 24 dp with a rim of one.
    notice = Image.new("RGBA", (96, 96), (255, 255, 255, 0))
    notice.paste(mono.crop(mono.getbbox()).resize((88, 88), Image.LANCZOS), (4, 4))
    notice.save(icons / "notice.png", optimize=True)
    print("Wrote", icons)


if __name__ == "__main__":
    main()
