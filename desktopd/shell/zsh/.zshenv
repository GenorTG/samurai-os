# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Samurai console tabs, zsh: console.sh points ZDOTDIR here; the user's own files still load.
__samurai_zdotdir=${SAMURAI_USER_ZDOTDIR:-$HOME}
[[ -r $__samurai_zdotdir/.zshenv ]] && ZDOTDIR=$__samurai_zdotdir source $__samurai_zdotdir/.zshenv
