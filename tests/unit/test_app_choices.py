"""One place per choice (Genor 2026-12-01): what the installers' application lists may offer,
what the planner does with a profile that names something twice, and the chat/editor picks."""
from __future__ import annotations

import re
import sys
import tomllib

import pytest

from conftest import REPO, load_script

sys.path.insert(0, str(REPO / "installer" / "gui"))
from samurai_installer import engine, model  # noqa: E402

TOOLS = engine.Tools.from_checkout(REPO)


@pytest.fixture
def gui_catalog(tmp_path, monkeypatch):
    """The graphical installer's catalog without pacman (an empty package index)."""
    index = tmp_path / "index.json"
    index.write_text("{}")
    monkeypatch.setenv("SAMURAI_APPS_FAKE_INDEX", str(index))
    return engine.catalog(TOOLS)


@pytest.fixture(scope="module")
def planner():
    return load_script(REPO / "installer" / "samurai-profile-plan", "samurai_profile_plan_c")


@pytest.fixture(scope="module")
def catalog(planner):
    return planner.load_catalog(str(REPO / "catalog"))


def profile(apps, docker="none", ollama=False, gaming=None, **dev):
    return {"packages": {"desktop": "kde", "browsers": ["firefox"], "apps": apps},
            "development": {"docker": docker, "ollama": ollama, **dev},
            "gaming": gaming or {"enabled": False}}


# ------------------------------------------------------------------ new picks
@pytest.mark.parametrize("app_id, category, package, source", [
    ("vesktop", "communication", "vesktop-bin", "cachyos"),
    ("discord", "communication", "discord", "repo"),     # old profiles keep the same system
    ("caprine", "communication", "samurai-caprine", "samurai"),
    ("whatsie", "communication", "whatsie", "samurai"),
    ("cursor", "development", "cursor-bin", "cachyos"),
    ("cursor-cli", "ai-cli", None, "user-script"),
])
def test_chat_and_editor_picks(catalog, app_id, category, package, source):
    app = catalog.apps[app_id]
    assert not app.hidden and app.category == category and app.source == source
    assert app.packages == ([package] if package else [])


def test_vesktop_is_the_discord_people_find_first(catalog):
    names = sorted((a.name for a in catalog.apps.values()
                    if a.category == "communication" and "discord" in a.name.lower()),
                   key=str.lower)
    assert names == ["Discord (Vesktop, recommended)", "Official Discord client"]


def test_our_new_packages_exist_and_are_pinned(catalog):
    for name in ("samurai-caprine", "whatsie"):
        assert (REPO / "pkgbuilds" / name / "PKGBUILD").is_file()
    whatsie = (REPO / "pkgbuilds" / "whatsie" / "PKGBUILD").read_text()
    assert re.search(r"(?m)^_commit=[0-9a-f]{40}\b", whatsie) and "#commit=$_commit" in whatsie
    caprine = (REPO / "pkgbuilds" / "samurai-caprine" / "PKGBUILD").read_text()
    # upstream's packages are world-writable and update themselves
    assert "chmod -R u=rwX,go=rX" in caprine and "-perm /6022" in caprine
    assert "app-update.yml" in caprine and "package-type" in caprine
    assert "unset APPIMAGE" in (REPO / "pkgbuilds" / "samurai-caprine" / "caprine.sh").read_text()


def test_names_are_unique_among_offered_apps(catalog):
    names = [a.name for a in catalog.apps.values() if not a.hidden]
    assert sorted({n for n in names if names.count(n) > 1}) == []


# ------------------------------------------------------------------ ownership
def test_ownership_names_real_apps(planner, catalog):
    for table in (planner.OWNED_APPS, planner.INCLUDED_APPS, planner.DOCKER_CONFLICTS):
        assert set(table) <= set(catalog.apps)
    assert set(planner.OWNED_CATEGORIES) <= set(catalog.categories)
    assert all(t in catalog.toggles for t in planner.OWNED_TOGGLES)
    owners = planner.app_ownership(catalog)
    assert {"docker", "ollama", "goverlay", "cursor-cli", "aider"} <= set(owners["owned"])
    assert "cursor" not in owners["owned"]


def depends(package: str) -> set[str]:
    text = (REPO / "pkgbuilds" / package / "PKGBUILD").read_text()
    body = re.search(r"(?ms)^depends=\((.*?)\)", text).group(1)
    return set(re.sub(r"(?m)#.*$", "", body).split())


def test_included_apps_match_what_the_meta_packages_pull(planner, catalog):
    scopes = {
        "all": depends("samurai-base") | depends("samurai-settings-dev"),
        "desktop": depends("samurai-desktop-base"),
        "kde": depends("samurai-desktop-kde"),
    }
    plasma_meta = {"discover"}      # a dependency of Arch's plasma-meta, not listed by us
    for app_id, scope in planner.INCLUDED_APPS.items():
        assert set(catalog.apps[app_id].packages) <= scopes[scope] | plasma_meta, app_id
    # and nothing that is always installed is still offered as a free choice
    listed = planner.app_ownership(catalog)
    for app in catalog.apps.values():
        if app.hidden or not app.packages or app.id in listed["owned"]:
            continue
        for scope, pulled in scopes.items():
            if set(app.packages) <= pulled:
                assert app.id in planner.INCLUDED_APPS, f"{app.id} is already in the {scope} set"


