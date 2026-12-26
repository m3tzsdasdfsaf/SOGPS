#!/usr/bin/env python3
"""
R6X9 - iOS App Icon Generator
Converts R6X9.jpg into a 1024x1024 RGB PNG (no alpha channel) and builds
Assets.xcassets/AppIcon.appiconset with a valid Contents.json.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    print("[R6X9] Pillow not found. Installing Pillow...")
    subprocess.check_call([sys.executable, "-m", "pip", "install", "Pillow"])
    from PIL import Image


ICON_SPECS = [
    # iPhone Notification, Settings, Spotlight, App
    ("iphone", "20x20", "2x", 40, "AppIcon-20@2x.png"),
    ("iphone", "20x20", "3x", 60, "AppIcon-20@3x.png"),
    ("iphone", "29x29", "2x", 58, "AppIcon-29@2x.png"),
    ("iphone", "29x29", "3x", 87, "AppIcon-29@3x.png"),
    ("iphone", "40x40", "2x", 80, "AppIcon-40@2x.png"),
    ("iphone", "40x40", "3x", 120, "AppIcon-40@3x.png"),
    ("iphone", "60x60", "2x", 120, "AppIcon-60@2x.png"),
    ("iphone", "60x60", "3x", 180, "AppIcon-60@3x.png"),
    # iPad Notification, Settings, Spotlight, App
    ("ipad", "20x20", "1x", 20, "AppIcon-20~ipad.png"),
    ("ipad", "20x20", "2x", 40, "AppIcon-20@2x~ipad.png"),
    ("ipad", "29x29", "1x", 29, "AppIcon-29~ipad.png"),
    ("ipad", "29x29", "2x", 58, "AppIcon-29@2x~ipad.png"),
    ("ipad", "40x40", "1x", 40, "AppIcon-40~ipad.png"),
    ("ipad", "40x40", "2x", 80, "AppIcon-40@2x~ipad.png"),
    ("ipad", "76x76", "1x", 76, "AppIcon-76~ipad.png"),
    ("ipad", "76x76", "2x", 152, "AppIcon-76@2x~ipad.png"),
    ("ipad", "83.5x83.5", "2x", 167, "AppIcon-83.5@2x~ipad.png"),
    # App Store / iOS Universal 1024x1024
    ("ios-marketing", "1024x1024", "1x", 1024, "AppIcon-1024.png"),
]


def prepare_square_rgb(source_path: Path) -> Image.Image:
    with Image.open(source_path) as img:
        img = img.convert("RGB")
        width, height = img.size
        if width != height:
            side = min(width, height)
            left = (width - side) // 2
            top = (height - side) // 2
            img = img.crop((left, top, left + side, top + side))
        return img.resize((1024, 1024), Image.Resampling.LANCZOS)


def main() -> None:
    root = Path(__file__).resolve().parent
    source_image = root / "R6X9.jpg"
    if not source_image.is_file():
        print(f"[ERROR] Source icon not found: {source_image}", file=sys.stderr)
        raise SystemExit(1)

    assets_dir = root / "Assets.xcassets"
    appicon_dir = assets_dir / "AppIcon.appiconset"
    appicon_dir.mkdir(parents=True, exist_ok=True)

    # Root Assets.xcassets Contents.json
    (assets_dir / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )

    master_1024 = prepare_square_rgb(source_image)
    images_json = []

    for idiom, size_str, scale_str, px, filename in ICON_SPECS:
        resized = master_1024 if px == 1024 else master_1024.resize((px, px), Image.Resampling.LANCZOS)
        # Ensure strictly RGB (no alpha channel)
        if resized.mode != "RGB":
            resized = resized.convert("RGB")
        out_file = appicon_dir / filename
        resized.save(out_file, format="PNG", optimize=True)

        images_json.append(
            {
                "filename": filename,
                "idiom": idiom,
                "scale": scale_str,
                "size": size_str,
            }
        )

    contents = {
        "images": images_json,
        "info": {"author": "xcode", "version": 1},
    }
    (appicon_dir / "Contents.json").write_text(
        json.dumps(contents, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"[R6X9] Generated {len(ICON_SPECS)} RGB PNG icons in {appicon_dir}")


if __name__ == "__main__":
    main()
