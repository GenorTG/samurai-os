#!/bin/sh
# pacman is the only installer (ADR-0002): with APPIMAGE unset the app's own updater is inactive
unset APPIMAGE
exec /usr/lib/caprine/caprine "$@"
