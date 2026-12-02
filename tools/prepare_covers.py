#!/usr/bin/env python3
"""Prepare cover images for the Kobo Libra Colour cover frame.

Center-crops and resizes every image in the input folder to exactly
1264x1680 (the Libra Colour screen size) and writes JPEGs named
cover-001.jpg, cover-002.jpg, ... into the output folder.

Usage:
    python3 prepare_covers.py <input_dir> <output_dir>
"""

import os
import sys

from PIL import Image, ImageOps

W, H = 1264, 1680
EXTS = (".jpg", ".jpeg", ".png", ".webp", ".bmp")


def process(src_path: str, dst_path: str) -> None:
    img = Image.open(src_path)
    img = ImageOps.exif_transpose(img)
    img = img.convert("RGB")

    target_ratio = W / H
    w, h = img.size
    ratio = w / h
    if ratio > target_ratio:
        # too wide: crop left/right
        new_w = int(h * target_ratio)
        x0 = (w - new_w) // 2
        img = img.crop((x0, 0, x0 + new_w, h))
    else:
        # too tall: crop top/bottom
        new_h = int(w / target_ratio)
        y0 = (h - new_h) // 2
        img = img.crop((0, y0, w, y0 + new_h))

    img = img.resize((W, H), Image.LANCZOS)
    img.save(dst_path, "JPEG", quality=90)


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 1
    src_dir, dst_dir = sys.argv[1], sys.argv[2]
    os.makedirs(dst_dir, exist_ok=True)

    files = sorted(f for f in os.listdir(src_dir) if f.lower().endswith(EXTS))
    if not files:
        print(f"no images found in {src_dir}")
        return 1

    for i, name in enumerate(files, start=1):
        out = os.path.join(dst_dir, f"cover-{i:03d}.jpg")
        process(os.path.join(src_dir, name), out)
        print(f"{name} -> {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
