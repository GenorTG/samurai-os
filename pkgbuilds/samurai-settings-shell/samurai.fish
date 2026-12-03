# Samurai OS shell defaults for fish (spec 10). Override in ~/.config/fish/.
if not contains -- $HOME/.local/bin $PATH
    set -gx PATH $HOME/.local/bin $PATH
end
if status is-interactive
    if command -q eza
        alias ls 'eza --group-directories-first'
        alias ll 'eza -l --group-directories-first --git'
        alias la 'eza -la --group-directories-first --git'
    end
    if not set -q STARSHIP_CONFIG; and not test -e "$HOME/.config/starship.toml"
        set -gx STARSHIP_CONFIG /usr/share/samurai/shell/starship.toml
    end
    if command -q starship; and test "$TERM" != linux
        starship init fish | source
    end
    if command -q zoxide
        zoxide init fish | source
    end
    if command -q fzf
        fzf --fish | source
    end
end
