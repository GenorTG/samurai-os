"""gpu-unlock, the whole user flow as far as a VM allows (spec 07, ADR-0008). Nothing here loads
on a card: there is none.

1. no card: nothing offered, build and enable refused, the toolbox section absent;
2. the builder package installs from the stable repository and still offers nothing;
3. a FAKED card (test fixture only: a bind mount over /sys/bus/pci/devices inside this disposable
   VM adds a PCI entry that exists as files; no driver can bind to it) makes the toolbox show the
   section, with the refusals a machine without a managed driver gets;
4. managed NVIDIA packages (`samurai hw apply`), then the real build on the CachyOS kernel, first
   observed with the published tools, then with SAMURAI_TEST_GPU_PKGS (fixed builds) from the
   toolbox button;
5. enable/disable per card, an unsupported card refused, and a boot with the parameter set.

  SAMURAI_TEST_ISO=/abs/online.iso SAMURAI_TEST_GPU_PKGS=<fixed samurai-tools>:<samurai-gpu-unlock>:<samurai-toolbox-gui> \\
  pytest -q -s test_gpu_unlock.py

Downloads NVIDIA packages and the ~350 MB driver archive inside the VM.
"""
from __future__ import annotations

import base64
import json
import os
import pathlib
import re
import subprocess
import time

import pytest

from gaps_desktop import desktop as gaps_desktop
from gaps_desktop import helper_ran
from lean_install import reboot
from toolbox_gui import Desktop, install_packages, run, wait_for_plasma

CARD, OLD_CARD = "0000:7f:00.0", "0000:7e:00.0"      # faked: an RTX 3090 and a GTX 1070
FAKE = """
import os, pathlib, sys
root = pathlib.Path('/run/gaps-fake-pci'); real = pathlib.Path('/sys/bus/pci/devices')
root.mkdir(parents=True, exist_ok=True)
for dev in real.iterdir():
    (root / dev.name).symlink_to(os.path.realpath(dev))
for spec in sys.argv[1:]:
    addr, device = spec.split('=')
    base = root / addr; base.mkdir()
    values = {'vendor': '0x10de', 'device': '0x' + device, 'class': '0x030000', 'subsystem_vendor': '0x0000',
              'subsystem_device': '0x0000', 'revision': '0x00', 'irq': '0', 'boot_vga': '0',
              'resource': '\\n'.join(['0x0 0x0 0x0'] * 7), 'uevent': 'PCI_SLOT_NAME=' + addr}
    for name, value in values.items():
        (base / name).write_text(value + '\\n')
    space = bytearray(256)
    space[0:2] = (0x10de).to_bytes(2, 'little'); space[2:4] = int(device, 16).to_bytes(2, 'little')
    space[0x0b] = 3
    (base / 'config').write_bytes(bytes(space))
"""


@pytest.fixture(scope="module")
def desktop(mirror):
    with gaps_desktop(mirror, "gaps-gpu") as d:
        d.mirror_dir = mirror.dir
        yield d


def unfake(d: Desktop) -> None:
    run(d.ga, "umount /sys/bus/pci/devices 2>/dev/null; rm -rf /run/gaps-fake-pci", check=False)


def fake(d: Desktop, *specs: str) -> None:
    unfake(d)
    code = base64.b64encode(FAKE.encode()).decode()
    run(d.ga, f"echo {code} | base64 -d > /run/gaps-fake.py && python3 -I /run/gaps-fake.py {' '.join(specs)} && "
              "mount --bind /run/gaps-fake-pci /sys/bus/pci/devices && lspci -Dnn | grep -i 10de")


def status(d: Desktop) -> dict:
    return json.loads(run(d.ga, "samurai hw gpu-unlock status --json"))


def refused(d: Desktop, command: str, *words: str) -> str:
    out = run(d.ga, f"{command} 2>&1; echo rc=$?", check=False)
    print(f"$ {command}\n{out}")
    assert "rc=0" not in out.splitlines()[-1] and all(w in out for w in words), out
    return out


def hardware_page(d: Desktop, name: str, shown: bool) -> None:
    d.open_toolbox("hardware")
    d.wait_text("Devices", 120)
    time.sleep(5)
    if shown:
        d.wait_text("tensor-throughput", 60)
    else:
        d.wheel(10, "down")
        time.sleep(1)
        assert not d.find("tensor-throughput") and not d.find("Build gpu-unlock"), "section shown"
    d.shot(name)


