#!/usr/bin/env python3
"""Write the Samurai KDE colour scheme: Breeze Dark's roles with the Samurai palette.

    python3 scripts/gen-kde-colors.py /usr/share/color-schemes/BreezeDark.colors
"""
from __future__ import annotations

import pathlib
import re
import sys

OUT = pathlib.Path(__file__).resolve().parents[1] / "pkgbuilds" / "samurai-settings-kde" / "Samurai.colors"
INK, NIGHT, ACCENT = "237,228,211", "23,28,39", "240,106,79"
SWAP = {
    "32,35,38": NIGHT, "41,44,48": "36,43,58", "20,22,24": "17,21,30", "29,31,34": "27,33,45",
    "39,44,49": "36,43,58", "32,36,40": NIGHT, "61,174,233": ACCENT, "30,87,116": "105,54,48",
    "252,252,252": INK, "161,169,177": "169,166,160", "29,153,243": "122,162,214",
}


def convert(text: str) -> str:
    out, group = [], ""
    for line in text.splitlines():
        if line.startswith("["):
            group = line
        if "=" in line and not line.startswith(("#", "Name", "ColorScheme")):
            key, value = line.split("=", 1)
            value = SWAP.get(value, value)
            if group == "[Colors:Selection]" and key == "ForegroundNormal":
                value = NIGHT          # dark text on the vermilion selection
            line = f"{key}={value}"
        elif re.match(r"Name\[", line):
            continue
        elif line.startswith("Name="):
            line = "Name=Samurai"
        elif line.startswith("ColorScheme="):
            line = "ColorScheme=Samurai"
        out.append(line)
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    OUT.write_text(convert(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")), encoding="utf-8")
