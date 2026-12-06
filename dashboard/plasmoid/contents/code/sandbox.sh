#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Console profiles for agentic tools: a real bubblewrap jail, not a promise.
#
#   sandbox.sh list                 id|label|network|writable|hint
#   sandbox.sh run <id> [command]   run command (default: fish) inside the jail
#   sandbox.sh check                prove the isolation on this machine
#   sandbox.sh open <id> [command]  ask which project folder, then run there (desktop use)
#
# What the jail does NOT mount is the point: your real home (so no ~/.ssh, no
# ~/.config, no browser profile, no wallet), the session bus, other users' homes,
# /var and the docker socket. The agent gets a private home under
# ~/.local/share/samurai/sandbox/<id>/home and only the project directory you ran
# it from. Network is off in the offline profile; the online profiles keep DNS and
# a loopback-only view otherwise.
set -u

data="${XDG_DATA_HOME:-$HOME/.local/share}/samurai/sandbox"
self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

profiles() {
    cat <<'EOF'
agent|Agent sandbox|yes|rw|Network on, private home, only this project writable
offline|Agent sandbox, no network|no|rw|Same jail with no network at all
review|Review only|yes|ro|Project is read-only; good for reading unfamiliar code
EOF
}

known() {
    profiles | cut -d'|' -f1 | grep -qx "$1"
}

network_of() {
    profiles | awk -F'|' -v id="$1" '$1 == id { print $3 }'
}

writable_of() {
    profiles | awk -F'|' -v id="$1" '$1 == id { print $4 }'
}

