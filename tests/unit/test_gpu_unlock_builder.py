"""samurai-gpu-unlock-build downloads with curl, which Arch's AppArmor profile confines."""
from pathlib import Path

BUILDER = (Path(__file__).parents[2] / "pkgbuilds/samurai-gpu-unlock/samurai-gpu-unlock-build").read_text()


def test_work_directory_is_where_apparmor_lets_curl_write():
    assert "WORK_PREFIX=/var/tmp/" in BUILDER
    assert 'mktemp -d "${WORK_PREFIX}XXXXXX"' in BUILDER
    assert 'WORK="$BUILD_HOME' not in BUILDER


def test_leftovers_of_failed_builds_are_removed():
    assert 'rm -rf -- "$BUILD_HOME/src" "$WORK_PREFIX"*' in BUILDER
    assert "trap 'rm -rf -- \"$WORK\"' EXIT" in BUILDER
