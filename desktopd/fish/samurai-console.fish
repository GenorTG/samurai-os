# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Samurai console tabs: recording (Record button / samurai rec) and the current directory.
# Active only inside a desktop console tab (fish_history=samurai_<tab>).
string match -qr '^samurai_[A-Za-z0-9]+$' -- "$fish_history"; or return

set -g __samurai_tab (string replace -r '^samurai_' '' -- $fish_history)
set -g __samurai_state (set -q XDG_STATE_HOME; and echo $XDG_STATE_HOME; or echo $HOME/.local/state)/samurai/console

function __samurai_json
    # backslash first, then quotes, tabs and newlines: enough for a JSON string
    set -l t (string join \n -- $argv | string replace -a '\\' '\\\\' | string replace -a '"' '\\"' | string replace -a \t '\\t' | string join '\\n')
    printf '"%s"' "$t"
end

function __samurai_rec --on-event fish_postexec
    set -l st $status
    test -e $__samurai_state/$__samurai_tab.recording; or return
    # a leading space keeps a command private (fish does not save it to history either)
    string match -qr '^\s' -- "$argv[1]"; and return
    string length -q -- "$argv[1]"; or return
    printf '{"cmd":%s,"cwd":%s,"status":%d}\n' (__samurai_json $argv[1]) (__samurai_json $PWD) $st >> $__samurai_state/$__samurai_tab.rec
end
