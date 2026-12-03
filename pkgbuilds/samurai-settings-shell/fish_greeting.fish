# Samurai OS greeting. Your own ~/.config/fish/functions/fish_greeting.fish replaces it.
function fish_greeting
    test "$TERM" != linux; or return
    test -e "$HOME/.config/samurai/no-greeting"; and return
    set -q SAMURAI_GREETED; and return
    set -gx SAMURAI_GREETED 1
    command -q samurai-greet; and samurai-greet
end
