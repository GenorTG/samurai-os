#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Per-game launch wrappers (GameMode, MangoHud, Gamescope) for Steam games.

Steam keeps a game's launch options in userdata/<id>/config/localconfig.vdf, so what the
Gaming widget sets is what Steam's own Properties dialog shows, and it is remembered by
Steam itself. Steam rewrites that file when it exits: it is only edited while Steam is
not running (exit 4 otherwise, the widget then offers to restart Steam).

  steam-launchopts.py get <appid>                 gamemode=0|1 mangohud=0|1 gamescope=0|1 proton=<tool|default>
  steam-launchopts.py set <appid> gamemode=1 ...  rewrite the LaunchOptions of that game

Runs as thin glue (a click, not a poll): Rust would gain nothing here.
"""
import os
import re
import sys
from pathlib import Path

WRAPPERS = {"gamemode": "gamemoderun", "mangohud": "mangohud", "gamescope": "gamescope --"}


def steam_root() -> Path:
    for p in (Path.home() / ".local/share/Steam", Path.home() / ".steam/steam"):
        if (p / "userdata").is_dir():
            return p
    sys.exit("steam: no userdata directory")


def localconfigs() -> list[Path]:
    """Every Steam account on this machine, most recently used first."""
    files = list((steam_root() / "userdata").glob("*/config/localconfig.vdf"))
    return sorted(files, key=lambda p: p.stat().st_mtime, reverse=True)


# ---- a small KeyValues (text VDF) reader/writer that keeps order
TOKEN = re.compile(r'"((?:[^"\\]|\\.)*)"|([{}])')


def parse(text: str) -> list:
    pos, stack, root = 0, [], []
    cur, key = root, None
    for m in TOKEN.finditer(text):
        if m.group(2) == "{":
            node = []
            cur.append([key, node])
            stack.append(cur)
            cur, key = node, None
        elif m.group(2) == "}":
            cur = stack.pop()
        elif key is None:
            key = m.group(1)
        else:
            cur.append([key, m.group(1)])
            key = None
    return root


def dump(node: list, depth: int = 0) -> str:
    out, tab = [], "\t" * depth
    for k, v in node:
        if isinstance(v, list):
            out.append(f'{tab}"{k}"\n{tab}{{\n{dump(v, depth + 1)}{tab}}}\n')
        else:
            out.append(f'{tab}"{k}"\t\t"{v}"\n')
    return "".join(out)


def child(node: list, name: str, create: bool) -> list | None:
    for k, v in node:
        if k.lower() == name.lower() and isinstance(v, list):
            return v
    if not create:
        return None
    new: list = []
    node.append([name, new])
    return new


def app_node(tree: list, appid: str, create: bool) -> list | None:
    n = tree
    for name in ("UserLocalConfigStore", "Software", "Valve", "Steam", "apps", appid):
        n = child(n, name, create)
        if n is None:
            return None
    return n


def flags_of(opts: str) -> dict:
    before = opts.split("%command%")[0] if "%command%" in opts else ""
    words = before.split()
    return {k: int(w.split()[0] in words) for k, w in WRAPPERS.items()}


def rebuild(opts: str, flags: dict) -> str:
    """Our wrappers in front of %command%; everything else the user wrote is kept."""
    if "%command%" in opts:
        before, after = opts.split("%command%", 1)
    else:
        before, after = "", (" " + opts if opts.strip() else "")
    ours = {w.split()[0] for w in WRAPPERS.values()} | {"--"}
    kept = [w for w in before.split() if w not in ours]
    wrap = [WRAPPERS[k] for k in ("gamemode", "mangohud", "gamescope") if flags.get(k)]
    if not wrap and not kept and not after.strip():
        return ""
    return " ".join(kept + wrap + ["%command%"]) + after


def proton_of(appid: str) -> str:
    """The compatibility tool Steam uses for this game (config.vdf CompatToolMapping);
    "default" when the game follows the global setting or runs natively."""
    cfg = steam_root() / "config/config.vdf"
    try:
        tree = parse(cfg.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return "default"
    n = tree
    for name in ("InstallConfigStore", "Software", "Valve", "Steam", "CompatToolMapping", appid):
        n = child(n, name, False)
        if n is None:
            return "default"
    name = next((v for k, v in n if k == "name"), "")
    return name.replace(" ", "_") or "default"


def steam_running() -> bool:
    for p in Path("/proc").iterdir():
        try:
            if p.name.isdigit() and (p / "comm").read_text().strip() == "steam":
                return True
        except OSError:
            pass
    return False


def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[0] not in ("get", "set") or not argv[1].isdigit():
        print(__doc__.strip().split("\n\n")[1], file=sys.stderr)
        return 2
    cmd, appid = argv[0], argv[1]
    files = localconfigs()
    if not files:
        print("steam: no localconfig.vdf (log in to Steam once)", file=sys.stderr)
        return 3
    path = files[0]
    tree = parse(path.read_text(encoding="utf-8", errors="replace"))
    node = app_node(tree, appid, create=False)
    opts = next((v for k, v in (node or []) if k == "LaunchOptions"), "")
    if cmd == "get":
        f = flags_of(opts)
        print(" ".join(f"{k}={v}" for k, v in f.items()) + " proton=" + proton_of(appid))
        return 0
    if steam_running():
        print("steam: running; launch options are written while Steam is closed", file=sys.stderr)
        return 4
    flags = flags_of(opts)
    for a in argv[2:]:
        k, _, v = a.partition("=")
        if k not in WRAPPERS or v not in ("0", "1"):
            print(f"bad option {a}", file=sys.stderr)
            return 2
        flags[k] = int(v)
    node = app_node(tree, appid, create=True)
    new = rebuild(opts, flags)
    for item in node:
        if item[0] == "LaunchOptions":
            item[1] = new
            break
    else:
        node.append(["LaunchOptions", new])
    bak = path.with_suffix(".vdf.samurai-bak")    # the file as it was before our last edit
    bak.write_bytes(path.read_bytes())
    tmp = path.with_suffix(".vdf.samurai-tmp")
    tmp.write_text(dump(tree), encoding="utf-8")
    os.replace(tmp, path)
    print(" ".join(f"{k}={v}" for k, v in flags.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
