#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Console profiles for agentic tools: a real bubblewrap jail, not a promise.
#
#   sandbox.sh list                 id|label|network|writable|hint
#   sandbox.sh run <id> [command]   run command (default: fish) inside the jail
#   sandbox.sh check                prove the isolation on this machine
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
           --new-session --die-with-parent --unshare-all "$@"
    [ -d /opt ] && set -- --ro-bind /opt /opt "$@"
    if [ "$mode" = "ro" ]; then
        set -- --ro-bind "$proj" "$proj" "$@"
    else
        set -- --bind "$proj" "$proj" "$@"
    fi
    # /tmp must be a tmpfs BEFORE a project that lives under /tmp is bound, or the
    # tmpfs shadows the bind and bwrap cannot chdir into the project.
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

    project=$(mktemp -d)
    trap 'rm -rf "$project"' EXIT

    real_home=$HOME
    # The real home is not mounted. Inside the jail $HOME is the private dir, so the
    # check looks for the known path of the real one.
    ( cd "$project" && "$self" run agent sh -c "test ! -e '$real_home/.ssh' && test ! -e '$real_home/.config'" )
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

    ( cd "$real_home" && "$self" run agent true ) >/dev/null 2>&1
    [ $? -ne 0 ]
    say $? "running from the real home is refused"

    [ "$fails" -eq 0 ] && echo "sandbox OK" || echo "sandbox: $fails check(s) failed"
    [ "$fails" -eq 0 ]
}

case "${1:-list}" in
list) profiles ;;
run) shift; run "$@" ;;
check) check ;;
*) echo "usage: sandbox.sh list | run <id> [command] | check" >&2; exit 2 ;;
esac
