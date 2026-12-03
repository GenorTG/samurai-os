#!/usr/bin/env bash
# Run the package mirror on this host: sync from GitHub every 30 minutes (systemd user timer)
# and serve it with a read-only nginx container on the docker bridge only (a reverse proxy adds
# TLS). Re-running is safe. Guide: docs/MIRRORS-AND-PUBLISHING.md.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
web="${SAMURAI_MIRROR_ROOT:-$HOME/samurai-mirror}"
bind="${SAMURAI_MIRROR_BIND:-172.17.0.1:8945}"
mkdir -p "$web/www" "$web/bin" "$HOME/.config/systemd/user"
# copies, so a half-edited checkout never changes the running service
install -m 755 "$repo/ci/mirror/sync.py" "$web/bin/sync.py"
install -m 644 "$repo/ci/mirror/nginx.conf" "$web/bin/nginx.conf"
install -m 644 "$repo/pkgbuilds/samurai-keyring/build-key.txt" "$web/bin/build-key.txt"
cat > "$HOME/.config/systemd/user/samurai-mirror.service" <<UNIT
[Unit]
Description=Sync the Samurai OS package mirror from GitHub
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 -I $web/bin/sync.py $web/www --keyring $web/bin/build-key.txt
TimeoutStartSec=30min
UNIT
cat > "$HOME/.config/systemd/user/samurai-mirror.timer" <<UNIT
[Unit]
Description=Sync the Samurai OS package mirror every 30 minutes
[Timer]
OnBootSec=2min
OnUnitActiveSec=30min
[Install]
WantedBy=timers.target
UNIT
systemctl --user daemon-reload
systemctl --user start samurai-mirror.service
systemctl --user enable --now samurai-mirror.timer
docker rm -f samurai-mirror >/dev/null 2>&1 || true
docker run -d --name samurai-mirror --restart unless-stopped -p "$bind":8080 \
    --read-only --tmpfs /tmp --tmpfs /var/cache/nginx --tmpfs /var/run --cap-drop ALL \
    --security-opt no-new-privileges --user 101:101 \
    -v "$web/www":/srv:ro -v "$web/bin/nginx.conf":/etc/nginx/conf.d/default.conf:ro \
    nginxinc/nginx-unprivileged:alpine >/dev/null
echo "mirror serving $web/www on http://$bind/"
