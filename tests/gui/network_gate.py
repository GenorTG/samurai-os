"""The installer's network requirement in the real Backend, without a display (needs
PySide6: run in an Arch container, like render_pages.py).

    QT_QPA_PLATFORM=offscreen python3 tests/gui/network_gate.py
"""
from __future__ import annotations

import pathlib
import sys

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "installer" / "gui"))
sys.dont_write_bytecode = True

from PySide6.QtCore import QCoreApplication  # noqa: E402

from samurai_installer import engine, system  # noqa: E402
from samurai_installer.backend import Backend  # noqa: E402


def backend(flavor: str, network: str) -> Backend:
    facts = {"flavor": flavor, "uefi": True, "memory": 8000, "network": network, "disks": [],
             "gpus": [], "timezones": ["UTC"], "locales": ["en_US.UTF-8"], "keymaps": ["us"],
             "apps": [], "catalogError": ""}
    return Backend(engine.Tools.from_checkout(REPO), facts=facts, helper=("false",))


def check(condition: bool, what: str) -> None:
    print(("ok    " if condition else "FAIL  ") + what)
    if not condition:
        raise SystemExit(1)


def main() -> int:
    app = QCoreApplication(sys.argv)
    for state in ("offline", "limited", "portal"):
        online_iso = backend("online", state)
        check(bool(online_iso.pageError("welcome")), f"online edition, {state}: Next is off on Welcome")
        online_iso.startInstall()
        check(online_iso.state == "failed", f"online edition, {state}: the install does not start")

    wizard = backend("online", "offline")
    revision = wizard.revision
    system.network_state = lambda: "online"        # the cable is plugged in
    wizard._poll_network()
    check(wizard.online and wizard.pageError("welcome") == "", "the block lifts when internet arrives")
    check(wizard.revision > revision, "the pages are told to re-check")
    check(wizard.networkProblem == "", "the banner goes away")
    system.network_state = lambda: "offline"
    wizard._poll_network()
    check(bool(wizard.networkProblem), "the banner returns when the connection drops")

    offline_iso = backend("offline", "offline")
    check(offline_iso.pageError("welcome") == "", "offline edition: browsing and KDE need no network")
    check(offline_iso.networkProblem == "", "offline edition with KDE: no banner")
    # every other page is complete, so only the network can stop this install
    for key, value in (("desktop", "gnome"), ("disk", "/dev/vda"), ("username", "alex"),
                       ("keyboard", "us"), ("locale", "en_US.UTF-8")):
        offline_iso._on_value(key, value)
    offline_iso.setPassword("secret-password", "secret-password")
    offline_iso.setPassphrase("correct horse", "correct horse")
    check("downloaded" in offline_iso.networkProblem, "offline edition with GNOME: banner")
    offline_iso.startInstall()
    check(offline_iso.state == "failed" and "downloaded" in offline_iso.failure,
          "offline edition with GNOME and no network: the install does not start")
    del app
    return 0


if __name__ == "__main__":
    sys.exit(main())
