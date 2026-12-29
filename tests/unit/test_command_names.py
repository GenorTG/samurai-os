"""Plasma keeps every "executable" source name for good: names must come from a small set."""
import json
import os
import re
import subprocess

from conftest import REPO

DASH = REPO / "dashboard"


def test_no_time_or_counter_from_outside_the_tag_in_a_command_name():
    for qml in DASH.rglob("*.qml"):
        for line in qml.read_text().splitlines():
            assert not re.search(r"#[pk]?[\"']? *\+ *(?!Tag\.next\(\)|[a-z]+\.seq = )[A-Za-z]", line), f"{qml.name}: {line}"
            assert not re.search(r"(at|seq): *Date\.now\(\) *}\)\)\)", line), f"{qml.name}: {line}"


def test_state_sh_fills_in_the_time(tmp_path):
    out = tmp_path / "s.json"
    subprocess.run(["sh", str(DASH / "plasmoid/contents/code/state.sh"), "write", str(out),
                    '{"seq":"@now@","at":"@iso@"}'], env={"PATH": os.environ["PATH"]}, check=True)
    data = json.loads(out.read_text())
    assert data["seq"] > 1_700_000_000_000 and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", data["at"])


def test_qml_braces_balance():
    """A dropped brace shipped a desktop that did not load (2026-12-29). No Qt in CI: count them."""
    skip = re.compile(r'"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|`[^`]*`|//[^\n]*|/\*.*?\*/'
                      r'|(?<=[(=,:] )/(?![/*])(?:\\.|\[[^\]]*\]|[^/\\\n])+/|(?<=\()/(?![/*])(?:\\.|\[[^\]]*\]|[^/\\\n])+/', re.S)
    for qml in DASH.rglob("*.qml"):
        code = skip.sub("", qml.read_text())
        assert code.count("{") == code.count("}"), qml.name
