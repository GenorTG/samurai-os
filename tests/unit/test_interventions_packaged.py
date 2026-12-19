"""Every shipped intervention must be owned by samurai-tools, or `samurai update` refuses to run."""
import pathlib

REPO = pathlib.Path(__file__).resolve().parents[2]


def test_every_intervention_is_installed_by_the_package():
    pkgbuild = (REPO / "pkgbuilds" / "samurai-tools" / "PKGBUILD").read_text()
    for path in (REPO / "updates" / "interventions").iterdir():
        assert f"/usr/lib/samurai/interventions/{path.name}" in pkgbuild, path.name
