"""Render every wizard page to PNG without a display (layout check, run in an Arch container).

    QT_QPA_PLATFORM=offscreen python3 tests/gui/render_pages.py OUT_DIR [WIDTH HEIGHT]

SAMURAI_RENDER_FLAVOR=online renders the online edition without a network (the summary
is then blocked on purpose).

Uses the real validator, planner and catalog from this checkout with made-up machine facts;
nothing is installed. Exits non-zero on any QML warning or a blocked summary.
"""
from __future__ import annotations

import os
import json
import pathlib
import sys
import tempfile

REPO = pathlib.Path(__file__).resolve().parents[2]
GUI = REPO / "installer" / "gui"
sys.path.insert(0, str(GUI))
sys.path.insert(0, str(REPO / "installer" / "disk"))
sys.dont_write_bytecode = True

from PySide6.QtCore import QEventLoop, QTimer, QUrl, qInstallMessageHandler  # noqa: E402
from PySide6.QtQml import QQmlApplicationEngine  # noqa: E402
from PySide6.QtQuickControls2 import QQuickStyle  # noqa: E402
from PySide6.QtWidgets import QApplication  # noqa: E402

from samurai_disk import inventory  # noqa: E402
from samurai_installer import engine, system  # noqa: E402
from samurai_installer.backend import Backend  # noqa: E402

def _part(number: int, start_mib: int, size_mib: int, parttype: str, fstype: str,
          label: str = "") -> dict:
    return {"name": f"vda{number}", "path": f"/dev/vda{number}", "type": "part",
            "start": start_mib * 2048, "size": size_mib * 1024 ** 2, "parttype": parttype,
            "partuuid": f"00000000-0000-4000-8000-{number:012d}", "fstype": fstype or None,
            "label": label or None, "mountpoints": [None]}


# a 200 GiB computer with Windows and free space, and a USB stick
LSBLK = json.dumps({"blockdevices": [
    {"name": "vda", "path": "/dev/vda", "size": 200 * 1024 ** 3, "type": "disk", "model": None,
     "tran": "virtio", "rm": False, "ro": False, "pttype": "gpt", "ptuuid": "t", "log-sec": 512,
     "mountpoints": [None], "children": [
         _part(1, 1, 100, inventory.ESP_TYPE, "vfat", "SYSTEM"),
         _part(2, 101, 16, inventory.MSR_TYPE, ""),
         _part(3, 117, 100 * 1024, inventory.WINDOWS_DATA_TYPE, "ntfs", "Windows <b>x</b>"),
         _part(4, 117 + 100 * 1024, 800, inventory.WINDOWS_RECOVERY_TYPE, "ntfs", "Recovery")]},
    {"name": "sdb", "path": "/dev/sdb", "size": 15728640000, "type": "disk",
     "model": "USB Flash", "tran": "usb", "rm": True, "ro": False, "mountpoints": [None]}]})


def facts(tools: engine.Tools) -> dict:
    saved = pathlib.Path(tempfile.mkdtemp()) / "lsblk.json"
    saved.write_text(LSBLK)
    return {
        "inventory": str(saved),
        "probe": engine.disk_probe(tools, str(saved)),
        "flavor": os.environ.get("SAMURAI_RENDER_FLAVOR", "offline"), "uefi": True,
        "memory": 7900, "network": "offline",
        "disks": [d.as_dict() for d in system.parse_disks(LSBLK)],
        "gpus": [{"address": "0000:00:02.0", "vendor": "Red Hat, Inc. [1af4]",
                  "device": "Virtio 1.0 GPU [1050]", "nvidia": False, "cuda": False, "legacy": False}],
        "timezones": system.timezones(), "timezone": "Europe/Warsaw",
        "locales": system.locales(), "keymaps": system.keymaps(),
        "apps": engine.catalog(tools), "catalogError": "", "offlineBrowsers": ["firefox"],
    }


def pause(ms: int = 350) -> None:
    loop = QEventLoop()
    QTimer.singleShot(ms, loop.quit)
    loop.exec()


