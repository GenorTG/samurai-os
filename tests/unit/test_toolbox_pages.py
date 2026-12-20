"""The Toolbox pages and the privilege table agree: every verb a page asks for exists in
`operations.cpp`, every page is registered and built, and the Health quick fixes name real checks.
(docs/TOOLBOX-EXPANSION.md)"""
from __future__ import annotations

import re

import pytest

from conftest import REPO

GUI = REPO / "toolbox" / "gui"
PAGES = GUI / "qml" / "pages"
CORE = REPO / "toolbox" / "crates" / "samurai-core" / "src"

NEW_PAGES = ["MaintenancePage", "PerformancePage", "ServicesPage", "NetworkPage", "DesktopPage", "TailscalePage"]


def helper_verbs() -> set[str]:
    source = (GUI / "common" / "operations.cpp").read_text()
    return set(re.findall(r'\{"([a-z-]+)", Arity::', source))


def verbs_used(text: str) -> set[str]:
    """Verb-looking string literals: the verbs live in a few families, all hyphenated."""
    family = r"(?:maintain|tailscale|service|services|perf|firewall|net|fix|clean|pacnew|mirrors|hw|health|apps|kernel|boot|snap|gpu-unlock|channel)"
    return set(re.findall(rf'"({family}-[a-z-]+)"', text))


@pytest.mark.parametrize("page", sorted(p.stem for p in PAGES.glob("*Page.qml")))
def test_every_verb_a_page_uses_is_in_the_helper_table(page):
    text = (PAGES / f"{page}.qml").read_text()
    # QML builds some verbs as "service-" + verb: those pieces are checked below
    unknown = {v for v in verbs_used(text) if v not in helper_verbs() and not v.endswith("-")}
    assert not unknown, f"{page} asks for verbs the helper refuses: {sorted(unknown)}"


def test_services_page_builds_only_real_verbs():
    for verb in ("start", "stop", "restart", "enable", "disable"):
        assert f"service-{verb}" in helper_verbs()
    text = (PAGES / "ServicesPage.qml").read_text()
    assert 'verb: "service-" + verb' in text


def test_new_pages_are_registered_and_built():
    main = (GUI / "qml" / "Main.qml").read_text()
    cmake = (GUI / "CMakeLists.txt").read_text()
    for page in NEW_PAGES:
        assert (PAGES / f"{page}.qml").is_file()
        assert f'file: "{page}.qml"' in main, page
        assert f"qml/pages/{page}.qml" in cmake, page
    assert "qml/components/ActionRow.qml" in cmake
    ids = re.findall(r'\{ id: "([a-z]+)", title', main)
    assert len(ids) == len(set(ids))


def test_page_jumps_point_at_real_pages():
    main = (GUI / "qml" / "Main.qml").read_text()
    ids = set(re.findall(r'\{ id: "([a-z]+)", title', main))
    for f in PAGES.glob("*Page.qml"):
        text = f.read_text()
        for target in re.findall(r'(?:page|currentPage)\s*[:=]\s*"([a-z]+)"', text):
            assert target in ids, f"{f.name} jumps to a page that does not exist: {target}"


def test_health_quick_fixes_name_real_checks():
    text = (PAGES / "HealthPage.qml").read_text()
    block = text[text.index("readonly property var quick"):text.index("function runQuick")]
    keys = set(re.findall(r'^\s*"([a-z.-]+)": \[', block, re.M))
    checks = (CORE / "health" / "checks.rs").read_text()
    ids = set(re.findall(r'check!\(\s*"([a-z.-]+)"', checks))
    assert len(keys) >= 10
    assert keys <= ids, sorted(keys - ids)


def test_cli_commands_the_pages_run_exist():
    lib = (CORE / "lib.rs").read_text()
    commands = set(re.findall(r'^\s*"([a-z]+)" => ', lib, re.M))
    for f in PAGES.glob("*Page.qml"):
        for first in re.findall(r'(?:query|cli:)\s*\(?\[\s*"([a-z]+)"', f.read_text()):
            assert first in commands, f"{f.name} runs `samurai {first}`"
