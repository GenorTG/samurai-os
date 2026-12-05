#!/usr/bin/env bash
# Enable remote control of this machine for support and testing.
#
# Two ways in, and the second is the one that lets a helper *type*:
#
#   1. krfb      KDE's VNC server -- a picture and a pointer over the network.
#   2. ydotool   reads commands from a socket and injects real mouse/keyboard events
#                through /dev/uinput. No portal prompt, no screen sharing session:
#                it is the only way to drive a Plasma Wayland desktop from ssh.
#
# Both are user-level: ydotoold runs as a systemd **user** service, so it lives and dies
# with the session and needs no system daemon.
#
# Usage: sudo scripts/enable-input-control.sh [--vnc] [--ydotool]
#        (run without arguments to get both)
#
# After it runs:
#   systemctl --user status ydotoold
#   ydotool mousemove --absolute -x 960 -y 540
#   ydotool click 0x40
#   ydotool type "echo hello"
set -euo pipefail

want_vnc=0
want_ydotool=0
[ $# -eq 0 ] && { want_vnc=1; want_ydotool=1; }
for arg in "$@"; do
    case "$arg" in
    --vnc) want_vnc=1 ;;
    --ydotool) want_ydotool=1 ;;
    *) echo "usage: $0 [--vnc] [--ydotool]" >&2; exit 2 ;;
    esac
done

[ "$(id -u)" -eq 0 ] || { echo "run me with sudo: it installs packages" >&2; exit 1; }

target_user="${SUDO_USER:-}"
[ -n "$target_user" ] || { echo "run me with sudo from the desktop user's shell" >&2; exit 1; }
target_home="$(getent passwd "$target_user" | cut -d: -f6)"

packages=()
[ "$want_vnc" -eq 1 ] && packages+=(krfb)
[ "$want_ydotool" -eq 1 ] && packages+=(ydotool)

if [ ${#packages[@]} -gt 0 ]; then
    echo "installing: ${packages[*]}"
    pacman -S --needed --noconfirm "${packages[@]}"
fi

if [ "$want_ydotool" -eq 1 ]; then
    # ydotoold owns /dev/uinput; the unit talks to it through a socket in the runtime dir
    install -d -o "$target_user" -m 700 "$target_home/.config/systemd/user"
    cat > "$target_home/.config/systemd/user/ydotoold.service" <<'UNIT'
[Unit]
Description=ydotoold — virtual input device for remote control
Documentation=man:ydotoold(1)

[Service]
Type=simple
ExecStart=/usr/bin/ydotoold --socket-path=%t/.ydotool_socket --socket-perm=0600
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
UNIT
    chown "$target_user:" "$target_home/.config/systemd/user/ydotoold.service"
    chmod 644 "$target_home/.config/systemd/user/ydotoold.service"

    # a udev rule so the service can open uinput without running as root
    cat > /etc/udev/rules.d/60-ydotool.rules <<RULE
KERNEL=="uinput", GROUP="input", MODE="0660", OPTIONS+="static_node=uinput"
RULE
    udevadm control --reload-rules && udevadm trigger --subsystem-match=misc || true

    runuser -u "$target_user" -- systemctl --user daemon-reload || true
    runuser -u "$target_user" -- systemctl --user enable --now ydotoold.service || true
    echo "ydotoold: $(runuser -u "$target_user" -- systemctl --user is-active ydotoold.service || true)"
fi

if [ "$want_vnc" -eq 1 ]; then
    echo
    echo "krfb is installed. Start it in the session with:"
    echo "    runuser -u $target_user -- env XDG_RUNTIME_DIR=/run/user/$(id -u "$target_user") krfb --nodialog"
    echo "Note: on Wayland, krfb asks the desktop for screen sharing permission once;"
    echo "      accept it on the machine itself. For hands-off control use ydotool."
fi
