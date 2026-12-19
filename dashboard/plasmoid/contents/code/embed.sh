#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Holds a messenger's real window, without a title bar, over the Messaging widget.
# Wayland lets no program swallow another's window, so KWin moves it there: this writes a tiny
# KWin script and leaves it loaded, so a window that appears later (a cold start, or an app that
# was only in the tray) is docked the moment it opens. The next show or hide replaces it.
#   embed.sh show <app> <x> <y> <width> <height>
#   embed.sh hide
set -eu
run=${XDG_RUNTIME_DIR:-/tmp}
last=$run/samurai-embed.rect
js=$run/samurai-embed.js
apps="whatsie signal telegram discord vesktop element caprine slack thunderbird"

num() {
    case $1 in '' | *[!0-9]*) return 1 ;; esac
    [ "${#1}" -le 5 ]
}
case ${1:-} in
show)
    app=${2:-}
    case " $apps " in *" $app "*) ;; *) echo "unknown app" >&2; exit 2 ;; esac
    for v in "${3:-}" "${4:-}" "${5:-}" "${6:-}"; do num "$v" || { echo "bad geometry" >&2; exit 2; }; done
    rect="$3 $4 $5 $6"
    ;;
hide)
    app=""
    [ -r "$last" ] || exit 0
    rect=$(cat "$last")
    ;;
*) exit 2 ;;
esac
# shellcheck disable=SC2086
set -- $rect
[ "$#" -eq 4 ] || exit 2
for v in "$@"; do num "$v" || exit 2; done

cat >"$js" <<EOF
var target = "$app", r = { x: $1, y: $2, width: $3, height: $4 };
var apps = "$apps".split(" ");
function appOf(w) {
    var id = (String(w.desktopFileName) + " " + String(w.resourceClass)).toLowerCase();
    for (var i = 0; i < apps.length; i++)
        if (id.indexOf(apps[i]) >= 0) return apps[i];
    return "";
}
function docked(w) {
    var g = w.frameGeometry;
    // position only: an app with a larger minimum size keeps its own width
    return Math.abs(g.x - r.x) < 3 && Math.abs(g.y - r.y) < 3;
}
function place(w) {
    w.minimized = false;
    w.fullScreen = false;
    w.setMaximize(false, false);
    w.noBorder = true;
    w.frameGeometry = r;
    workspace.activeWindow = w;
}
workspace.windowAdded.connect(function (w) {
    if (target !== "" && w.normalWindow && appOf(w) === target) place(w);
});
var shown = false;
workspace.windowList().forEach(function (w) {
    var a = w.normalWindow ? appOf(w) : "";
    if (a === "") return;
    if (a === target && !shown) {
        shown = true;
        place(w);
    } else if (docked(w)) {
        w.noBorder = false;
        w.minimized = true;
    }
});
EOF
if [ -n "$app" ]; then printf '%s\n' "$rect" >"$last"; else rm -f "$last"; fi
kwin() {
    method=$1
    shift
    qdbus6 org.kde.KWin /Scripting "org.kde.kwin.Scripting.$method" "$@" >/dev/null 2>&1
}
kwin unloadScript samurai-embed || true
kwin loadScript "$js" samurai-embed
kwin start
