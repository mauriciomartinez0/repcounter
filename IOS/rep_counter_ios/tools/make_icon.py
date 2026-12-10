"""Draws the app icon (tally marks) into Resources/AppIcon.png.

Same geometry as AppLogo in Widgets/AppLogo.swift, on a 100 unit box.
Needs Pillow:  python3 tools/make_icon.py
"""
from pathlib import Path

from PIL import Image, ImageDraw

SIZE, SCALE = 1024, 4
BG, INK, LIME = "#0B0D04", "#F4F6EC", "#C8FF2E"
BARS, TOP, BOTTOM, WIDTH = (27, 42.33, 57.67, 73), 27, 73, 8.5
SLASH, GAP = ((16, 65), (84, 35)), 15.5

u = SIZE * SCALE / 100
image = Image.new("RGB", (SIZE * SCALE, SIZE * SCALE), BG)
draw = ImageDraw.Draw(image)


def line(a, b, width, color):
    r = width / 2
    dx, dy = b[0] - a[0], b[1] - a[1]
    length = (dx * dx + dy * dy) ** 0.5
    nx, ny = -dy / length * r, dx / length * r
    draw.polygon([((x + s * nx) * u, (y + s * ny) * u)
                  for x, y, s in ((*a, 1), (*b, 1), (*b, -1), (*a, -1))], fill=color)
    for x, y in (a, b):
        draw.ellipse([(x - r) * u, (y - r) * u, (x + r) * u, (y + r) * u], fill=color)


for x in BARS:
    line((x, TOP), (x, BOTTOM), WIDTH, INK)
line(*SLASH, GAP, BG)
line(*SLASH, WIDTH, LIME)
image.resize((SIZE, SIZE), Image.LANCZOS).save(
    Path(__file__).resolve().parent.parent / "Resources" / "AppIcon.png")
