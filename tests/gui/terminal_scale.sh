#!/bin/sh
# Terminals built and destroyed under a 125 % window on the threaded render loop, in an Arch
# container with qt6-declarative >= 6.11, qmltermwidget, plasma5support and tmux:
#   sh tests/gui/terminal_scale.sh [directory holding another NativeTerminal.qml]
set -e
repo=$(cd "$(dirname "$0")/../.." && pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cp -r "$repo/dashboard/plasmoid/contents/ui" "$repo/dashboard/plasmoid/contents/code" "$dir/"
[ -z "${1:-}" ] || cp "$1/NativeTerminal.qml" "$dir/ui/"
cp "$repo/tests/gui/tst_terminal_scale.qml" "$dir/"
HOME=$(mktemp -d)
export HOME XDG_RUNTIME_DIR="$HOME" QT_SCALE_FACTOR="${QT_SCALE_FACTOR-1.25}" QSG_RENDER_LOOP=threaded
export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-offscreen}"
/usr/lib/qt6/bin/qmltestrunner -input "$dir/tst_terminal_scale.qml"
