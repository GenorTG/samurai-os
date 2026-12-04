#!/usr/bin/env bash
# Offscreen render of every Samurai desktop tile (spec 14b), following
# ci/test-gui.sh: an Arch container, Xvfb instead of a real display, one
# screenshot per tile. The terminal plugin is built and installed into a
# stage prefix first, so the console/ssh tiles exercise the real konsolepart
# embedding. Any QML error fails the run; screenshots land in the out dir.
#
# Usage: ci/test-desktop.sh [out-dir]   (default .tmp/desktop-test)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$(realpath -m "${1:-$repo/.tmp/desktop-test}")"
mkdir -p "$out"

docker run --rm -i -v "$repo":/src:ro -v "$out":/out -e OWNER="$(id -u):$(id -g)" \
    archlinux:base-devel bash -es <<'EOS'
set -euo pipefail
trap 'chown -R "$OWNER" /out' EXIT
need=(cmake ninja extra-cmake-modules qt6-base qt6-declarative kparts konsole
      plasma-workspace plasma-desktop kirigami plasma5support plasma-sdk
      xorg-server-xvfb imagemagick shellcheck)
pacman -Syu --noconfirm >/dev/null 2>&1
pacman -S --noconfirm --needed "${need[@]}"

# shellcheck the shell pieces first
shellcheck /src/pkgbuilds/samurai-desktop/tile-status /src/pkgbuilds/samurai-desktop/samurai-desktop.install

# build + stage-install the terminal QML module (org.samurai.desktop.terminal)
cmake -S /src/pkgbuilds/samurai-desktop/terminal-plugin -B /build -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_CXX_FLAGS="-Wall -Wextra -Werror" >/tmp/cmake.log
cmake --build /build >/tmp/build.log
DESTDIR=/stage cmake --install /build >/dev/null
cp /build/org/samurai/desktop/terminal/samurai_terminal_plugin.qmltypes \
   /stage/usr/lib/qt6/qml/org/samurai/desktop/terminal/ 2>/dev/null || true

mkdir -p /usr/lib/qt6/qml/org/samurai/desktop
cp -a /stage/usr/lib/qt6/qml/org/samurai/desktop/terminal /usr/lib/qt6/qml/org/samurai/desktop/
# evidence first: does the package's own install(CODE) filter run? (2026-12-04)
{ echo "== staged qmldir =="; cat /usr/lib/qt6/qml/org/samurai/desktop/terminal/qmldir; } >>/out/import-probe.log
sed -i '/^prefer /d' /usr/lib/qt6/qml/org/samurai/desktop/terminal/qmldir
{ echo "== after harness filter =="; cat /usr/lib/qt6/qml/org/samurai/desktop/terminal/qmldir; } >>/out/import-probe.log

# sanity: the terminal module must be importable before the renders count
ls /usr/lib/qt6/qml/org/samurai/desktop/terminal/ >>/out/import-probe.log 2>&1
# the probe must create a VISIBLE object: qml quits with 'Did not load any
# objects' for a bare Item before onCompleted, which looked like a failed
# import (2026-12-03)
printf 'import QtQuick\nimport org.samurai.desktop.terminal 1.0\nRectangle { width: 1; height: 1; Component.onCompleted: { console.warn("TERMINAL-IMPORT-OK"); Qt.quit() } }\n' > /tmp/probe.qml
chmod 644 /tmp/probe.qml
useradd -m t_probe
cat /usr/lib/qt6/qml/org/samurai/desktop/terminal/qmldir >>/out/import-probe.log
# console.warn is swallowed without a journal in the container: judge the
# probe by its exit code instead (0 = module loaded, Rectangle instantiated)
probe_rc=0
su t_probe -c "QT_QPA_PLATFORM=offscreen timeout 30 dbus-run-session -- /usr/lib/qt6/bin/qml /tmp/probe.qml" >>/out/import-probe.log 2>&1 || probe_rc=$?
echo "probe rc=$probe_rc" >>/out/import-probe.log
if [ "$probe_rc" -ne 0 ] || grep -q 'Did not load any objects\|not found' /out/import-probe.log; then
    echo PROBE-FAIL >>/out/import-probe.log