MODULES = ("for d in /usr/lib/modules/*/; do [ -f $d/pkgbase ] || continue; "
           "echo \"$(cat $d/pkgbase) headers=$([ -f $d/build/Makefile ] && echo yes || echo no) "
           "module=$(find $d -name 'gpu_unlock.ko*' | head -1)\"; done; dkms status 2>/dev/null; true")


def test_1_nothing_is_offered_without_a_card(desktop):
    st = status(desktop)
    assert not st["any_compatible"] and not st["cards"] and not st["package_installed"], st
    refused(desktop, "samurai hw gpu-unlock build --yes", "no compatible NVIDIA card")
    refused(desktop, "samurai hw gpu-unlock enable --yes", "not installed", "no NVIDIA card here has a gpu-unlock recipe")
    hardware_page(desktop, "gpu-1-no-card", shown=False)


def test_2_builder_package_from_the_stable_repository(desktop):
    run(desktop.ga, "pacman -Syu --noconfirm >/var/log/gaps-syu.log 2>&1", timeout=1800)
    out = run(desktop.ga, "pacman -S --noconfirm samurai-gpu-unlock 2>&1 | tail -20; "
                          "pacman -Si samurai-gpu-unlock | grep -E '^(Repository|Version)'; "
                          "pacman -Q samurai-gpu-unlock; ls /usr/bin/samurai-gpu-unlock-build", timeout=900)
    print(out)
    assert re.search(r"Repository\s*: samurai\b", out) and "samurai-gpu-unlock 2.0.0-" in out, out
    st = status(desktop)
    assert st["package_installed"] and not st["built"] and not st["any_compatible"], st
    hardware_page(desktop, "gpu-2-package-no-card", shown=False)


def test_3_faked_card_is_offered_and_refused_without_a_managed_driver(desktop):
    fake(desktop, f"{CARD}=2204")
    st = status(desktop)
    assert st["any_compatible"] and st["cards"][0]["family"] == "GA102" and not st["nvidia_managed"], st
    refused(desktop, "samurai hw gpu-unlock build --yes", "managed NVIDIA driver")
    refused(desktop, "samurai hw gpu-unlock enable --yes", "not built yet", "run samurai hw apply")
    hardware_page(desktop, "gpu-3-card-no-driver", shown=True)
    desktop.wait_text("untested, potentially unstable", 60)
    assert not desktop.find("Build gpu-unlock"), "build offered without a managed driver"


def test_4_driver_then_build_with_the_published_tools(desktop):
    fake(desktop, f"{CARD}=2204")
    out = run(desktop.ga, "samurai hw apply --yes >/var/log/gaps-hw.log 2>&1; echo rc=$?; tail -25 /var/log/gaps-hw.log; "
                          "pacman -Qq | grep -E 'nvidia|headers'", timeout=1800)
    print(out)
    assert status(desktop)["nvidia_managed"], out
    print("before:", run(desktop.ga, MODULES))
    out = run(desktop.ga, "samurai hw gpu-unlock build --yes >/var/log/gaps-build1.log 2>&1; echo rc=$?; "
                          "grep -v '^ *[0-9% ]' /var/log/gaps-build1.log | tail -12", timeout=2400, check=False)
    print("[published] build:", out)
    print("[published] result:", run(desktop.ga, MODULES))
    print("[published] status:", status(desktop))


def test_5_fixed_build_from_the_toolbox(desktop):
    packages = [pathlib.Path(p) for p in os.environ.get("SAMURAI_TEST_GPU_PKGS", "").split(":") if p]
    if not packages:
        pytest.skip("set SAMURAI_TEST_GPU_PKGS to the fixed builds")
    fake(desktop, f"{CARD}=2204")
    print(install_packages(desktop.ga, desktop.mirror_dir, packages)[-600:])
    run(desktop.ga, "pacman -Rns --noconfirm gpu-unlock-dkms gpu-unlock-firmware >/dev/null 2>&1; "
                    "pacman -R --noconfirm linux-cachyos-headers >/dev/null 2>&1; true")
    assert "headers=no" in run(desktop.ga, MODULES)
    refused(desktop, "samurai-gpu-unlock-build", "kernel headers are missing", "linux-cachyos-headers cachyos/pahole")
    plan = run(desktop.ga, "samurai hw gpu-unlock build --dry-run")
    print(plan)
    assert "linux-cachyos-headers cachyos/pahole" in plan, plan
    desktop.open_toolbox("hardware")
    desktop.wait_text("Devices", 120)
    time.sleep(5)
    desktop.click("Build gpu-unlock", 0, timeout=120)
    desktop.wait_text("Cancel", 60)
    desktop.shot("gpu-5-build-confirm")
    desktop.confirm("Build")
    desktop.authenticate()
    time.sleep(20)
    desktop.shot("gpu-5-building")
    line = helper_ran(desktop, "gpu-unlock-build", 2400)
    desktop.shot("gpu-5-built")
    assert line.endswith("exit code 0"), line + "\n" + run(desktop.ga, "journalctl -q -t samurai-gui-helper | tail -30")
    result = run(desktop.ga, MODULES + "; modinfo -F vermagic gpu_unlock")
    print("[fixed] result:", result)
    assert "headers=yes module=/usr/lib/modules/" in result and "installed" in result, result
    st = status(desktop)
    assert st["built"] and not st["module_loaded"], st


