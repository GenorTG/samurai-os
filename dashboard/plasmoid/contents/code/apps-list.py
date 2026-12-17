#!/usr/bin/python3 -I
"""Application list for the start menu: one tab-separated line per launcher.

    <desktop file path> TAB <name> TAB <icon> TAB <comment> TAB <group> TAB <keywords>

Reads the XDG applications directories, honours NoDisplay/Hidden/OnlyShowIn/NotShowIn/TryExec,
picks the name for the user's language, and maps the freedesktop categories to the menu's few groups.
"""
import os
import shutil
import sys

GROUPS = [  # first match wins
    ("Games", {"Game"}),
    ("Development", {"Development", "IDE"}),
    ("Graphics", {"Graphics"}),
    ("Media", {"AudioVideo", "Audio", "Video"}),
    ("Internet", {"Network", "WebBrowser", "Email", "InstantMessaging", "Chat"}),
    ("Office", {"Office"}),
    ("System", {"System", "Settings", "PackageManager", "Monitor"}),
    ("Utilities", {"Utility", "Accessibility"}),
]


def dirs():
    home = os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")
    sysdirs = (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":")
    out = [os.path.join(home, "applications")] + [os.path.join(d, "applications") for d in sysdirs]
    out += ["/var/lib/flatpak/exports/share/applications", os.path.join(home, "flatpak/exports/share/applications")]
    seen, res = set(), []
    for d in out:
        if d and d not in seen and os.path.isdir(d):
            seen.add(d)
            res.append(d)
    return res


def lang_keys():
    lang = (os.environ.get("LC_MESSAGES") or os.environ.get("LANG") or "").split(".")[0]
    keys = []
    if lang:
        keys.append(lang)
        if "_" in lang:
            keys.append(lang.split("_")[0])
    return keys


def parse(path, keys):
    entry, ok = {}, False
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for raw in f:
                line = raw.strip()
                if line.startswith("["):
                    ok = line == "[Desktop Entry]"
                    continue
                if not ok or "=" not in line or line.startswith("#"):
                    continue
                k, v = line.split("=", 1)
                entry[k.strip()] = v.strip()
    except OSError:
        return None
    return entry


def pick(entry, field, keys):
    for k in keys:
        v = entry.get(f"{field}[{k}]")
        if v:
            return v
    return entry.get(field, "")


def main():
    keys = lang_keys()
    desktops = {d.strip().lower() for d in (os.environ.get("XDG_CURRENT_DESKTOP") or "KDE").split(":")}
    seen, rows = set(), []
    for d in dirs():
        for root, _, files in os.walk(d):
            for fn in files:
                if not fn.endswith(".desktop"):
                    continue
                path = os.path.join(root, fn)
                did = os.path.relpath(path, d).replace("/", "-")
                if did in seen:
                    continue
                seen.add(did)
                e = parse(path, keys)
                if not e or e.get("Type", "Application") != "Application":
                    continue
                if e.get("NoDisplay") == "true" or e.get("Hidden") == "true":
                    continue
                only = {x.lower() for x in e.get("OnlyShowIn", "").split(";") if x}
                notin = {x.lower() for x in e.get("NotShowIn", "").split(";") if x}
                if (only and not (only & desktops)) or (notin & desktops):
                    continue
                try_exec = e.get("TryExec")
                if try_exec and not shutil.which(try_exec):
                    continue
                name = pick(e, "Name", keys)
                if not name:
                    continue
                cats = {c for c in e.get("Categories", "").split(";") if c}
                group = next((g for g, s in GROUPS if cats & s), "Other")
                rows.append((path, name, e.get("Icon", ""), pick(e, "Comment", keys),
                             group, (pick(e, "Keywords", keys) + " " + pick(e, "GenericName", keys)).strip()))
    rows.sort(key=lambda r: r[1].lower())
    for r in rows:
        sys.stdout.write("\t".join(x.replace("\t", " ").replace("\n", " ") for x in r) + "\n")


if __name__ == "__main__":
    main()
