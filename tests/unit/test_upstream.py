"""`samurai upstream` (ADR-0011): recipes pinned to official releases, built and installed on the
machine; planner, installer, updater, apps and adopt route those packages to it."""
from __future__ import annotations

import re
import subprocess
import tomllib

import pytest

from conftest import REPO, load_script

PKGDIR = REPO / "pkgbuilds" / "samurai-upstream"
TOOL = PKGDIR / "samurai-upstream"
NAMES = {"samurai-proton-ge", "samurai-miniforge", "samurai-python310", "samurai-python311",
         "samurai-python312", "samurai-python313"}
OFFICIAL = ("https://github.com/GloriousEggroll/proton-ge-custom",
            "https://github.com/conda-forge/miniforge",
            "https://github.com/astral-sh/python-build-standalone")


@pytest.fixture(scope="module")
def upstream():
    return load_script(TOOL, "samurai_upstream")


@pytest.fixture(scope="module")
def recipes(upstream):
    return upstream.load_recipes(PKGDIR)


@pytest.fixture(scope="module")
def planner():
    return load_script(REPO / "installer" / "samurai-profile-plan", "samurai_profile_plan_up")


@pytest.fixture(scope="module")
def plan_catalog(planner):
    return planner.load_catalog(str(REPO / "catalog"))


def default_profile() -> dict:
    return tomllib.loads((REPO / "installer" / "profile-default.toml").read_text())


# ------------------------------------------------------------------ recipes
def test_every_recipe_is_read_without_running_it(recipes):
    assert set(recipes) == NAMES
    for recipe in recipes.values():
        assert re.fullmatch(r"[0-9][0-9.]*-[0-9]+", recipe.version), recipe
        assert recipe.space_mib > 0 and recipe.description
    assert recipes["samurai-miniforge"].prefix == "/opt/miniforge"
    assert [r.name for r in recipes.values() if r.prefix] == ["samurai-miniforge"]


@pytest.mark.parametrize("name", sorted(NAMES))
def test_recipe_downloads_an_official_release_with_a_checksum(name):
    text = (PKGDIR / "recipes" / name / "PKGBUILD").read_text()
    url = re.search(r'(?m)^url="([^"]+)"', text).group(1)
    assert url in OFFICIAL
    assert re.search(r"(?ms)^source=\(.*?\$url/releases/download/\$?_?[A-Za-z{]", text)
    assert "latest" not in re.search(r"(?ms)^source=\((.*?)\)", text).group(1), "pinned releases only"
    sums = re.search(r"(?ms)^sha(256|512)sums=\((.*?)\)", text)
    values = re.findall(r"'([^']*)'", sums.group(2))
    assert values and all(re.fullmatch(r"[0-9a-f]{64}|[0-9a-f]{128}", v) for v in values), values


def test_local_recipe_checksums_are_current():
    run = subprocess.run(["python3", "-I", str(REPO / "ci" / "update-pkg-sums.py"), "--check"],
                         capture_output=True, text=True)
    assert run.returncode == 0, run.stdout


def test_the_repository_does_not_build_or_host_them():
    """ci/build-packages.sh builds pkgbuilds/*/ : the recipes sit one level down."""
    top = {p.parent.name for p in (REPO / "pkgbuilds").glob("*/PKGBUILD")}
    assert "samurai-upstream" in top and not NAMES & top
    meta = [p for p in (REPO / "pkgbuilds").glob("*/PKGBUILD")
            if NAMES & set(re.findall(r"samurai-[a-z0-9-]+", re.sub(r"(?m)#.*$", "", p.read_text())))]
    assert meta == [], "a [samurai] package must not depend on a package the repository lacks"


def test_recipe_dependencies_are_on_every_install(recipes):
    # the offline ISO carries these in its base set; pacman -U never needs the network for them
    for recipe in recipes.values():
        assert set(recipe.depends) <= {"bash", "glibc", "python"}, recipe.name


def test_tools_depend_on_the_builder():
    text = (REPO / "pkgbuilds" / "samurai-tools" / "PKGBUILD").read_text()
    assert re.search(r"(?m)^\s+samurai-upstream\b", text)
    assert "samurai-upstream" in (PKGDIR / "PKGBUILD").read_text()
    assert "fakeroot" in re.search(r"(?m)^depends=\((.*)\)$", (PKGDIR / "PKGBUILD").read_text()).group(1)


def test_downloads_retry():
    conf = (PKGDIR / "makepkg.conf").read_text()
    out = subprocess.run(["bash", "-c", f'source "{PKGDIR}/makepkg.conf"; printf %s "${{DLAGENTS[0]}}"'],
                         capture_output=True, text=True, check=True).stdout
    for option in ("--retry 5", "--retry-all-errors", "--connect-timeout", "--speed-time", "-C -"):
        assert option in out, option
    assert "INTEGRITY_CHECK=(sha256)" in conf


