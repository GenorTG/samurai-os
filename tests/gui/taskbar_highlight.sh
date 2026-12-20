#!/bin/sh
# The real taskbar beside the real desktop, offscreen, in an Arch container with plasma-workspace:
#   sh tests/gui/taskbar_highlight.sh      (pictures, bar at the bottom, land in /tmp/bar-*.png)
# Only the window list, Meta+D and the applet host are stand-ins (tests/gui/stubs).
set -e
repo=$(cd "$(dirname "$0")/../.." && pwd)
bar=/tmp/samurai-taskbar-qa
rm -rf "$bar" /tmp/samurai-desktop-title.json
cp -r "$repo/dashboard/plasmoids/org.samurai.taskbar/contents" "$bar"
for f in DesktopPalette.qml ThemeWatch.qml DesktopState.qml theme-cache.js; do cp "$repo/dashboard/plasmoid/contents/ui/$f" "$bar/ui/"; done
for f in theme.sh state.sh apps-list.py actions.sh; do cp "$repo/dashboard/plasmoid/contents/code/$f" "$bar/code/"; done
HOME=$(mktemp -d)
export HOME XDG_CONFIG_HOME="$HOME/.config" QML_XHR_ALLOW_FILE_READ=1 QT_QPA_PLATFORM=offscreen
mkdir -p "$HOME/.config/samurai"
echo '{"panes":[{"type":"clock","title":"Console","settings":{"taskbar":true}},{"type":"shortcuts","title":"Messaging","settings":{"taskbar":true}},{"type":"media","title":"Media"}]}' > "$HOME/.config/samurai/dashboard.json"
/usr/lib/qt6/bin/qmltestrunner -import "$repo/tests/gui/stubs" -input "$repo/tests/gui/tst_taskbar_highlight.qml"