@pytest.mark.parametrize("name", ["docker", "ollama", "goverlay", "podman", "discover", "elisa",
                                  "btop", "github-cli", "uv", "nvtop", "flatpak"])
def test_gui_catalog_carries_the_marks(gui_catalog, name):
    app = next(a for a in gui_catalog if a["id"] == name)
    assert app["owner"] or app["included"] or app["docker_conflict"]


# ------------------------------------------------------------------ the planner is the rule
def test_chosen_sections_drop_the_duplicate_app_entry(planner, catalog):
    apps, notes = planner.profile_apps(
        profile(["docker", "ollama", "goverlay", "vesktop", "aider", "firefox"],
                docker="group", ollama=True, gaming={"enabled": True}, ai_clis=["aider"]),
        catalog)
    assert apps == ["vesktop"] and notes == []


def test_rootless_docker_is_not_undone_by_a_bundle(planner, catalog):
    apps, _ = planner.profile_apps(profile(["@dev", "cursor"], docker="rootless"), catalog)
    assert "@dev" not in apps and "docker" not in apps
    assert {"visualStudioCodeOss", "neovim", "lazygit", "uv", "cursor"} <= set(apps)


def test_gaming_bundle_does_not_override_the_gaming_choice(planner, catalog):
    apps, _ = planner.profile_apps(
        profile(["@gaming"], gaming={"enabled": True, "heroic": False}), catalog)
    assert apps == ["lutris", "protonup-qt"]      # goverlay came with MangoHud
    plan = planner.build_plan(
        profile(["@gaming"], gaming={"enabled": True, "heroic": False}), catalog)
    assert "heroic-games-launcher" not in {p["name"] for p in plan["packages"]}


def test_profiles_that_only_name_the_app_keep_working(planner, catalog):
    wanted = ["docker", "ollama", "goverlay", "podman", "@dev", "@gaming", "@media", "discord"]
    assert planner.profile_apps(profile(wanted), catalog) == (wanted, [])
    bare = {"packages": {"apps": ["@dev"]}}
    assert planner.profile_apps(bare, catalog) == (["@dev"], [])


def test_podman_is_dropped_next_to_docker(planner, catalog):
    apps, notes = planner.profile_apps(profile(["podman", "vlc"], docker="group"), catalog)
    assert apps == ["vlc"] and "podman" in notes[0]


def test_every_bundle_has_at_most_one_owned_toggle(catalog):
    # profile_apps expands a bundle to its apps, so a second, uncovered toggle would be lost
    assert all(len(b.toggles) <= 1 for b in catalog.bundles.values())


def test_plan_lines_carry_the_apps(planner, catalog):
    plan = planner.build_plan(profile(["vesktop", "docker"], docker="group"), catalog)
    lines = planner.plan_lines(plan)
    assert [line for line in lines if line.startswith("app ")] == ["app vesktop"]
    postinstall = (REPO / "installer" / "samurai-postinstall").read_text()
    assert "mapfile -t APPS < <(plan_get app)" in postinstall
    assert 'pk.get("apps"' not in postinstall


# ------------------------------------------------------------------ terminal installer
def test_wizard_accepts_each_choice_once(planner, catalog):
    apps, notes = planner.wizard_apps(
        ["docker", "ollama", "goverlay", "claude-code", "brave", "btop", "podman", "@dev",
         "@gaming", "vesktop", "cursor"], "kde", "rootless", catalog)
    assert "@dev" not in apps and "@gaming" not in apps
    assert not {"docker", "ollama", "goverlay", "claude-code", "brave", "btop", "podman"} & set(apps)
    assert {"vesktop", "cursor", "neovim", "lutris"} <= set(apps)
    assert any("Docker" in n for n in notes) and any("Gaming" in n for n in notes)


def test_wizard_respects_a_declined_question(planner, catalog):
    apps, notes = planner.wizard_apps(["@dev", "docker"], "kde", "none", catalog)
    assert "docker" not in apps and "@dev" not in apps and notes
    # without a desktop there was no browser question and nothing from the desktop sets
    assert planner.wizard_apps(["flatpak"], "none", "none", catalog)[0] == ["flatpak"]


# ------------------------------------------------------------------ graphical installer
def test_gaming_page_groups_show_every_item_once_with_heroic_as_a_launcher():
    ids = [i for _, members in model.GAMING_GROUPS for i in members]
    assert sorted(ids) == sorted(i for i, _, _ in model.GAMING_ITEMS)
    assert dict(model.GAMING_GROUPS)["Game launchers"] == ("steam", "heroic")
    chosen = tomllib.loads(model.to_toml(model.Choices()))
    assert chosen["gaming"]["heroic"] is True


def test_loading_moves_app_entries_to_their_own_page(gui_catalog):
    choices = model.Choices(apps=["aider", "ollama", "brave", "docker", "vlc"], docker="none",
                            ai_clis=[], browsers=["firefox"])
    model.absorb_owned_apps(choices, gui_catalog)
    assert choices.ai_clis == ["aider"] and choices.ollama is True
    assert "brave" in choices.browsers
    assert choices.apps == ["docker", "vlc"]     # "No Docker": stays visible and removable
