# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Run on a REMOTE machine (piped through ssh by the console's "Remote folder" menu, opt-in):
#   sh -s -- install | remove | status
# Adds or removes a few lines that make the remote interactive shell report its directory
# with OSC 7, so a Samurai console tab can reconnect into the same folder. Nothing else.
set -eu
begin='# >>> samurai-osc7 (Samurai console: report the folder; remove with the console menu) >>>'
end='# <<< samurai-osc7 <<<'
fish_file=${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/samurai-osc7.fish

strip() {  # file: drop our block
    [ -f "$1" ] || return 0
    grep -qF "$begin" "$1" || return 0
    tmp="$1.samurai.$$"
    awk -v b="$begin" -v e="$end" '$0 == b {skip=1; next} $0 == e {skip=0; next} !skip' "$1" > "$tmp"
    cat "$tmp" > "$1"; rm -f "$tmp"
}

case ${1:-status} in
install)
    done=""
    if command -v bash >/dev/null 2>&1; then
        strip "$HOME/.bashrc"
        cat >> "$HOME/.bashrc" <<EOF
$begin
__samurai_osc7() { printf '\033]7;file://%s%s\007' "\${HOSTNAME:-\$(hostname)}" "\$PWD"; }
case \$- in *i*)
    if [[ "\$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then PROMPT_COMMAND=(__samurai_osc7 "\${PROMPT_COMMAND[@]}")
    else PROMPT_COMMAND="__samurai_osc7\${PROMPT_COMMAND:+; \$PROMPT_COMMAND}"; fi ;;
esac
$end
EOF
        done="$done bash"
    fi
    if command -v zsh >/dev/null 2>&1; then
        strip "$HOME/.zshrc"
        cat >> "$HOME/.zshrc" <<EOF
$begin
__samurai_osc7() { printf '\033]7;file://%s%s\007' "\${HOST}" "\$PWD"; }
autoload -Uz add-zsh-hook && add-zsh-hook precmd __samurai_osc7
$end
EOF
        done="$done zsh"
    fi
    if command -v fish >/dev/null 2>&1; then
        mkdir -p "${fish_file%/*}"
        cat > "$fish_file" <<EOF
$begin
function __samurai_osc7 --on-event fish_prompt
    printf '\e]7;file://%s%s\a' (prompt_hostname) "\$PWD"
end
$end
EOF
        done="$done fish"
    fi
    echo "installed for:${done:- no supported shell}" ;;
remove)
    strip "$HOME/.bashrc"; strip "$HOME/.zshrc"; rm -f "$fish_file"
    echo "removed" ;;
status)
    if grep -qsF "$begin" "$HOME/.bashrc" "$HOME/.zshrc" "$fish_file"; then echo installed; else echo "not installed"; fi ;;
*) echo "usage: install | remove | status" >&2; exit 2 ;;
esac
