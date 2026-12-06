# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""kernel_cmdline() in samurai-postinstall: an encrypted root is named by its mapper
device. systemd-cryptsetup-generator gives only dev-mapper-luks-*.device an infinite job
timeout; root=UUID= of the inner filesystem timed out after 90 s while the passphrase
prompt waited, and the laptop dropped into emergency mode (2026-12-06)."""
import re
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = [REPO / "installer/samurai-postinstall", REPO / "iso/airootfs/usr/local/bin/samurai-postinstall"]


def run(script: Path, encrypt: int) -> str:
    body = re.search(r"^kernel_cmdline\(\) \{.*?^\}", script.read_text(), re.M | re.S).group(0)
    prog = f"""
installed() {{ return 1; }}
ROOT_UUID=inner-uuid LUKS_UUID=luks-uuid ROOT_FSTYPE=btrfs ENCRYPT={encrypt} AUTOKEY=0 RESUME_LUKS_UUID=
{body}
kernel_cmdline
"""
    return subprocess.run(["bash", "-c", prog], capture_output=True, text=True, check=True).stdout


@pytest.mark.parametrize("script", SCRIPTS, ids=["installer", "iso"])
def test_encrypted_root_uses_mapper_device(script):
    out = run(script, 1).split()
    assert out[0] == "root=/dev/mapper/luks-luks-uuid"
    assert "rd.luks.uuid=luks-uuid" in out
    assert not any(w.startswith("root=UUID=") for w in out)


@pytest.mark.parametrize("script", SCRIPTS, ids=["installer", "iso"])
def test_plain_root_keeps_uuid(script):
    assert run(script, 0).split()[0] == "root=UUID=inner-uuid"