def switch_of(d: Desktop) -> tuple[int, int]:
    """The per-card switch: the rightmost drawn thing beside the card's badges, found by pixels."""
    row = d.wait_text("untested, potentially unstable", 60)[-1]     # the card's badge
    png = d.shot("ocr")
    width, _ = d.size(png)
    left, top, w, h = width - 220, max(row[1] - 14, 0), 190, 44
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(png), "-vf",
                          f"crop={w}:{h}:{left}:{top},format=gray", "-f", "rawvideo", "-"],
                         capture_output=True, check=True).stdout
    columns = [len({raw[y * w + x] // 12 for y in range(h)}) > 1 for x in range(w)]
    runs, start = [], None
    for x, drawn in enumerate(columns + [False]):
        if drawn and start is None:
            start = x
        elif not drawn and start is not None:
            runs.append((x - start, start))
            start = None
    wide = [r for r in runs if r[0] >= 14]
    assert wide, f"no switch found: {runs}"
    size, at = max(wide, key=lambda r: r[1])
    return left + at + size // 2, top + h // 2


def targets(d: Desktop) -> str:
    return run(d.ga, "grep -o 'gpu_unlock.targets=[^ ]*' /boot/limine/limine.conf | sort -u", check=False).strip()


def toggle(d: Desktop, label: str, verb: str) -> None:
    d.open_toolbox("hardware")
    d.wait_text("Devices", 120)
    time.sleep(5)
    d.vm.key("meta_l", "pgup")          # maximised: the switch sits at the right edge
    time.sleep(2)
    d.wait_text("tensor-throughput", 60)
    d.click_at(*switch_of(d))
    d.shot(f"gpu-6-{verb}-confirm")
    d.confirm(label)
    d.authenticate()
    assert helper_ran(d, verb).endswith("exit code 0")


def test_6_enable_disable_and_refusals(desktop):
    if not status(desktop)["built"]:
        pytest.skip("nothing was built")
    fake(desktop, f"{CARD}=2204", f"{OLD_CARD}=1b81")
    refused(desktop, f"samurai hw gpu-unlock enable --yes --card {OLD_CARD}", "no gpu-unlock recipe", "Nothing will be changed")
    refused(desktop, "samurai hw gpu-unlock enable --yes --card 0000:55:00.0", "not an NVIDIA display card")
    refused(desktop, f"samurai hw gpu-unlock disable --yes --card {CARD}", "not currently targeted")
    assert targets(desktop) == ""
    fake(desktop, f"{CARD}=2204")
    toggle(desktop, "Enable", "gpu-unlock-enable-card")
    assert targets(desktop) == f"gpu_unlock.targets={CARD}"
    toggle(desktop, "Disable", "gpu-unlock-disable-card")
    assert targets(desktop) == ""
    out = run(desktop.ga, "samurai hw gpu-unlock enable --yes")
    print(out)
    assert "untested, potentially unstable" in out and targets(desktop) == f"gpu_unlock.targets={CARD}", out


def test_7_boot_with_the_parameter_and_no_card(desktop):
    if not targets(desktop):
        pytest.skip("nothing is enabled")
    desktop.close_toolbox()
    unfake(desktop)
    desktop.ga = reboot(desktop.vm, desktop.ga)
    wait_for_plasma(desktop.ga)
    out = run(desktop.ga, "cat /proc/cmdline; lsmod | grep -c '^gpu_unlock'; journalctl -b -o cat | grep -i gpu_unlock | head; "
                          "echo failed=$(systemctl --failed --no-legend | awk '{print $2}'); samurai health 2>&1 | grep -i -A3 gpu; "
                          "samurai hw gpu-unlock status", check=False)
    print(out)
    assert f"gpu_unlock.targets={CARD}" in out, out
    assert "failed=\n" in out or out.rstrip().endswith("failed="), out
    print(run(desktop.ga, "samurai hw gpu-unlock disable --yes"))
    assert targets(desktop) == "", "disable must work after the card is gone"