@pytest.mark.parametrize("line", ['pkgver=$(date)', 'pkgver="1.$_x"', "# pkgver=1"])
def test_a_recipe_needs_literal_facts(upstream, tmp_path, line):
    directory = tmp_path / "x"
    directory.mkdir()
    (directory / "PKGBUILD").write_text(
        f"# upstream-space-mib: 1\npkgname=x\n{line}\npkgrel=1\npkgdesc=d\n")
    with pytest.raises(upstream.UpstreamError):
        upstream.read_recipe(directory)


def test_unknown_names_are_refused(upstream, recipes):
    with pytest.raises(upstream.UpstreamError) as error:
        upstream.select(recipes, ["samurai-python39"])
    assert error.value.code == upstream.EXIT_USAGE
    with pytest.raises(upstream.UpstreamError):
        upstream.select(recipes, ["../../etc"])


@pytest.mark.parametrize("installed, order, state", [
    (None, 0, "absent"), ("1", 0, "current"), ("1", -1, "outdated"), ("1", 1, "newer")])
def test_state(upstream, recipes, installed, order, state):
    assert upstream.state_of(recipes["samurai-proton-ge"], installed,
                             compare=lambda a, b: order) == state


# ------------------------------------------------------------------ download, install, update
def builder(upstream, tmp_path):
    return upstream.Builder(root=PKGDIR, work=tmp_path, cache=tmp_path / "cache",
                            license=REPO / "LICENSE")


@pytest.mark.parametrize("results, attempts, kept", [
    ([0], 1, True),
    ([1, 0], 2, True),          # the partial file is kept for the resume
    ([1, 1, 0], 3, False),      # the last attempt starts from nothing (replaces a corrupt file)
])
def test_fetch_retries_then_starts_over(upstream, recipes, tmp_path, monkeypatch, results,
                                        attempts, kept):
    sources = tmp_path / "sources"
    sources.mkdir()
    (sources / "release.part").write_text("partial")
    seen = []

    def fake_run(cmd, **kw):
        assert cmd[-1] == "--verifysource" and cmd[:3] == ["runuser", "-u", "samurai-upstream"]
        seen.append((sources / "release.part").exists())
        return subprocess.CompletedProcess(cmd, results[len(seen) - 1])

    monkeypatch.setattr(upstream.subprocess, "run", fake_run)
    monkeypatch.setattr(upstream.time, "sleep", lambda s: None)
    builder(upstream, tmp_path).fetch(recipes["samurai-proton-ge"], tmp_path, sources)
    assert len(seen) == attempts and seen[-1] is kept


def test_fetch_gives_up_and_leaves_nothing(upstream, recipes, tmp_path, monkeypatch):
    sources = tmp_path / "sources"
    sources.mkdir()

    def fake_run(cmd, **kw):
        (sources / "bad").write_text("wrong bytes")
        return subprocess.CompletedProcess(cmd, 1)

    monkeypatch.setattr(upstream.subprocess, "run", fake_run)
    monkeypatch.setattr(upstream.time, "sleep", lambda s: None)
    with pytest.raises(upstream.UpstreamError, match="expected checksum"):
        builder(upstream, tmp_path).fetch(recipes["samurai-proton-ge"], tmp_path, sources)
    assert list(sources.iterdir()) == []


