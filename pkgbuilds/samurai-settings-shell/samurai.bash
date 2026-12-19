# Samurai OS interactive bash defaults (spec 10), sourced from /etc/bash.bashrc
[[ $- == *i* ]] || return 0
[ -r /etc/profile.d/samurai-path.sh ] && . /etc/profile.d/samurai-path.sh
if command -v eza >/dev/null 2>&1; then
    # `ls` itself stays the user's: Arch's default ~/.bashrc aliases it after us
    alias ll='eza -l --group-directories-first --git'
    alias la='eza -la --group-directories-first --git'
fi
# our prompt, in the colours of the desktop's theme (an inherited value of ours is re-picked)
case "${STARSHIP_CONFIG:-}" in
"" | /usr/share/samurai/shell/*)
    if [ ! -e "$HOME/.config/starship.toml" ]; then
        export STARSHIP_CONFIG=/usr/share/samurai/shell/starship.toml
        if grep -qsE '^ColorScheme=(SamuraiLight|BreezeLight)$' "$HOME/.config/kdeglobals"; then
            export STARSHIP_CONFIG=/usr/share/samurai/shell/starship-light.toml
        fi
    fi
    ;;
esac
# the greeting once per terminal: shells started from this one stay quiet
if [ -z "${SAMURAI_GREETED:-}" ] && [ -t 1 ] && [ "${TERM:-}" != linux ] &&
    [ ! -e "$HOME/.config/samurai/no-greeting" ] && command -v samurai-greet >/dev/null 2>&1; then
    export SAMURAI_GREETED=1
    samurai-greet
fi
if command -v starship >/dev/null 2>&1 && [ "${TERM:-}" != linux ]; then
    eval "$(starship init bash)"
fi
if command -v zoxide >/dev/null 2>&1; then eval "$(zoxide init bash)"; fi
if command -v fzf >/dev/null 2>&1; then eval "$(fzf --bash)"; fi
for _samurai_snippet in /usr/share/samurai/shell/bash.d/*.sh; do
    [ -r "$_samurai_snippet" ] && . "$_samurai_snippet"
done
unset _samurai_snippet
