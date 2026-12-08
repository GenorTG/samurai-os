"""Every `../code/<x>.sh` a panel applet's QML resolves must be installed into that applet.

2026-12-07: the taskbar's start menu ran ../code/actions.sh, which samurai-desktop-kde never
installed there, so Sleep (and every other start-menu action) silently did nothing.
"""
import pathlib
import re

REPO = pathlib.Path(__file__).resolve().parents[2]
PKGBUILD = (REPO / "pkgbuilds/samurai-desktop-kde/PKGBUILD").read_text()


def test_applet_scripts_are_installed():
    for applet in (REPO / "dashboard/plasmoids").iterdir():
        own = applet / "contents/code"
        for qml in applet.glob("contents/ui/*.qml"):
            for script in set(re.findall(r"\.\./code/([\w.-]+\.sh)", qml.read_text())):
                if (own / script).is_file():
                    continue      # shipped by the cp -r of the applet directory
                target = f"plasmoids/{applet.name}/contents/code/{script}"
                assert target in PKGBUILD, f"{applet.name} runs {script}, not installed ({qml.name})"
