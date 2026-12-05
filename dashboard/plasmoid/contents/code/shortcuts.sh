#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# The applications the desktop can pin to its Shortcuts widget.
#
#   shortcuts.sh list          one "desktop|Name|Icon" line per installed application
#
# Desktop entries are read, not guessed: a launcher that is hidden (NoDisplay), is a
# service, or has no icon is not something a person can click, so it is left out.
set -eu

list() {
    for dir in /usr/share/applications "$HOME/.local/share/applications"; do
        [ -d "$dir" ] || continue
        for f in "$dir"/*.desktop; do
            [ -r "$f" ] || continue
            awk -v file="$(basename "$f")" '
                BEGIN { section = ""; name = ""; icon = ""; hidden = 0 }
                /^\[/ { section = $0; next }
                section != "[Desktop Entry]" { next }
                /^Name=/          { if (name == "") name = substr($0, 6) }
                /^Icon=/          { icon = substr($0, 6) }
                /^NoDisplay=true/ { hidden = 1 }
                /^Hidden=true/    { hidden = 1 }
                /^Type=/          { if ($0 != "Type=Application") hidden = 1 }
                END {
                    if (hidden || name == "" || icon == "") exit
                    gsub(/\|/, " ", name)
                    gsub(/\|/, " ", icon)
                    print file "|" name "|" icon
                }' "$f"
        done
    done | sort -t'|' -k2
}

case "${1:-list}" in
list) list ;;
*)    exit 2 ;;
esac
