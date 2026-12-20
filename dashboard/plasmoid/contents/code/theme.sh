#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# The active KDE colour scheme, as flat key=#rrggbb lines.
#
#   theme.sh colors
#
# Kirigami's theme object resolves to black inside a desktop containment (the desktop
# window has no application palette to inherit), so the desktop reads the same file Plasma
# writes its scheme to. One small read per refresh, no daemon, and a scheme change shows up
# on the next refresh or immediatelly after a plasmashell restart.
set -u

cfg="${XDG_CONFIG_HOME:-$HOME/.config}/kdeglobals"
[ -r "$cfg" ] || cfg="/etc/xdg/kdeglobals"
[ -r "$cfg" ] || exit 1

awk -F= '
function rgb(v,    p) {
    if (v == "") return ""
    split(v, p, ",")
    if (length(p) != 3) return ""
    return sprintf("#%02x%02x%02x", p[1] + 0, p[2] + 0, p[3] + 0)
}
function lum(hex,    r, g, b) {
    r = strtonum("0x" substr(hex, 2, 2))
    g = strtonum("0x" substr(hex, 4, 2))
    b = strtonum("0x" substr(hex, 6, 2))
    return 0.299 * r + 0.587 * g + 0.114 * b
}
/^\[/ { sec = $0; gsub(/^\[|\]$/, "", sec); next }
sec == "Colors:Window" && $1 == "BackgroundNormal"  { bg = $2 }
sec == "Colors:Window" && $1 == "ForegroundNormal"  { fg = $2 }
sec == "Colors:Window" && $1 == "ForegroundInactive" { faint = $2 }
sec == "Colors:Window" && $1 == "ForegroundPositive" { pos = $2 }
sec == "Colors:Window" && $1 == "ForegroundNegative" { neg = $2 }
sec == "Colors:Window" && $1 == "ForegroundNeutral"  { neu = $2 }
sec == "Colors:Window" && $1 == "DecorationFocus"    { accent = $2 }
sec == "Colors:View"   && $1 == "BackgroundNormal"   { view = $2 }
sec == "Colors:View"   && $1 == "ForegroundNormal"   { viewfg = $2 }
END {
    bghex = rgb(bg);       if (bghex == "")       bghex = "#1b1e20"
    fghex = rgb(fg);       if (fghex == "")       fghex = "#eff0f1"
    faint = rgb(faint);    if (faint == "")       faint = "#a9a6a0"
    pos = rgb(pos);        if (pos == "")         pos = "#27ae60"
    neg = rgb(neg);        if (neg == "")         neg = "#da4453"
    neu = rgb(neu);        if (neu == "")         neu = "#f67400"
    accent = rgb(accent);  if (accent == "")      accent = "#3daee9"
    view = rgb(view);      if (view == "")        view = bghex
    viewfg = rgb(viewfg);  if (viewfg == "")      viewfg = fghex

    # the scheme has no "text on the accent" key: pick the readable one
    onaccent = (lum(accent) > 150) ? "#000000" : "#ffffff"

    printf "bg=%s\n", bghex
    printf "text=%s\n", fghex
    printf "faint=%s\n", faint
    printf "accent=%s\n", accent
    printf "textOnAccent=%s\n", onaccent
    printf "positive=%s\n", pos
    printf "negative=%s\n", neg
    printf "neutral=%s\n", neu
    printf "view=%s\n", view
    printf "viewText=%s\n", viewfg
}' "$cfg"

# the desktop's own look (Appearance): corners sharp|rounded, text scales
ui="${XDG_CONFIG_HOME:-$HOME/.config}/samurai/ui.json"
if [ -r "$ui" ]; then
    corners=$(sed -n 's/.*"corners" *: *"\([a-z]*\)".*/\1/p' "$ui" | head -n1)
    bar=$(sed -n 's/.*"barScale" *: *\([0-9.]*\).*/\1/p' "$ui" | head -n1)
    wid=$(sed -n 's/.*"widgetScale" *: *\([0-9.]*\).*/\1/p' "$ui" | head -n1)
    [ -n "$corners" ] && printf 'corners=%s\n' "$corners"
    [ -n "$bar" ] && printf 'barScale=%s\n' "$bar"
    [ -n "$wid" ] && printf 'widgetScale=%s\n' "$wid"
    hover=$(sed -n 's/.*"hoverFocus" *: *\([a-z]*\).*/\1/p' "$ui" | head -n1)
    delay=$(sed -n 's/.*"hoverDelay" *: *\([0-9.]*\).*/\1/p' "$ui" | head -n1)
    [ -n "$hover" ] && printf 'hoverFocus=%s\n' "$hover"
    [ -n "$delay" ] && printf 'hoverDelay=%s\n' "$delay"
fi
# Electron and GTK apps (Messenger, ...) read GNOME's colour preference, which Plasma leaves at
# "default" = light even on a dark scheme (Genor 2026-12-19). Keep it in step, writing only on change.
if command -v gsettings >/dev/null 2>&1; then
    want=$(awk -F= '/^\[/ { s = $0; next }
        s == "[Colors:Window]" && $1 == "BackgroundNormal" { split($2, c, ",")
            print (0.299 * c[1] + 0.587 * c[2] + 0.114 * c[3] < 128) ? "prefer-dark" : "prefer-light"; exit }' "$cfg")
    if [ -n "$want" ] && [ "$(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null)" != "'$want'" ]; then
        gsettings set org.gnome.desktop.interface color-scheme "$want" >/dev/null 2>&1 || true
    fi
fi
# Konsole's profile names one colour scheme and does not follow the desktop: while the desktop is
# light, a marked per-user copy of the light colours shadows it. A user's own file is left alone.
own="${XDG_DATA_HOME:-$HOME/.local/share}/konsole/Samurai.colorscheme"
light="${SAMURAI_KONSOLE_LIGHT:-/usr/share/konsole/SamuraiLight.colorscheme}"
ours() { [ "$(head -n1 "$own" 2>/dev/null)" = "# samurai-light" ]; }
if awk -F= '/^\[/ { s = $0; next }
        s == "[Colors:Window]" && $1 == "BackgroundNormal" { split($2, c, ",")
            found = (0.299 * c[1] + 0.587 * c[2] + 0.114 * c[3] >= 128) }
        END { exit !found }' "$cfg"; then
    if [ -r "$light" ] && [ ! -e "$own" ]; then
        mkdir -p "${own%/*}" && cp "$light" "$own"
    fi
elif ours; then
    rm -f "$own"
fi
exit 0
