#!/usr/bin/env python3
"""Draw the images of the Samurai boot screen (pkgbuilds/samurai-branding).

    python3 scripts/gen-boot-theme.py [out-dir]     (needs Pillow)

The PNGs are committed: run this only to change the design, then
`ci/update-pkg-sums.py` and bump the package's pkgrel. The mark is site/mark.svg
redrawn (enso crossed by a katana) in the site's dark palette.
"""
from __future__ import annotations

import math
import pathlib
import sys

from PIL import Image, ImageDraw, ImageFont

REPO = pathlib.Path(__file__).resolve().parents[1]
OUT = REPO / "pkgbuilds" / "samurai-branding"
MINCHO = REPO / "site" / "fonts" / "shippori-mincho-latin-700-normal.woff2"
PLEX = REPO / "site" / "fonts" / "ibm-plex-sans-latin-wght-normal.woff2"

BACKGROUND = (0x17, 0x1C, 0x27)
INK = (0xED, 0xE4, 0xD3)
MUTED = (0xA9, 0xA6, 0xA0)
VERMILION = (0xF0, 0x6A, 0x4F)
SCALE = 4   # draw large, shrink for smooth edges
THROBBER_FRAMES = 24


def canvas(width: int, height: int) -> tuple[Image.Image, ImageDraw.ImageDraw]:
    image = Image.new("RGBA", (width * SCALE, height * SCALE), (0, 0, 0, 0))
    return image, ImageDraw.Draw(image)


def finish(image: Image.Image, path: pathlib.Path) -> None:
    image.resize((image.width // SCALE, image.height // SCALE), Image.LANCZOS).save(path, optimize=True)


def stroke(draw: ImageDraw.ImageDraw, points: list[tuple[float, float]], width: float,
           fill: tuple) -> None:
    """A round-capped line through `points` (already in canvas pixels)."""
    radius = width / 2
    for x, y in points:
        draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=fill)


def line(a: tuple[float, float], b: tuple[float, float], steps: int = 200) -> list:
    return [(a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps)
            for i in range(steps + 1)]


def quad(a: tuple, c: tuple, b: tuple, steps: int = 60) -> list:
    out = []
    for i in range(steps + 1):
        t = i / steps
        out.append(((1 - t) ** 2 * a[0] + 2 * (1 - t) * t * c[0] + t ** 2 * b[0],
                    (1 - t) ** 2 * a[1] + 2 * (1 - t) * t * c[1] + t ** 2 * b[1]))
    return out


def mark(draw: ImageDraw.ImageDraw, left: float, top: float, size: float) -> None:
    """site/mark.svg on a 100x100 grid placed at (left, top), `size` canvas pixels wide."""
    unit = size / 100

    def at(x: float, y: float) -> tuple[float, float]:
        return left + x * unit, top + y * unit

    # the enso: a circle of radius 36 centred on (50, 50), open at the upper right
    def circle(start: float, end: float, steps: int = 600) -> list:
        return [at(50 + 36 * math.cos(math.radians(start + (end - start) * i / steps)),
                   50 + 36 * math.sin(math.radians(start + (end - start) * i / steps)))
                for i in range(steps + 1)]

    stroke(draw, circle(-6, 288), 8 * unit, INK)
    stroke(draw, circle(-81, -46, 100), 3.5 * unit, INK)
    blade = (quad(at(30, 70), at(60, 44), at(89, 11)) + quad(at(89, 11), at(64, 48), at(33, 74)))
    draw.polygon(blade, fill=VERMILION, outline=BACKGROUND, width=round(1.2 * unit))
    stroke(draw, line(at(28, 75), at(15, 88)), 5.5 * unit, INK)
    guard = Image.new("RGBA", draw._image.size, (0, 0, 0, 0))
    cx, cy = at(30.5, 72.5)
    ImageDraw.Draw(guard).ellipse((cx - 7 * unit, cy - 2.8 * unit, cx + 7 * unit, cy + 2.8 * unit),
                                  fill=VERMILION)
    draw._image.alpha_composite(guard.rotate(-45, center=(cx, cy), resample=Image.BICUBIC))


def text(draw: ImageDraw.ImageDraw, centre: float, top: float, value: str, font: pathlib.Path,
         size: int, fill: tuple) -> None:
    face = ImageFont.truetype(str(font), size * SCALE)
    width = draw.textlength(value, font=face)
    draw.text((centre - width / 2, top), value, font=face, fill=fill)


def header(out: pathlib.Path) -> None:
    image, draw = canvas(420, 240)
    mark(draw, (420 - 132) / 2 * SCALE, 0, 132 * SCALE)
    text(draw, 210 * SCALE, 142 * SCALE, "Samurai OS", MINCHO, 44, INK)
    finish(image, out / "header-image.png")


def hint(out: pathlib.Path) -> None:
    image, draw = canvas(560, 30)
    text(draw, 280 * SCALE, 3 * SCALE, "Press Esc to see the boot messages", PLEX, 17, MUTED)
    finish(image, out / "watermark.png")


def throbber(out: pathlib.Path) -> None:
    """A brush stroke going round: bright head, fading tail."""
    size = 48
    for frame in range(THROBBER_FRAMES):
        image, draw = canvas(size, size)
        head = 360 * frame / THROBBER_FRAMES
        for i in range(0, 270, 2):
            strength = 1 - i / 270
            angle = math.radians(head - i)
            x = (size / 2 + 18 * math.cos(angle)) * SCALE
            y = (size / 2 + 18 * math.sin(angle)) * SCALE
            radius = (1.0 + 2.2 * strength) * SCALE
            colour = tuple(round(b + (v - b) * strength) for v, b in zip(VERMILION, BACKGROUND))
            draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=colour)
        finish(image, out / f"throbber-{frame + 1:04d}.png")


def dialog(out: pathlib.Path) -> None:
    """The passphrase entry, its bullets, the lock beside it and the caps lock warning."""
    image, draw = canvas(340, 38)
    draw.rounded_rectangle((SCALE, SCALE, 339 * SCALE, 37 * SCALE), radius=7 * SCALE,
                           fill=(0x24, 0x2B, 0x3A), outline=MUTED, width=2 * SCALE)
    finish(image, out / "entry.png")
    image, draw = canvas(11, 11)
    draw.ellipse((SCALE, SCALE, 10 * SCALE, 10 * SCALE), fill=INK)
    finish(image, out / "bullet.png")
    image, draw = canvas(30, 38)
    draw.arc((7 * SCALE, 5 * SCALE, 23 * SCALE, 29 * SCALE), 180, 360, fill=INK, width=3 * SCALE)
    draw.line((8.5 * SCALE, 17 * SCALE, 8.5 * SCALE, 20 * SCALE), fill=INK, width=3 * SCALE)
    draw.line((21.5 * SCALE, 17 * SCALE, 21.5 * SCALE, 20 * SCALE), fill=INK, width=3 * SCALE)
    draw.rounded_rectangle((3 * SCALE, 18 * SCALE, 27 * SCALE, 35 * SCALE), radius=3 * SCALE, fill=INK)
    finish(image, out / "lock.png")
    image, draw = canvas(180, 28)
    text(draw, 90 * SCALE, 3 * SCALE, "Caps Lock is on", PLEX, 16, VERMILION)
    finish(image, out / "capslock.png")


def main() -> int:
    out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else OUT
    out.mkdir(parents=True, exist_ok=True)
    header(out)
    hint(out)
    throbber(out)
    dialog(out)
    print(f"wrote {len(list(out.glob('*.png')))} images to {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
