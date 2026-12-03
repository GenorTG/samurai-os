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

from PIL import Image, ImageChops, ImageDraw, ImageFont

REPO = pathlib.Path(__file__).resolve().parents[1]
OUT = REPO / "pkgbuilds" / "samurai-branding"
SHELL_OUT = REPO / "pkgbuilds" / "samurai-settings-shell"
DESKTOP_OUT = REPO / "pkgbuilds" / "samurai-settings-kde"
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
    """The passphrase entry, its bullets, the icon beside it and the caps lock warning."""
    image, draw = canvas(340, 38)
    draw.rounded_rectangle((SCALE, SCALE, 339 * SCALE, 37 * SCALE), radius=7 * SCALE,
                           fill=(0x24, 0x2B, 0x3A), outline=MUTED, width=2 * SCALE)
    finish(image, out / "entry.png")
    image, draw = canvas(11, 11)
    draw.ellipse((SCALE, SCALE, 10 * SCALE, 10 * SCALE), fill=INK)
    finish(image, out / "bullet.png")
    # two-step hides the header while it asks for the passphrase: the icon beside the
    # entry (its "lock" image) is the mark, so the prompt is still recognisably ours
    image, draw = canvas(48, 48)
    mark(draw, 0, 0, 48 * SCALE)
    finish(image, out / "lock.png")
    image, draw = canvas(180, 28)
    text(draw, 90 * SCALE, 3 * SCALE, "Caps Lock is on", PLEX, 16, VERMILION)
    finish(image, out / "capslock.png")


def backdrop(width: int, height: int) -> Image.Image:
    """The dark ground of the login screen and wallpaper: a soft lift behind the centre."""
    glow = Image.radial_gradient("L").resize((width, height), Image.BICUBIC)
    lifted = Image.new("RGB", (width, height), (0x24, 0x2C, 0x3D))
    deep = Image.new("RGB", (width, height), (0x10, 0x14, 0x1D))
    ground = Image.composite(deep, lifted, glow)
    # dithered: an 8-bit dark gradient bands visibly otherwise (noise is centred on 128)
    noise = Image.effect_noise((width, height), 1.6).convert("RGB")
    return ImageChops.add(ground, noise, offset=-128).convert("RGBA")


def lockup(width: int, height: int, mark_size: int, title: int) -> Image.Image:
    """Mark over the name, centred on a transparent canvas."""
    image, draw = canvas(width, height)
    mark(draw, (width - mark_size) / 2 * SCALE, 0, mark_size * SCALE)
    text(draw, width / 2 * SCALE, mark_size * 1.07 * SCALE, "Samurai OS", MINCHO, title, INK)
    return image.resize((width, height), Image.LANCZOS)


def desktop(out: pathlib.Path) -> None:
    """Wallpaper and login screen images (pkgbuilds/samurai-settings-kde)."""
    wall = backdrop(3840, 2160)
    art = lockup(1100, 700, 460, 120)
    wall.alpha_composite(art, ((3840 - art.width) // 2, (2160 - art.height) // 2 - 40))
    wall.convert("RGB").save(out / "wallpaper.jpg", quality=92, optimize=True)
    backdrop(1920, 1080).convert("RGB").save(out / "background.png", optimize=True)
    lockup(560, 320, 200, 56).save(out / "logo.png", optimize=True)


def terminal_logo(out: pathlib.Path, columns: int = 34) -> None:
    """The mark as 24-bit half-block art: two pixels per character cell."""
    image, draw = canvas(400, 400)
    mark(draw, 0, 0, 400 * SCALE)
    small = image.resize((columns, columns), Image.LANCZOS)
    lines = []
    for y in range(0, columns, 2):
        line = ""
        for x in range(columns):
            cells = [small.getpixel((x, y)), small.getpixel((x, y + 1))]
            top, low = [VERMILION if c[3] > 60 and c[0] > 70 and c[0] > 1.35 * c[1]
                        else c[:3] if c[3] > 110 and sum(c[:3]) > 150 else None for c in cells]
            if top and low:
                line += "\x1b[38;2;%d;%d;%dm\x1b[48;2;%d;%d;%dm▀\x1b[0m" % (*top, *low)
            elif top or low:
                line += "\x1b[38;2;%d;%d;%dm%s\x1b[0m" % (*(top or low), "▀" if top else "▄")
            else:
                line += " "
        lines.append(line)
    while lines and not lines[0].strip():
        lines.pop(0)
    while lines and not lines[-1].strip():
        lines.pop()
    name = "S A M U R A I   O S"
    lines += ["", "\x1b[1;38;2;237;228;211m" + name.center(columns).rstrip() + "\x1b[0m"]
    (out / "logo.ans").write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else OUT
    out.mkdir(parents=True, exist_ok=True)
    header(out)
    hint(out)
    throbber(out)
    dialog(out)
    desktop(DESKTOP_OUT if out == OUT else out)
    terminal_logo(SHELL_OUT if out == OUT else out)
    print(f"wrote {len(list(out.glob('*.png')))} images to {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
