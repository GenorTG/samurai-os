#!/bin/sh
# State files for the desktop.
#
# The dashboard writes its layout and a live status snapshot, and the SSH manager keeps
# its connections. Doing that from QML means passing JSON through the Plasma executable
# engine, which re-parses the command line -- so any clever quoting inside a `sh -c`
# string is one backslash away from silently doing nothing. Here the JSON is simply an
# argument: no nested quotes, no redirection in the caller.
#
#   state.sh write <path> <json>    create the parent directory and replace the file
#   state.sh commit <path> <slot>   write <path> from a staged file (fixed command name)
#   state.sh append <path> <json>   add the JSON as one line (a queue several writers share)
#   state.sh read  <path>           print the file (empty when missing)
#   state.sh path  <name>           print the default path for a named state file
#
# <path> may start with ~/ and is expanded here.

expand() {
    case "$1" in
    "~" | "~/"*) printf '%s%s\n' "$HOME" "${1#\~}" ;;
    *) printf '%s\n' "$1" ;;
    esac
}

case "${1:-}" in
write)
    [ $# -ge 3 ] || exit 2
    target=$(expand "$2")
    mkdir -p "$(dirname "$target")" || exit 1
    # write beside the target and rename, so a reader never sees half a file
    tmp="$target.tmp.$$"
    # "@now@" (ms) and @iso@ are filled in here: a time in the caller's command would give
    # Plasma a new source name on every write (code/tag.js)
    printf '%s' "$3" | sed -e "s/\"@now@\"/$(date +%s%3N)/g" -e "s/@iso@/$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)/g" > "$tmp" || { rm -f "$tmp"; exit 1; }
    mv "$tmp" "$target"
    ;;
commit)
    # <path> <slot>: the QML staged the JSON in $XDG_RUNTIME_DIR/samurai-desktop/stage-<slot>.json
    # (code/tag.js stage()); this turns it into the real file, so the command name stays fixed
    [ $# -ge 3 ] || exit 2
    case $3 in *[!A-Za-z0-9_]* | "") exit 2 ;; esac
    stage="${XDG_RUNTIME_DIR:-/nonexistent}/samurai-desktop/stage-$3.json"
    [ -f "$stage" ] && [ ! -L "$stage" ] || exit 1
    json=$(cat "$stage") || exit 1
    exec sh "$0" write "$2" "$json"
    ;;
append)
    # one line per call, O_APPEND: concurrent writers never overwrite each other (request queue)
    [ $# -ge 3 ] || exit 2
    target=$(expand "$2")
    mkdir -p "$(dirname "$target")" || exit 1
    printf '%s\n' "$3" | tr -d '\n' | sed -e "s/\"@now@\"/$(date +%s%3N)/g" -e "s/@iso@/$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)/g" > "$target.line.$$" || { rm -f "$target.line.$$"; exit 1; }
    printf '\n' >> "$target.line.$$"
    cat "$target.line.$$" >> "$target"
    rm -f "$target.line.$$"
    ;;
read)
    [ $# -ge 2 ] || exit 2
    target=$(expand "$2")
    [ -r "$target" ] && cat "$target"
    ;;
path)
    case "${2:-}" in
    status) echo "$HOME/.cache/samurai-desktop/status.json" ;;
    layout) echo "$HOME/.config/samurai/dashboard.json" ;;
    connections) echo "$HOME/.config/samurai/connections.json" ;;
    *) exit 2 ;;
    esac
    ;;
*)
    echo "usage: state.sh write <path> <json> | read <path> | path <name>" >&2
    exit 2
    ;;
esac
