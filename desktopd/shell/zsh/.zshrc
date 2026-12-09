# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Samurai console tabs, zsh: the user's .zshrc, then recording (Record button / samurai rec),
# the current directory (OSC 7) and prompt marks (OSC 133), as samurai-console.fish does.
ZDOTDIR=${SAMURAI_USER_ZDOTDIR:-$HOME}
unset SAMURAI_USER_ZDOTDIR
[[ -r $ZDOTDIR/.zshrc ]] && source $ZDOTDIR/.zshrc
[[ $SAMURAI_TAB =~ '^[A-Za-z0-9]+$' ]] || return 0
typeset -g __samurai_state=${XDG_STATE_HOME:-$HOME/.local/state}/samurai/console
typeset -g __samurai_cmd=""
setopt HIST_IGNORE_SPACE

__samurai_json() {
    local s=$1 out="" c
    s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\t'/\\t}; s=${s//$'\n'/\\n}; s=${s//$'\r'/\\r}
    for c in ${(s::)s}; do
        [[ $c == [[:cntrl:]] ]] && c=$(printf '\\u%04x' "'$c")
        out+=$c
    done
    printf '"%s"' "$out"
}
__samurai_preexec() {
    # a leading space keeps a command private
    [[ $1 == [[:space:]]* ]] && __samurai_cmd="" || __samurai_cmd=$1
    printf '\033]133;C\007'
}
__samurai_precmd() {
    local st=$?
    # mouse reporting off at every prompt (left on by a program that died or a dropped ssh)
    printf '\033[?1000l\033[?1002l\033[?1003l\033[?1005l\033[?1006l\033[?1015l'
    printf '\033]133;D;%s\007' $st
    printf '\033]7;file://%s%s\007' ${HOST:-localhost} $PWD
    if [[ -n $__samurai_cmd && -e $__samurai_state/$SAMURAI_TAB.recording ]]; then
        printf '{"cmd":%s,"cwd":%s,"status":%d}\n' "$(__samurai_json $__samurai_cmd)" \
            "$(__samurai_json $PWD)" $st >>$__samurai_state/$SAMURAI_TAB.rec
    fi
    __samurai_cmd=""
    printf '\033]133;A\007'
}
autoload -Uz add-zsh-hook
add-zsh-hook preexec __samurai_preexec
add-zsh-hook precmd __samurai_precmd
