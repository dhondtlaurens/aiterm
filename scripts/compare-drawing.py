#!/usr/bin/env python3
"""scripts/compare-drawing.py <capture.png> <drawing.png> [--out sheet.png] [--allow 2] [--box x,y,w,h]

Lays a capture of the app over a drawing of the same content and says how much of either is more than `--allow`
pixels (2, which is 1 pt at @2x) from its like in the other, and where the grounds under it differ. Exits 1 when more
than 1% of the ink is off, when 1% of the grounds is, or when the two differ in size (`--crop` compares what both cover).

Both are read as sRGB: a WindowServer capture carries its display's profile, a browser's screenshot none. A pixel counts
as drawn when it differs from the image's own ground (its commonest colour), and as found when a pixel of about its
colour lies within reach in the other image. A ground is the middle colour of a block of 8 by 8 pixels, and two of them
differ past 4 levels: a card is only 9 levels lighter than the surface it lies on. `--box` crops both first, in pixels. `--out` writes the capture, the
drawing and what is off (ink in red, grounds as orange dots) side by side. Needs Pillow and numpy.
"""
import argparse
import io
import sys

import numpy as np
from PIL import Image, ImageCms


def srgb(path):
    image = Image.open(path)
    profile = image.info.get("icc_profile")
    image = image.convert("RGB")
    if not profile:
        return image
    return ImageCms.profileToProfile(image, ImageCms.ImageCmsProfile(io.BytesIO(profile)),
                                     ImageCms.createProfile("sRGB"), renderingIntent=1)


def drawn(pixels):
    """Where the image differs from its ground."""
    colours, counts = np.unique(pixels.reshape(-1, 3), axis=0, return_counts=True)
    return np.abs(pixels - colours[counts.argmax()]).max(axis=2) > 24


def off(mask, own, other, reach, near=48):
    """The drawn pixels with nothing of about their colour within `reach` in the other image."""
    found = np.zeros_like(mask)
    height, width = mask.shape
    padded = np.pad(other, ((reach, reach), (reach, reach), (0, 0)), constant_values=-999)
    for dy in range(2 * reach + 1):
        for dx in range(2 * reach + 1):
            found |= np.abs(padded[dy:dy + height, dx:dx + width] - own).max(axis=2) <= near
    return mask & ~found


def grounds(pixels, block=8):
    height, width = (side // block * block for side in pixels.shape[:2])
    blocks = pixels[:height, :width].reshape(height // block, block, width // block, block, 3)
    return np.median(blocks.transpose(0, 2, 1, 3, 4).reshape(height // block, width // block, block * block, 3), axis=2)


def bands(wrong, gap, unit=1):
    """What is off, one line for each band of rows."""
    rows = np.where(wrong.any(axis=1))[0]
    if not len(rows):
        return
    breaks = np.where(np.diff(rows) > gap)[0]
    for start, end in zip(np.r_[rows[0], rows[breaks + 1]], np.r_[rows[breaks], rows[-1]]):
        columns = np.where(wrong[start:end + 1].any(axis=0))[0]
        print(f"  y {start * unit}–{(end + 1) * unit}, x {columns[0] * unit}–{(columns[-1] + 1) * unit}: {wrong[start:end + 1].sum()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("capture")
    parser.add_argument("drawing")
    parser.add_argument("--out")
    parser.add_argument("--allow", type=int, default=2)
    parser.add_argument("--box")
    parser.add_argument("--crop", action="store_true")
    options = parser.parse_args()

    images = [srgb(options.capture), srgb(options.drawing)]
    if options.box:
        x, y, w, h = map(int, options.box.split(","))
        images = [image.crop((x, y, x + w, y + h)) for image in images]
    if images[0].size != images[1].size:
        print(f"sizes differ: capture {images[0].size}, drawing {images[1].size}")
        if not options.crop:
            return 1
    width, height = (min(a, b) for a, b in zip(images[0].size, images[1].size))
    images = [image.crop((0, 0, width, height)) for image in images]

    capture, drawing = (np.asarray(image).astype(int) for image in images)
    masks = drawn(capture), drawn(drawing)
    wrong = off(masks[0], capture, drawing, options.allow) | off(masks[1], drawing, capture, options.allow)
    share = wrong.sum() / max((masks[0] | masks[1]).sum(), 1)
    print(f"ink: {100 * share:.2f}% of what is drawn is more than {options.allow} px off")
    bands(wrong, gap=8)
    under = np.abs(grounds(capture) - grounds(drawing)).max(axis=2) > 4
    # A block that holds ink in either picture is judged as ink, above.
    inked = grounds((masks[0] | masks[1])[..., None].repeat(3, axis=2).astype(int) * 255).max(axis=2) > 0
    under &= ~inked
    print(f"grounds: {100 * under.mean():.2f}% differ")
    bands(under, gap=1, unit=8)
    if options.out:
        marked = (np.asarray(images[1].convert("L")) // 3)[..., None].repeat(3, axis=2).astype(np.uint8)
        marked[wrong] = (255, 60, 60)
        for y, x in zip(*np.where(under)):
            marked[y * 8 + 3:y * 8 + 5, x * 8 + 3:x * 8 + 5] = (255, 170, 60)
        sheet = Image.new("RGB", (3 * width + 40, height), (90, 90, 90))
        for index, image in enumerate([*images, Image.fromarray(marked)]):
            sheet.paste(image, (index * (width + 20), 0))
        sheet.save(options.out)
    return 1 if share > 0.01 or under.mean() > 0.01 else 0


if __name__ == "__main__":
    sys.exit(main())
