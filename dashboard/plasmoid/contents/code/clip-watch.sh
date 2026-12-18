#!/bin/sh
# Copies every tmux paste buffer that appears to the desktop clipboard, the moment it appears.
# A program in a pane (Claude Code over ssh, vim, ...) copies with the OSC 52 escape; tmux turns it
# into a paste buffer and hands the escape to the client, which is the terminal widget, and the
# widget ignores it. A tmux control-mode client is told about every buffer change (event, no polling).
dir=$(dirname "$0")
t=tmux
sess=${1:-samurai-keeper}
sleep 2147483647 | "$t" -L samurai-desktop -C attach-session -t "$sess" -f read-only,ignore-size 2>/dev/null |
while IFS= read -r line; do
    case $line in
    "%paste-buffer-changed "*)
        name=${line#%paste-buffer-changed }
        "$t" -L samurai-desktop save-buffer -b "$name" - 2>/dev/null | sh "$dir/clip-copy.sh"
        ;;
    esac
done
