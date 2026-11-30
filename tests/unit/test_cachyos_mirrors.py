"""Every list of CachyOS servers we ship stays identical and free of retired hosts."""
from __future__ import annotations

import re

import pytest

from conftest import REPO

# nl.cachyos.org lost its DNS record (2026-11-28)
RETIRED = ("nl.cachyos.org",)
CONFIGS = [
    "installer/pacman.conf.target",
    "iso/pacman.conf",
    "iso/airootfs/etc/pacman.conf",
    "iso/airootfs/usr/share/samurai/pacman.conf.target",
]


def _servers(path: str) -> list[str]:
    text = (REPO / path).read_text()
    block = re.search(r"(?ms)^\[cachyos\]$(.*?)(?=^\[|\Z)", text)
    assert block, path
    return re.findall(r"(?m)^Server = (\S+)", block.group(1))


@pytest.mark.parametrize("path", CONFIGS)
def test_cachyos_servers_match_the_installed_config(path):
    assert _servers(path) == _servers(CONFIGS[0])
    assert len(_servers(path)) >= 3


@pytest.mark.parametrize("path", CONFIGS + ["ci/build-iso.sh"])
def test_no_retired_mirror(path):
    text = (REPO / path).read_text()
    assert not [host for host in RETIRED if host in text]
