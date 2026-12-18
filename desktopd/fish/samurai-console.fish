# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Samurai console tabs: recording (Record button / samurai rec) and the current directory.
# Active only inside a desktop console tab (console.sh exports SAMURAI_TAB; fish history stays the
# user's own, shared by every tab -- it used to be fish_history=samurai_<tab>, which hid a migrated
# profile's history and suggestions in the console).
set -q SAMURAI_TAB; and string match -qr '^[A-Za-z0-9]+$' -- "$SAMURAI_TAB"; or return

set -g __samurai_tab $SAMURAI_TAB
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

# the directory for tmux (pane_path) and terminals that read OSC 7; fish 4 sends the OSC 133
# prompt marks itself
function __samurai_osc7 --on-event fish_prompt
    # mouse reporting off at every prompt: a program that turned it on and died, or an ssh
    # session that dropped, leaves it on and every wheel turn or pointer move is typed here
    printf '\e[?1000l\e[?1002l\e[?1003l\e[?1005l\e[?1006l\e[?1015l'
    printf '\e]7;file://%s%s\a' (prompt_hostname) (string escape --style=url -- $PWD | string replace -a '%2F' /)
end