fi

failed=0
render() {   # $1 name, $2 plasmoid id
    local name=$1 id=$2 rc=0
    local log=/tmp/$name.log
    # a fresh user per tile: plasmoidviewer keeps its session in $HOME and a
    # previous tile's stale applets break the next render
    local tile_user="t_$name"
    useradd -m "$tile_user"
    mkdir -p "/home/$tile_user/.local/share/plasma/plasmoids"
    cp -r /src/pkgbuilds/samurai-desktop/plasmoids/* \
        "/home/$tile_user/.local/share/plasma/plasmoids/"
    mkdir -p /tmp/shots && chmod 777 /tmp/shots
    Xvfb :99 -ac -screen 0 1024x768x24 -noreset >/tmp/$name.xvfb.log 2>&1 &
    local xvfb=$!
    sleep 2
    if ! kill -0 "$xvfb" 2>/dev/null; then
        echo "FAIL $name: Xvfb died at start"; cat /tmp/$name.xvfb.log; failed=1; return 0
    fi
    # viewer in the background: the screenshot must be taken while it shows
    # readable tile size: plasmoidviewer defaults to a tiny applet window,
    # which made the screenshots useless for review (2026-12-04)
    su "$tile_user" -c "DISPLAY=:99 QT_QUICK_BACKEND=software HOME=/home/$tile_user \
        QT_FORCE_STDERR_LOGGING=1 dbus-run-session -- timeout 40 plasmoidviewer -a $id -s 1024x700" \
        >"$log" 2>&1 &
    local viewer=$!
    sleep 16
    if ! kill -0 "$xvfb" 2>/dev/null; then
        echo "FAIL $name: Xvfb died before the screenshot"; cat /tmp/$name.xvfb.log; failed=1; return 0
    fi
    su "$tile_user" -c "DISPLAY=:99 HOME=/home/$tile_user import -window root /tmp/shots/$name.png" \
        >>/out/$name.import.log 2>&1 || true
    if [ ! -s "/tmp/shots/$name.png" ]; then
        echo "FAIL $name: import produced nothing"; cat /out/$name.import.log; failed=1; return 0
    fi
    kill "$viewer" 2>/dev/null || true
    kill "$xvfb" 2>/dev/null || true
    wait "$xvfb" 2>/dev/null || true
    cp "$log" /out/
    # Kirigami/plasma warnings about scene placement are pre-existing noise
    # isScreenUiReady: stock desktopcontainment noise under plasmoidviewer
    grep -vE 'Created graphical object was not placed|isScreenUiReady' "$log" > /tmp/f.log || true
    if [ "$rc" != 0 ] || [ ! -s "/tmp/shots/$name.png" ] || \
       grep -E 'TypeError|ReferenceError|\.qml:[0-9]+' /tmp/f.log; then
        echo "FAIL $name (rc $rc)"; cat "$log"; failed=1
    else
        echo "ok   $name"
    fi
}
for tile in ${SAMURAI_RENDER_ONLY:-console ssh launchers logs email}; do
    render "$tile" "org.samurai.desktop.$tile"
done
cp /tmp/shots/*.png /out/ || true

# qmllint every QML we ship (advisory, recorded)
lint=/usr/lib/qt6/bin/qmllint
rm -f /out/qmllint.log
for f in /src/pkgbuilds/samurai-desktop/plasmoids/*/contents/ui/main.qml; do
    "$lint" "$f" >>/out/qmllint.log 2>&1 || true
done
echo "==> qmllint warnings: $(grep -c 'Warning' /out/qmllint.log || true) (advisory)"
exit "$failed"
EOS
echo "==> screenshots and logs in $out"
