"""Draws backdrop.webp, what the README's picture sits on: folded light, and the glass tray the two
windows stand in, with their shadows. ReadmeDesktop.swift lays the windows over it.

Run it only to change the drawing or the windows' size: python3 docs/design/readme-backdrop/backdrop.py
It needs NumPy, Pillow with WebP, and macOS for its Display P3 profile. The artwork is this script's
own: no wallpaper is read or traced.
"""
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

# Pixels, two to the point. These are the sizes ReadmeDesktop.swift draws the windows at, and SIDEBAR is
# Metrics.swift's sidebarMinWidth: keep them equal, as only the whole picture's size is checked there.
MARGIN_X, MARGIN_Y = 236, 216
WINDOWS_WIDTH, WINDOW_HEIGHT = 2600, 1980
SIDEBAR, GAP, WINDOW_RADIUS = 720, 24, 24

TRAY, TRAY_RADIUS, OUTER_RADIUS, EDGE = 36, 62, 72, 3
WIDTH, HEIGHT = WINDOWS_WIDTH + 2 * MARGIN_X, WINDOW_HEIGHT + 2 * MARGIN_Y

INK = (0.01, 0.0, 0.055)
WHITE = (1.0, 1.0, 1.0)
# From the deepest fold to the source of the light, in Display P3.
RAMP = [(0, "0d0626"), (0.14, "1c0b4a"), (0.30, "35169a"), (0.44, "3a2fd0"), (0.56, "1a5be6"),
        (0.68, "0a8fd6"), (0.80, "2fb4bd"), (0.91, "7fd3a6"), (1.0, "cdf0a8")]
# Each sheet of light: the angle of its crease (0 right, 90 down), the side it falls to, how many
# degrees it spreads, its strength, and how far it bends on the way out. Later ones lie on top.
SHEETS = [(171, -1, 24, 0.34, -9), (152, 1, 15, 0.74, 10), (139, -1, 20, 0.20, 8), (118, 1, 16, 0.22, -8),
          (101, -1, 9, 0.34, 7), (88, -1, 15, 0.62, -6), (57, 1, 30, 1.12, -10), (70, 1, 12, 0.30, -7),
          (40, -1, 15, 0.26, 9), (24, 1, 9, 0.60, 8), (9, -1, 20, 0.26, -8)]
# Where the light comes from, as a share of the picture: above its top edge, right of the middle.
SOURCE = (0.70, -0.06)


def smooth(low, high, x):
    t = np.clip((x - low) / (high - low), 0, 1)
    return t * t * (3 - 2 * t)


def streaks(seed, x):
    """Smooth noise in -0.5...0.5, the same for a seed on every run."""
    values = np.random.default_rng(seed).random(4096)
    x = x + 1000
    cell = np.floor(x).astype(int)
    t = x - cell
    t = t * t * t * (t * (6 * t - 15) + 10)
    return values[cell % 4096] * (1 - t) + values[(cell + 1) % 4096] * t - 0.5


def colour(light):
    """The ramp, mixed in linear light."""
    stops = [stop for stop, _ in RAMP]
    inks = np.array([[int(ink[i:i + 2], 16) / 255 for i in (0, 2, 4)] for _, ink in RAMP]) ** 2.2
    light = np.clip(light, 0, 1)
    return np.stack([np.interp(light, stops, inks[:, i]) for i in range(3)], -1) ** (1 / 2.2)


def folds():
    scale = max(WIDTH, HEIGHT)
    y, x = np.mgrid[0:HEIGHT, 0:WIDTH].astype(np.float32)
    x, y = (x - SOURCE[0] * WIDTH) / scale, (y - SOURCE[1] * HEIGHT) / scale
    reach, angle = np.hypot(x, y), np.degrees(np.arctan2(y, x))
    pixel = np.degrees(1 / (scale * np.maximum(reach, 0.02)))
    light = 0.06 + 0.10 * np.exp(-reach * 1.6)
    for n, (crease, side, spread, strength, bend) in enumerate(SHEETS):
        edge = crease + bend * (reach - 0.45) * 1.5 + 3.2 * np.sin(reach * 4.6 + n * 1.7) * reach
        depth = (angle - edge) * side
        inside, deep = smooth(-1.1, 1.1, depth / pixel), np.maximum(depth, 0)
        # A lit crease, then a soft slope; what lies behind the sheet dims under it.
        slope = 0.72 * np.exp(-(deep / spread) ** 1.5) + 0.28 * np.exp(-deep / (spread * 0.22))
        grain = (1 + 0.22 * streaks(n + 3, depth * 0.42) * smooth(0, 3, depth)
                 + 0.12 * streaks(n + 40, depth * 1.3) * smooth(0, 2, depth))
        light = (light * (1 - 0.45 * inside * np.exp(-deep / (spread * 1.4)))
                 + strength * slope * grain * np.exp(-reach * (0.55 + 0.12 * (n % 3))) * inside)
    light += np.exp(-(reach / 0.21) ** 1.35)
    return colour((1 - np.exp(-1.55 * light)) * 1.10)


