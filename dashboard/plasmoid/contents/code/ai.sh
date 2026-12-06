#!/bin/sh
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# AI command-line tools that are actually installed on this machine. The desktop asks
# this script what to offer, so a tool installed later from the toolbox gets its own
# widget without waiting for a desktop release.
#
#   ai.sh list           id|Name|binary|version|state     (installed tools only)
#   ai.sh info <id>      Name|binary|version|state|hint
#
# Fields never contain a newline and any pipe inside a version string is flattened.
set -u

have() { command -v "$1" >/dev/null 2>&1; }

catalog() {
    cat <<'EOF'
claude-code|Claude Code|claude|Anthropic's terminal coding agent
codex|Codex|codex|OpenAI's terminal coding agent
gemini-cli|Gemini CLI|gemini|Google's terminal agent
copilot-cli|Copilot CLI|copilot|GitHub Copilot in the terminal
opencode|OpenCode|opencode|Provider-agnostic terminal agent
aider|Aider|aider|Pair programming in the terminal
cursor-cli|Cursor CLI|cursor-agent|Cursor's terminal agent
ollama|Ollama|ollama|Local models, answering on this machine
EOF
}

state_of() {
    case "$1" in
    ollama)
        if systemctl is-active --quiet ollama.service 2>/dev/null \
           || systemctl is-active --quiet samurai-ollama.service 2>/dev/null; then
            echo running
        else
            echo installed
        fi
        ;;
    *) echo installed ;;
    esac
}

version_of() {
    bin=$1
    out=""
    if have timeout; then
        out=$(timeout 3 "$bin" --version 2>/dev/null | head -1)
        [ -n "$out" ] || out=$(timeout 3 "$bin" version 2>/dev/null | head -1)
    else
        out=$("$bin" --version 2>/dev/null | head -1)
    fi
    # a version line is one short field: no pipes, no control characters
    printf '%s' "$out" | tr '|\n\r\t' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-64
}

list() {
    catalog | while IFS='|' read -r id name bin hint; do
        have "$bin" || continue
        printf '%s|%s|%s|%s|%s\n' "$id" "$name" "$bin" "$(version_of "$bin")" "$(state_of "$id")"
    done
}

info() {
    want=${1:-}
    catalog | while IFS='|' read -r id name bin hint; do
        [ "$id" = "$want" ] || continue
        if have "$bin"; then
            state=$(state_of "$id")
        else
            state="missing"
        fi
        printf '%s|%s|%s|%s|%s\n' "$name" "$bin" "$(version_of "$bin")" "$state" "$hint"
    done
}

case "${1:-list}" in
list) list ;;
info) [ $# -ge 2 ] || exit 2; info "$2" ;;
*)    exit 2 ;;
esac