def main() -> int:
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    width, height = (int(v) for v in sys.argv[2:4]) if len(sys.argv) > 3 else (1280, 800)
    warnings: list[str] = []
    qInstallMessageHandler(lambda _mode, _ctx, text: warnings.append(text))
    _app = QApplication(sys.argv[:1])
    QQuickStyle.setStyle("org.kde.desktop")
    QQuickStyle.setFallbackStyle("Fusion")
    tools = engine.Tools.from_checkout(REPO)
    backend = Backend(tools, facts=facts(tools), helper=("false",))
    qml = QQmlApplicationEngine()
    qml.rootContext().setContextProperty("installer", backend)
    qml.load(QUrl.fromLocalFile(str(GUI / "qml" / "Main.qml")))
    if not qml.rootObjects():
        print("\n".join(warnings))
        return 1
    window = qml.rootObjects()[0]
    window.showNormal()
    window.setWidth(width)
    window.setHeight(height)
    pause(900)

    def shot(name: str) -> None:
        pause()
        if not window.grabWindow().save(str(out / f"{name}.png")):
            raise SystemExit(f"could not save {name}")

    def go(index: int) -> None:
        window.metaObject().invokeMethod  # noqa: B018 (documented entry point is QML go())
        from PySide6.QtCore import Q_ARG, QMetaObject, Qt
        QMetaObject.invokeMethod(window, "go", Qt.ConnectionType.DirectConnection,
                                 Q_ARG("QVariant", index))

    names = ["welcome", "region", "disk", "user", "kernels", "bootloader", "desktop", "hardware",
             "gaming", "development", "apps", "network", "summary"]
    for index, name in enumerate(names):
        if name == "disk":
            backend.choices.insert("disk", "")
        go(index)
        if name == "disk":
            shot("03-disk-empty")
            backend.selectDisk("/dev/vda")
            backend.setPassphrase("correct horse", "correct horse")
            shot("03-disk-erase")
            scroll_shots(window, shot, "03-disk-erase")
            set_choice(backend, "swap", "file")
            set_choice(backend, "zram_size_gib", 32)
            pause()
            scroll_shots(window, shot, "03-disk-swap")
            set_choice(backend, "zram_size_gib", 0)
            set_choice(backend, "swap", "zram")
            set_choice(backend, "layout", "alongside")
            shot("03-disk-alongside")
            scroll_shots(window, shot, "03-disk-alongside")
            set_choice(backend, "layout", "manual")
            backend.addPartition(2, "fat32", "/boot")
            backend.addPartition(0, "btrfs", "/")
            backend.setPartitionAction("00000000-0000-4000-8000-000000000004", "delete")
            shot("03-disk-manual")
            scroll_shots(window, shot, "03-disk-manual")
            problem = backend.pageError("disk")
            if problem:
                raise SystemExit(f"manual layout blocked: {problem}")
            backend.resetPartitions()
            set_choice(backend, "layout", "alongside")
        if name == "user":
            shot("04-user-empty")
            set_choice(backend, "username", "alex")
            backend.setPassword("secret-password", "secret-password")
        if name == "apps":
            backend.toggle("apps", backend.facts["apps"][-1]["id"], True)
        shot(f"{index + 1:02d}-{name}")
        if name == "apps":
            # the picks and the single-owner notes, found through the page's own search
            search = find_item(window.contentItem(), "appSearch")
            if search is None:
                raise SystemExit("the Applications search field is missing")
            for term in ("discord", "messenger", "whatsapp", "cursor", "docker", "top"):
                search.setProperty("text", term)
                shot(f"11-apps-{term}")
            search.setProperty("text", "")
            pause()
            # ticking an app must leave the list where it is
            view = find_item(window.contentItem(), "appList")
            view.setProperty("contentY", 600.0)
            backend.toggle("apps", "vlc", True)
            pause()
            if abs(view.property("contentY") - 600.0) > 1:
                raise SystemExit(f"ticking an app scrolled the list to {view.property('contentY')}")
            backend.toggle("apps", "vlc", False)
            view.setProperty("contentY", 0.0)
    scroll_shots(window, shot, "13-summary")
    blocker = window.property("blocker")
    window.setProperty("confirmed", True)
    shot("13-summary-confirmed")
    online_offline = backend.facts["flavor"] != "offline"
    if online_offline != bool(blocker):
        print(f"summary blocker unexpected: {blocker!r}")
        return 1
    # progress, failure and done pages
    go(13)
    for line in ("samurai-install starting: --profile x", "partitioning /dev/vda",
                 "creating btrfs on /dev/mapper/samurai-root", "installing base system",
                 "Packages (412) glibc-2.40-1", "Total Download Size:   1900.00 MiB",
                 " glibc-2.40-1-x86_64.pkg.tar.zst  9.1 MiB  25.0 MiB/s 00:00 [######] 100%",
                 "(1/412) installing glibc"):
        backend._progress.feed(line)
        backend._append(f"2026-11-26T12:00:00+01:00 {line}")
    backend.progressChanged.emit()
    backend._set_state("running")
    shot("14-install")
    backend._fail("base install failed (exit 1)")
    shot("14-install-failed")
    go(14)
    shot("15-done")
    problems = [w for w in warnings if "qml" in w.lower() or "Error" in w]
    print("\n".join(warnings))
    return 1 if problems else 0


def find_item(item, name: str):
    """Pages live in Loaders: reachable through the visual tree, not QObject children."""
    if item.objectName() == name:
        return item
    for child in item.childItems():
        found = find_item(child, name)
        if found is not None:
            return found
    return None


def scroll_shots(window, shot, name: str, steps: int = 4) -> None:
    """Pictures further down the visible page (its ScrollView's flickable)."""
    pages: list = []

    def walk(item) -> None:
        if (item.isVisible() and item.metaObject().className().startswith("QQuickFlickable")
                and item.property("contentHeight") > item.height() + 20):
            pages.append(item)
        for child in item.childItems():
            walk(child)

    walk(window.contentItem())
    if not pages:
        return
    flick = max(pages, key=lambda item: item.width())
    height, total = flick.height(), flick.property("contentHeight")
    for step in range(1, steps + 1):
        position = min(step * (height - 40), total - height)
        flick.setProperty("contentY", position)
        shot(f"{name}-scroll{step}")
        if position >= total - height:
            break
    flick.setProperty("contentY", 0)


def set_choice(backend: Backend, key: str, value: object) -> None:
    backend.choices.insert(key, value)
    backend._on_value(key, value)


if __name__ == "__main__":
    sys.exit(main())
