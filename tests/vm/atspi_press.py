#!/usr/bin/env python3
"""Press a control of a running Qt app through AT-SPI (accessibility), stdlib + busctl only.

Runs inside the guest as the desktop user. Used where the VM's pointer never reaches the
compositor (Garuda fixture: KWin ignores the QEMU tablet, see test_migrate_app.py): the
control is still the app's real button, activated the way a screen reader activates it.

  atspi_press.py <app-name> press <label> [index]    DoAction(0) on the index-th match
  atspi_press.py <app-name> focus <label>            give the control keyboard focus
  atspi_press.py <app-name> settext <label> <text>   set an editable text field's contents
  atspi_press.py <app-name> dump                     list role + name of every node

The app must run with QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1.
"""
from __future__ import annotations

import json
import subprocess
import sys

ACC = "org.a11y.atspi.Accessible"


def bus() -> str:
    out = subprocess.run(["busctl", "--user", "--json=short", "call", "org.a11y.Bus", "/org/a11y/bus",
                          "org.a11y.Bus", "GetAddress"], capture_output=True, text=True, check=True).stdout
    return json.loads(out)["data"][0]


ADDR = bus()


def call(dest: str, path: str, iface: str, method: str, sig: str = "", *args: str) -> list:
    argv = ["busctl", f"--address={ADDR}", "--json=short", "--timeout=10", "call", dest, path, iface, method]
    if sig:
        argv += [sig, *args]
    r = subprocess.run(argv, capture_output=True, text=True, check=False)
    if r.returncode != 0:
        return []
    return json.loads(r.stdout)["data"]


def prop(dest: str, path: str, iface: str, name: str):
    d = call(dest, path, "org.freedesktop.DBus.Properties", "Get", "ss", iface, name)
    return d[0]["data"] if d else None


def children(dest: str, path: str) -> list[tuple[str, str]]:
    d = call(dest, path, ACC, "GetChildren")
    return [tuple(c) for c in d[0]] if d else []


def walk(dest: str, path: str, depth: int = 0, out: list | None = None) -> list:
    out = [] if out is None else out
    if depth > 40:
        return out
    name = prop(dest, path, ACC, "Name") or ""
    role = (call(dest, path, ACC, "GetRoleName") or [""])[0]
    out.append((dest, path, role, name))
    for cdest, cpath in children(dest, path):
        walk(cdest, cpath, depth + 1, out)
    return out


def app_nodes(app: str) -> list:
    for dest, path in children("org.a11y.atspi.Registry", "/org/a11y/atspi/accessible/root"):
        if app.lower() in (prop(dest, path, ACC, "Name") or "").lower():
            return walk(dest, path)
    raise SystemExit(f"no accessible application named {app!r}")


def main() -> int:
    app, verb = sys.argv[1], sys.argv[2]
    nodes = app_nodes(app)
    if verb == "dump":
        for _, path, role, name in nodes:
            print(f"{role:<20} {name!r}  {path}")
        return 0
    label = sys.argv[3]
    hits = [n for n in nodes if n[3].strip() == label] or [n for n in nodes if label in n[3]]
    if not hits:
        print(f"no control named {label!r}", file=sys.stderr)
        return 2
    if verb == "press":
        index = int(sys.argv[4]) if len(sys.argv) > 4 else 0
        dest, path, role, name = hits[index]
        ok = call(dest, path, "org.a11y.atspi.Action", "DoAction", "i", "0")
        print(f"pressed {role} {name!r}: {ok}")
        return 0 if ok and ok[0] else 3
    if verb == "focus":
        dest, path, role, name = hits[0]
        ok = call(dest, path, "org.a11y.atspi.Component", "GrabFocus")
        print(f"focused {role} {name!r}: {ok}")
        return 0 if ok and ok[0] else 3
    if verb == "settext":
        dest, path, role, name = hits[0]
        ok = call(dest, path, "org.a11y.atspi.EditableText", "SetTextContents", "s", sys.argv[4])
        print(f"set {role} {name!r}: {ok}")
        return 0 if ok and ok[0] else 3
    print(f"unknown verb {verb}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