def test_makepkg_runs_unprivileged_with_a_clean_environment(upstream, tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_TOKEN", "x")
    monkeypatch.setenv("https_proxy", "http://proxy:1")
    command = builder(upstream, tmp_path).makepkg(tmp_path, tmp_path / "s", ["--force"])
    assert command[:6] == ["runuser", "-u", "samurai-upstream", "--", "env", "-i"]
    assert "https_proxy=http://proxy:1" in command and not any("SECRET" in c for c in command)
    assert command[command.index("--config") + 1] == str(PKGDIR / "makepkg.conf")


def package(tmp_path, name: str, version: str, filename: str):
    root = tmp_path / "content"
    root.mkdir(exist_ok=True)
    (root / ".PKGINFO").write_text(f"pkgname = {name}\npkgver = {version}\n")
    out = tmp_path / "out"
    out.mkdir(exist_ok=True)
    subprocess.run(["bsdtar", "-cf", str(out / filename), "-C", str(root), ".PKGINFO"], check=True)
    return out


needs_bsdtar = pytest.mark.skipif(
    subprocess.run(["sh", "-c", "command -v bsdtar"], capture_output=True).returncode != 0,
    reason="needs bsdtar")


@needs_bsdtar
def test_only_the_expected_package_is_taken(upstream, recipes, tmp_path, monkeypatch):
    monkeypatch.setattr(upstream.os, "chown", lambda *a, **k: None)
    recipe = recipes["samurai-python313"]
    out = package(tmp_path, recipe.name, recipe.version, "a.pkg.tar")
    got = upstream.collect(recipe, out, tmp_path / "ready")
    assert got == tmp_path / "ready" / "a.pkg.tar" and got.is_file()
    for name, version in (("glibc", recipe.version), (recipe.name, "9-9")):
        out = package(tmp_path, name, version, "b.pkg.tar")
        with pytest.raises(upstream.UpstreamError, match="expected"):
            upstream.collect(recipe, out, tmp_path / "ready")
        assert not (tmp_path / "ready" / "b.pkg.tar").exists()


def test_a_link_in_place_of_the_package_is_refused(upstream, recipes, tmp_path):
    victim = tmp_path / "victim"
    victim.write_text("secret")
    victim.chmod(0o600)
    out = tmp_path / "out"
    out.mkdir()
    (out / "x.pkg.tar").symlink_to(victim)
    with pytest.raises(upstream.UpstreamError, match="regular file"):
        upstream.collect(recipes["samurai-python313"], out, tmp_path / "ready")
    assert victim.stat().st_mode & 0o777 == 0o600, "root must not chmod through the link"
    assert list((tmp_path / "ready").iterdir()) == []


def test_install_hands_pacman_exactly_one_checked_file(upstream, recipes, tmp_path, monkeypatch):
    recipe = recipes["samurai-python312"]
    built = tmp_path / "ready" / "pkg.pkg.tar"
    commands = []
    b = builder(upstream, tmp_path)

    def fake_build(self, wanted, destination):
        built.write_text("x")
        return built

    monkeypatch.setattr(upstream.Builder, "build", fake_build)
    monkeypatch.setattr(upstream.subprocess, "run",
                        lambda cmd, **kw: commands.append(cmd) or subprocess.CompletedProcess(cmd, 0))
    monkeypatch.setattr(upstream, "installed_versions", lambda: {recipe.name: recipe.version})
    upstream.install(b, recipe, noconfirm=True)
    assert commands == [["pacman", "-U", "--needed", "--noconfirm", "--", str(built)]]
    assert not built.exists()
    # pacman's exit status is not trusted on its own
    monkeypatch.setattr(upstream, "installed_versions", lambda: {})
    with pytest.raises(upstream.UpstreamError, match="not installed"):
        upstream.install(b, recipe, noconfirm=False)
    assert "--noconfirm" not in commands[-1]


def run_command(upstream, recipes, monkeypatch, tmp_path, argv, installed, fail=()):
    done = []

    def fake_install(b, recipe, noconfirm):
        if recipe.name in fail:
            raise upstream.UpstreamError(f"{recipe.name}: no network")
        done.append(recipe.name)

    monkeypatch.setattr(upstream, "install", fake_install)
    monkeypatch.setattr(upstream, "installed_versions", lambda: installed)
    monkeypatch.setattr(upstream, "vercmp", lambda a, b: -1 if a < b else int(a > b))
    monkeypatch.setattr(upstream, "state_of", lambda r, have: "absent" if have is None else
                        "current" if have == r.version else "outdated" if have == "old" else "newer")
    monkeypatch.setattr(upstream, "LOCK_PATH", tmp_path / "lock")
    args = upstream.build_parser().parse_args(["--root", str(PKGDIR), "--work", str(tmp_path), *argv])
    return args.run(args, recipes), done


def test_install_skips_current_and_newer(upstream, recipes, tmp_path, monkeypatch):
    have = {"samurai-python310": recipes["samurai-python310"].version, "samurai-python311": "99-1"}
    rc, done = run_command(upstream, recipes, monkeypatch, tmp_path,
                           ["install", "samurai-python310", "samurai-python311", "samurai-python312"], have)
    assert rc == 0 and done == ["samurai-python312"]


def test_update_rebuilds_only_outdated_installed_packages(upstream, recipes, tmp_path, monkeypatch):
    have = {"samurai-proton-ge": "old", "samurai-miniforge": recipes["samurai-miniforge"].version,
            "samurai-python313": "old"}
    rc, done = run_command(upstream, recipes, monkeypatch, tmp_path, ["update", "--noconfirm"], have)
    assert rc == 0 and done == ["samurai-proton-ge", "samurai-python313"]


def test_one_failure_does_not_cost_the_others(upstream, recipes, tmp_path, monkeypatch, capsys):
    rc, done = run_command(upstream, recipes, monkeypatch, tmp_path,
                           ["install", "samurai-proton-ge", "samurai-python313"], {},
                           fail={"samurai-proton-ge"})
    assert rc == 1 and done == ["samurai-python313"]
    assert "failed: samurai-proton-ge" in capsys.readouterr().err


# ------------------------------------------------------------------ planner
def test_planner_knows_exactly_the_recipes(planner, recipes):
    assert planner.UPSTREAM_PACKAGES == set(recipes)


def test_online_plans_build_from_upstream_offline_plans_use_the_medium(planner, plan_catalog):
    profile = default_profile()
    profile["development"]["python"] = ["3.12"]
    online = planner.plan_lines(planner.build_plan(profile, plan_catalog))
    wanted = {"samurai-proton-ge", "samurai-miniforge", "samurai-python312"}
    assert {f"upstream {n}" for n in wanted} <= set(online)
    assert not {f"pkg {n}" for n in wanted} & set(online)
    offline = planner.build_plan(profile, plan_catalog, offline=True)
    assert {f"pkg {n}" for n in wanted} <= set(planner.plan_lines(offline))
    assert offline["deferred"] == []


def test_explicit_profile_packages_are_routed_too(planner, plan_catalog):
    plan = planner.build_plan({"packages": {"desktop": "none", "install": ["samurai-python310"]}},
                              plan_catalog)
    assert "upstream samurai-python310" in planner.plan_lines(plan)


def test_offline_closure_is_split_by_source(planner):
    base = ["python3", str(REPO / "installer" / "samurai-profile-plan"), "--offline-closure",
            "--catalog", str(REPO / "catalog")]
    repo = subprocess.run(base, capture_output=True, text=True, check=True).stdout.split()
    built = subprocess.run(base + ["--upstream"], capture_output=True, text=True,
                           check=True).stdout.split()
    assert set(built) == NAMES, "the offline ISO carries every upstream package"
    assert not NAMES & set(repo) and "steam" in repo


def test_upstream_choices_name_the_right_command(planner, plan_catalog):
    profile = default_profile()
    profile["development"]["python"] = ["3.11"]
    commands = {f.id: f.command for f in planner.features(profile, plan_catalog)}
    assert commands["python3.11"] == "sudo samurai upstream install samurai-python311"
    assert commands["proton_ge"] == "sudo samurai upstream install samurai-proton-ge"
    assert commands["gamescope"] == "sudo pacman -S --needed gamescope"


# ------------------------------------------------------------------ installer and updater (shell)
def block(path: str, start: str, end: str) -> str:
    text = (REPO / path).read_text()
    return text[text.index(start):text.index(end)]


def test_a_failed_download_never_fails_the_install(tmp_path):
    body = block("installer/samurai-postinstall",
                 "### packages built from upstream releases", "### desktop (spec 14")
    code = ("set -euo pipefail\nlog() { echo \"log: $*\"; }\nnote() { echo \"note: $*\"; }\n"
            "samurai-upstream() { [ \"$3\" != samurai-proton-ge ]; }\n"
            "PLAN_UPSTREAM=(samurai-proton-ge samurai-miniforge)\n" + body + "\necho CONTINUED\n")
    run = subprocess.run(["bash", "-c", code], capture_output=True, text=True)
    assert run.returncode == 0, run.stderr
    assert "note: sudo samurai upstream install samurai-proton-ge" in run.stdout
    assert "upstream: samurai-miniforge installed" in run.stdout and "CONTINUED" in run.stdout
    assert "note: sudo samurai upstream install samurai-miniforge" not in run.stdout
    # a profile without such packages: nothing happens, also under `set -u`
    empty = code.replace("PLAN_UPSTREAM=(samurai-proton-ge samurai-miniforge)", "PLAN_UPSTREAM=()")
    run = subprocess.run(["bash", "-c", empty], capture_output=True, text=True)
    assert run.returncode == 0 and "note:" not in run.stdout


@pytest.mark.parametrize("rc, warned", [(0, False), (1, True)])
def test_update_rebuilds_after_the_transaction_and_only_warns(tmp_path, rc, warned):
    script = (REPO / "updates" / "samurai-update").read_text()
    assert script.index("### Stage 6: transaction") < script.index("### Stage 6b") \
        < script.index("### Stage 7: post checks")
    body = block("updates/samurai-update", "### Stage 6b", "### Stage 7: post checks")
    code = ("set -euo pipefail\nlog() { :; }\nwarn() { echo \"warn: $*\"; }\n"
            f"samurai-upstream() {{ echo \"ran: $*\"; return {rc}; }}\n"
            f"NOCONFIRM=1 LOG={tmp_path / 'log'}\n" + body + "echo CONTINUED\n")
    run = subprocess.run(["bash", "-c", code], capture_output=True, text=True)
    assert run.returncode == 0, run.stderr
    assert "ran: update --noconfirm" in run.stderr and "CONTINUED" in run.stdout
    assert ("warn:" in run.stdout) is warned