jail() {
    id=$1
    shift
    known "$id" || { echo "sandbox: unknown profile '$id'" >&2; exit 2; }
    command -v bwrap >/dev/null 2>&1 || { echo "sandbox: bubblewrap (bwrap) is not installed" >&2; exit 3; }

    proj=$(pwd -P)
    # Binding the project directory is what makes the jail useful -- but if that
    # directory is (or contains) the real home, the whole home would be mounted and the
    # promise above becomes false. Refuse instead of silently widening the jail.
    case "$HOME" in
    "$proj"|"$proj"/*)
        echo "sandbox: refusing: $proj is your home or above it; run this from a project directory" >&2
        exit 4
        ;;
    esac
    home_dir="$data/$id/home"
    mkdir -p "$home_dir" || exit 1
    chmod 0700 "$home_dir"

    net=$(network_of "$id")
    mode=$(writable_of "$id")

    # "$@" is the command to run. Every flag is PREPENDED so the command stays last;
    # appending after building the flags would have to re-quote the whole command.
    set -- --chdir "$proj" "$@"
    # The project is bound AFTER the private home (flags are prepended, so this one,
    # added first, lands last). Bound before it, the home mount hid every project under
    # $HOME and bwrap could not chdir into it; the check only used /tmp (QA 2026-12-06).
    if [ "$mode" = "ro" ]; then
        set -- --ro-bind "$proj" "$proj" "$@"
    else
        set -- --bind "$proj" "$proj" "$@"
    fi
    # --share-net must come AFTER --unshare-all: bwrap applies options in order, and
    # prepending means the one added later ends up earlier in the argv.
    [ "$net" = "no" ] || set -- --share-net "$@"
    set -- --clearenv \
           --setenv TMPDIR /tmp \
           --setenv PATH "/usr/local/bin:/usr/bin" \
           --setenv LANG "${LANG:-C.UTF-8}" \
           --setenv TERM "${TERM:-xterm-256color}" \
           --setenv LOGNAME "$(id -un)" \
           --setenv USER "$(id -un)" \
           --setenv HOME "$HOME" \
           --bind "$home_dir" "$HOME" \
           --symlink usr/sbin /sbin --symlink usr/lib64 /lib64 \
           --symlink usr/lib /lib --symlink usr/bin /bin \
           --ro-bind /etc /etc --ro-bind /usr /usr \
           --dev /dev --proc /proc \
           --die-with-parent --unshare-all "$@"
    # --new-session stops a jailed program from pushing keystrokes into the outer
    # terminal (TIOCSTI) -- but it also drops the controlling terminal, so no interactive
    # shell can run (fish: "No TTY for interactive shell"), which made every sandbox
    # console tab die. Kernels with dev.tty.legacy_tiocsti=0 refuse TIOCSTI outright, so
    # the flag is only added where the kernel still allows the injection.
    if [ "$(cat /proc/sys/dev/tty/legacy_tiocsti 2>/dev/null)" != "0" ]; then
        set -- --new-session "$@"
    fi
    [ -d /opt ] && set -- --ro-bind /opt /opt "$@"
    # /tmp is a tmpfs mounted first (prepended last), so a project under /tmp, bound
    # later, still shows through.
    set -- --tmpfs /tmp "$@"
    set -- bwrap "$@"
    exec "$@"
}

run() {
    id=${1:-}
    [ -n "$id" ] || { echo "usage: sandbox.sh run <id> [command]" >&2; exit 2; }
    shift
    if [ $# -eq 0 ]; then
        set -- "${SHELL:-fish}"
    fi
    jail "$id" "$@"
}

check() {
    fails=0
    say() {
        if [ "$1" -eq 0 ]; then
            printf 'PASS %s\n' "$2"
        else
            printf 'FAIL %s\n' "$2"
            fails=$((fails + 1))
        fi
    }

    # a project under $HOME, where real projects live (one under /tmp hid the bind-order
    # bug that made every home project fail to open)
    mkdir -p "$HOME/.cache/samurai"
    project=$(mktemp -d "$HOME/.cache/samurai/sandbox-check.XXXXXX")
    trap 'rm -rf "$project"' EXIT

    real_home=$HOME
    # The real home is not mounted. Inside the jail $HOME is the private dir, which can
    # legitimately grow its own .config (fish creates one), so the proof is a canary file
    # planted in the real home just for this check: it must not be visible inside.
    canary="$real_home/.samurai-sandbox-canary-$$"
    : > "$canary"
    ( cd "$project" && "$self" run agent sh -c "test ! -e '$canary'" )
    rc=$?
    rm -f "$canary"
    [ $rc -eq 0 ]
    say $? "the real home (and ~/.ssh, ~/.config) is not visible"

    ( cd "$project" && "$self" run agent sh -c "test -d /usr && test -r /etc/hostname" )
    say $? "system files are readable"

    ( cd "$project" && "$self" run agent sh -c "test -w '$project'" )
    say $? "the project directory is writable"

    ( cd "$project" && timeout 8 "$self" run agent sh -c "curl -fsS -o /dev/null https://archlinux.org" >/dev/null 2>&1 )
    say $? "network works in the agent profile"

    ( cd "$project" && timeout 8 "$self" run offline sh -c "curl -fsS -o /dev/null --max-time 4 https://archlinux.org" >/dev/null 2>&1 )
    [ $? -ne 0 ]
    say $? "network is blocked in the offline profile"

    ( cd "$project" && "$self" run review sh -c "test ! -w '$project'" )
    say $? "the review profile makes the project read-only"

    # The console tab is a terminal: a jailed shell must get a working tty, or every
    # sandbox tab dies at once (it did, through --new-session, until 2026-12-06).
    if command -v script >/dev/null 2>&1; then
        ( cd "$project" && script -qec "'$self' run agent sh -c 'test -t 0 && tty >/dev/null'" /dev/null ) >/dev/null 2>&1
        say $? "an interactive terminal works inside the jail"
    fi

    ( cd "$real_home" && "$self" run agent true ) >/dev/null 2>&1
    [ $? -ne 0 ]
    say $? "running from the real home is refused"

    [ "$fails" -eq 0 ] && echo "sandbox OK" || echo "sandbox: $fails check(s) failed"
    [ "$fails" -eq 0 ]
}

# Desktop entry point. The desktop starts consoles in ~, where `run` (correctly) refuses;
# the console then fell through to a plain, unsandboxed shell in a tab still labelled
# "Agent sandbox". `open` asks for the project folder first, and if the jail cannot start
# it says so and stays dead: it never hands out an unjailed shell.
open_in_project() {
    id=${1:-}; shift
    conf=${XDG_CONFIG_HOME:-$HOME/.config}/samurai/sandbox-last-project
    start=$(cat "$conf" 2>/dev/null)
    [ -d "$start" ] || start=$HOME/projects
    [ -d "$start" ] || start=$HOME
    dir=""
    if command -v kdialog >/dev/null 2>&1; then
        dir=$(kdialog --title "Sandbox: which project?" --getexistingdirectory "$start" 2>/dev/null)
    fi
    if [ -z "$dir" ]; then
        printf '\033[1;33msandbox:\033[0m no project folder chosen, nothing started.\r\n'
        printf 'Close this tab, or open the sandbox again and pick a folder.\r\n'
        while :; do sleep 3600; done
    fi
    mkdir -p "$(dirname "$conf")" && printf '%s\n' "$dir" > "$conf"
    cd "$dir" || exit 1
    printf '\033[1;32msandbox:\033[0m %s in %s\r\n' "$id" "$dir"
    "$self" run "$id" "$@"
    rc=$?
    if [ $rc -ne 0 ]; then
        printf '\033[1;31msandbox: the jail did not start (exit %s); no shell is given outside it.\033[0m\r\n' "$rc"
    else
        printf '\033[2msandbox session ended.\033[0m\r\n'
    fi
    while :; do sleep 3600; done
}

case "${1:-list}" in
list) profiles ;;
run) shift; run "$@" ;;
open) shift; open_in_project "$@" ;;
check) check ;;
*) echo "usage: sandbox.sh list | run <id> [command] | check" >&2; exit 2 ;;
esac