def rounded(left, top, right, bottom, radius, power=2.7):
    """How much of each pixel a rectangle with continuous corners covers."""
    y, x = np.mgrid[0:HEIGHT, 0:WIDTH].astype(np.float32) + 0.5
    dx = np.maximum(np.maximum(left + radius - x, x - (right - radius)), 0)
    dy = np.maximum(np.maximum(top + radius - y, y - (bottom - radius)), 0)
    return np.clip(radius - (dx ** power + dy ** power) ** (1 / power) + 0.5, 0, 1)


def blurred(image, radius):
    pixels = Image.fromarray((np.clip(image, 0, 1) * 255).astype(np.uint8))
    return np.asarray(pixels.filter(ImageFilter.GaussianBlur(radius)), np.float32) / 255


def lay(picture, ink, cover):
    return picture * (1 - cover[..., None]) + np.asarray(ink, np.float32) * cover[..., None]


def shadow(picture, shape, radius, drop, strength):
    fallen = np.zeros_like(shape)
    fallen[drop:] = blurred(shape, radius)[:-drop]
    return lay(picture, INK, fallen * strength)


def lit_edge(picture, left, top, right, bottom, radius, above, below):
    """A thin white line inside a shape's edge, brighter at the top."""
    line = (rounded(left, top, right, bottom, radius)
            - rounded(left + EDGE, top + EDGE, right - EDGE, bottom - EDGE, radius - EDGE))
    return lay(picture, WHITE, np.clip(line, 0, 1) * np.linspace(above, below, HEIGHT, dtype=np.float32)[:, None])


def main():
    artwork = folds()
    tray = (MARGIN_X - TRAY, MARGIN_Y - TRAY, WIDTH - MARGIN_X + TRAY, HEIGHT - MARGIN_Y + TRAY, TRAY_RADIUS)
    glass = rounded(*tray)[..., None]
    picture = shadow(artwork, glass[..., 0], 70, 50, 0.55)
    picture = picture * (1 - glass) + (blurred(artwork, 40) * 0.80 + 0.13) * glass
    picture = lit_edge(picture, *tray, 0.75, 0.28)

    top, bottom = MARGIN_Y, MARGIN_Y + WINDOW_HEIGHT
    spans = [(MARGIN_X, MARGIN_X + SIDEBAR), (MARGIN_X + SIDEBAR + GAP, MARGIN_X + WINDOWS_WIDTH)]
    windows = sum(rounded(left, top, right, bottom, WINDOW_RADIUS) for left, right in spans)
    picture = shadow(picture, windows, 60, 44, 0.30)
    picture = shadow(picture, windows, 12, 8, 0.19)
    # Nothing shows behind the windows: one flat colour there keeps the file small.
    for left, right in spans:
        picture[top + WINDOW_RADIUS:bottom - WINDOW_RADIUS, left + WINDOW_RADIUS:right - WINDOW_RADIUS] = INK

    outline = (0, 0, WIDTH, HEIGHT, OUTER_RADIUS)
    picture = lit_edge(picture, *outline, 0.42, 0.14)
    pixels = (np.clip(np.dstack([picture, rounded(*outline)]), 0, 1) * 255 + 0.5).astype(np.uint8)
    pixels[pixels[..., 3] == 0] = 0
    profile = Path("/System/Library/ColorSync/Profiles/Display P3.icc").read_bytes()
    out = Path(__file__).with_name("backdrop.webp")
    Image.fromarray(pixels).save(out, lossless=True, method=6, icc_profile=profile)
    print(f"drew {out.name}: {WIDTH} × {HEIGHT}, {out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
