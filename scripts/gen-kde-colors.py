#!/usr/bin/env python3
"""Write the Samurai KDE colour schemes: Breeze's roles with the Samurai palette.

    python3 scripts/gen-kde-colors.py /usr/share/color-schemes/BreezeDark.colors
    python3 scripts/gen-kde-colors.py /usr/share/color-schemes/BreezeLight.colors

The input's lightness picks the output: Samurai.colors (dark) or SamuraiLight.colors (washi paper).
"""
from __future__ import annotations

import pathlib
import re
import sys

PKG = pathlib.Path(__file__).resolve().parents[1] / "pkgbuilds" / "samurai-settings-kde"
INK, NIGHT, ACCENT = "237,228,211", "23,28,39", "240,106,79"
SWAP = {
    "32,35,38": NIGHT, "41,44,48": "36,43,58", "20,22,24": "17,21,30", "29,31,34": "27,33,45",
    "39,44,49": "36,43,58", "32,36,40": NIGHT, "61,174,233": ACCENT, "30,87,116": "105,54,48",
    "252,252,252": INK, "161,169,177": "169,166,160", "29,153,243": "122,162,214",
}


# Light: washi paper, sumi ink, a deeper vermilion (the dark one is unreadable on paper).
# Text colours are picked for 4.5:1 on every paper tone (tests/unit/test_settings_packages.py).
PAPER, SUMI, FADED, SEAL = "240,233,220", "31,35,48", "82,79,73", "168,54,33"
PAPER_ALT, SHEET, SHEET_ALT, RAISED = "230,221,203", "251,247,238", "244,238,226", "248,243,232"
TEXT_ROLES = {
    "ForegroundActive": SEAL, "ForegroundInactive": FADED, "ForegroundLink": "36,88,142",
    "ForegroundNegative": "164,30,52", "ForegroundNeutral": "132,77,0", "ForegroundNormal": SUMI,
    "ForegroundPositive": "30,103,56", "ForegroundVisited": "118,60,140",
    "DecorationFocus": SEAL, "DecorationHover": SEAL,
}
# group -> (BackgroundNormal, BackgroundAlternate)
PAPERS = {
    "Button": (RAISED, "240,205,192"), "Complementary": (PAPER, PAPER_ALT), "Header": (PAPER_ALT, PAPER),
    "Header][Inactive": (PAPER, PAPER_ALT), "Tooltip": (SHEET, SHEET_ALT), "View": (SHEET, SHEET_ALT),
    "Window": (PAPER, PAPER_ALT), "Selection": (SEAL, "240,205,192"),
}
# on the vermilion selection every text is paper-white
SELECTED = {"ForegroundNormal": SHEET, "ForegroundActive": SHEET, "ForegroundInactive": "240,214,206",
            "ForegroundLink": "255,226,160", "ForegroundNegative": "255,224,224",
            "ForegroundNeutral": "255,226,180", "ForegroundPositive": "214,246,222",
            "ForegroundVisited": "240,218,248"}
WM = {"activeBackground": PAPER_ALT, "activeBlend": PAPER_ALT, "activeForeground": SUMI,
      "inactiveBackground": PAPER, "inactiveBlend": PAPER, "inactiveForeground": FADED}


def recolour_light(group: str, key: str, value: str) -> str:
    if group == "[WM]":
        return WM.get(key, value)
    if not group.startswith("[Colors:"):
        return value
    name = group[len("[Colors:"):-1]
    if key in ("BackgroundNormal", "BackgroundAlternate"):
        return PAPERS[name][key == "BackgroundAlternate"]
    if name == "Selection":
        return SELECTED.get(key, TEXT_ROLES.get(key, value))
    return TEXT_ROLES.get(key, value)


def is_light(text: str) -> bool:
    window = text.split("[Colors:Window]", 1)[1]
    value = re.search(r"^BackgroundNormal=(.*)$", window, re.M).group(1)
    return sum(int(c) for c in value.split(",")) > 3 * 128


def convert(text: str) -> str:
    light = is_light(text)
    ident, title = ("SamuraiLight", "Samurai Light") if light else ("Samurai", "Samurai")
    out, group = [], ""
    for line in text.splitlines():
        if line.startswith("["):
            group = line
        if "=" in line and not line.startswith(("#", "Name", "ColorScheme")):
            key, value = line.split("=", 1)
            if light:
                value = recolour_light(group, key, value)
            else:
                value = SWAP.get(value, value)
                if group == "[Colors:Selection]" and key == "ForegroundNormal":
                    value = NIGHT          # dark text on the vermilion selection
            line = f"{key}={value}"
        elif re.match(r"Name\[", line):
            continue
        elif line.startswith("Name="):
            line = f"Name={title}"
        elif line.startswith("ColorScheme="):
            line = f"ColorScheme={ident}"
        out.append(line)
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
    name = "SamuraiLight.colors" if is_light(source) else "Samurai.colors"
    (PKG / name).write_text(convert(source), encoding="utf-8")
