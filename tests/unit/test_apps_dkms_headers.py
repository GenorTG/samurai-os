# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""samurai apps adds <kernel>-headers for every installed kernel when it installs a -dkms package."""

def kernels(tmp_path, *names):
    for i, n in enumerate(names):
        d = tmp_path / f"7.{i}.0-x"
        d.mkdir()
        (d / "pkgbase").write_text(n + "\n")
    return str(tmp_path)


def test_headers_for_each_kernel(apps, tmp_path):
    mods = kernels(tmp_path, "linux-cachyos", "linux-zen")
    idx = apps.Index(sync={"linux-cachyos-headers": "cachyos", "linux-zen-headers": "extra"})
    assert apps.dkms_headers(["xone-dkms", "xone-dongle-firmware"], idx, mods) == \
        ["linux-cachyos-headers", "linux-zen-headers"]


def test_nothing_without_dkms_or_when_present(apps, tmp_path):
    mods = kernels(tmp_path, "linux-cachyos")
    idx = apps.Index(sync={"linux-cachyos-headers": "cachyos"}, installed={"linux-cachyos-headers"})
    assert apps.dkms_headers(["steam-devices"], idx, mods) == []
    assert apps.dkms_headers(["xpadneo-dkms"], idx, mods) == []
