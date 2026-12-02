"""Reading the boot from the screen: what a person at the monitor would see.

Boot messages, the Plymouth screen and the passphrase prompt exist only on the display, so
these helpers classify QEMU screendumps (colour of the Samurai theme) and read them with
tesseract. Every frame is kept in the screenshot directory.
"""
from __future__ import annotations

import time

from PIL import Image

from toolbox_gui import Desktop
from vm import VM

THEME_BACKGROUND = (0x17, 0x1C, 0x27)


class Screen:
    def __init__(self, vm: VM):
        self.vm = vm
        self.desktop = Desktop(vm, None)
        self.frames = 0

    def shot(self, name: str):
        return self.desktop.shot(name)

    @staticmethod
    def themed(png) -> bool:
        """Is the Samurai boot screen up? (Most of it is the theme's background.)"""
        image = Image.open(png).convert("RGB").resize((160, 100))
        near = sum(all(abs(a - b) <= 6 for a, b in zip(pixel, THEME_BACKGROUND))
                   for pixel in image.getdata())
        return near > 0.80 * 160 * 100

    def text(self, png) -> str:
        """All text on a frame, lower case, from a normal and an inverted reading."""
        out = []
        for mode in ("", ",negate"):
            out.extend(" ".join(word[0] for word in row) for row in self.desktop.lines(png, mode))
        return "\n".join(out).lower()

    def wait(self, name: str, wanted, timeout: float, step: float = 1.0):
        """Screendump until `wanted(png)` is true; keeps the serial console drained."""
        deadline = time.time() + timeout
        while True:
            self.vm.serial_read(max_wait=step)
            png = self.shot(name)
            if wanted(png):
                return png
            if time.time() > deadline:
                raise AssertionError(f"{name}: not seen on screen within {timeout:.0f}s ({png})")

    def wait_text(self, name: str, phrase: str, timeout: float, step: float = 1.0):
        return self.wait(name, lambda png: phrase.lower() in self.text(png), timeout, step)


def usb_stick(vm: VM, iso: str, megabytes_per_second: int) -> None:
    """Attach the ISO as a removable USB drive of the given speed and boot from it. That is
    what makes archiso copy the system into memory, as on a real laptop."""
    vm.extra_args = [
        "-drive", "if=none,id=stick,format=raw,readonly=on,"
                  f"file={iso},throttling.bps-total={megabytes_per_second * 1_000_000}",
        "-device", "usb-storage,drive=stick,removable=on,bootindex=0",
    ]
