#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
#   set-colors.sh dark|light
#
# The Appearance dialog's colour switch: the KDE colour scheme and the matching icons, nothing
# else (wallpaper, layout and the global theme stay). Everything that follows the scheme (the
# desktop, GTK, portal apps, Konsole) updates from the kdeglobals write; see theme.sh.
set -eu
case ${1:-} in
dark) scheme=Samurai icons=breeze-dark ;;
light) scheme=SamuraiLight icons=breeze ;;
*) echo "usage: set-colors.sh dark|light" >&2; exit 2 ;;
esac
plasma-apply-colorscheme "$scheme"
changeicons=${SAMURAI_CHANGEICONS:-/usr/lib/plasma-changeicons}
[ ! -x "$changeicons" ] || "$changeicons" "$icons" || true
