/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

SGR -> rich text.

tmux hands back the finished screen grid, so the only escape sequences left to honour are
the Select Graphic Rendition ones (colours, bold, underline, inverse). Cursor movement,
scrolling and erase are already applied by tmux, which is the whole reason the pane uses
tmux instead of emulating a terminal in JavaScript.
*/
.pragma library

// xterm's first sixteen colours, which is what fish and most prompts use.
var BASE = [
    "#1b1d24", "#e05561", "#8cc265", "#d18f52", "#4aa5f0", "#c162de", "#42b3c2", "#d0d0d0",
    "#6b6f7d", "#ff616e", "#a5e075", "#f0a45d", "#4dc4ff", "#de73ff", "#4cd1e0", "#ffffff"
]

var CUBE = [0, 95, 135, 175, 215, 255]

// 16 + 216 cube + 24 greys, built once.
var PALETTE = (function () {
    var p = BASE.slice()
    for (var r = 0; r < 6; r++)
        for (var g = 0; g < 6; g++)
            for (var b = 0; b < 6; b++)
                p.push("rgb(" + CUBE[r] + "," + CUBE[g] + "," + CUBE[b] + ")")
    for (var i = 0; i < 24; i++) {
        var v = 8 + i * 10
        p.push("rgb(" + v + "," + v + "," + v + ")")
    }
    return p
})()

function escapeHtml(s) {
    return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
}

function colour(index) {
    if (index < 0)
        return ""
    if (index < 256)
        return PALETTE[index]
    return ""
}

function toHtml(text, defaultFg, defaultBg) {
    var out = []
    var fg = -1, bg = -1
    var bold = false, dim = false, italic = false, underline = false, inverse = false
    var run = ""

    function flush() {
        if (run === "")
            return
        var colourCss = fg >= 0 ? colour(fg) : defaultFg
        var backgroundCss = bg >= 0 ? colour(bg) : ""
        if (inverse) {
            var swap = colourCss
            colourCss = backgroundCss || defaultBg
            backgroundCss = swap || defaultFg
        }
        var style = ""
        if (colourCss)
            style += "color:" + colourCss + ";"
        if (backgroundCss)
            style += "background-color:" + backgroundCss + ";"
        if (bold)
            style += "font-weight:600;"
        if (dim)
            style += "opacity:0.62;"
        if (italic)
            style += "font-style:italic;"
        if (underline)
            style += "text-decoration:underline;"
        var body = escapeHtml(run).replace(/ /g, "&nbsp;").replace(/\n/g, "<br/>")
        out.push(style === "" ? body : '<span style="' + style + '">' + body + "</span>")
        run = ""
    }

    function applySgr(params) {
        if (params === "") {
            fg = -1; bg = -1; bold = false; dim = false
            italic = false; underline = false; inverse = false
            return
        }
        var parts = params.split(";")
        for (var i = 0; i < parts.length; i++) {
            var code = parseInt(parts[i] === "" ? "0" : parts[i], 10)
            if (isNaN(code))
                continue
            if (code === 0) {
                fg = -1; bg = -1; bold = false; dim = false
                italic = false; underline = false; inverse = false
            } else if (code === 1) {
                bold = true
            } else if (code === 2) {
                dim = true
            } else if (code === 3) {
                italic = true
            } else if (code === 4) {
                underline = true
            } else if (code === 7) {
                inverse = true
            } else if (code === 22) {
                bold = false; dim = false
            } else if (code === 23) {
                italic = false
            } else if (code === 24) {
                underline = false
            } else if (code === 27) {
                inverse = false
            } else if (code >= 30 && code <= 37) {
                fg = code - 30
            } else if (code === 39) {
                fg = -1
            } else if (code >= 40 && code <= 47) {
                bg = code - 40
            } else if (code === 49) {
                bg = -1
            } else if (code >= 90 && code <= 97) {
                fg = code - 90 + 8
            } else if (code >= 100 && code <= 107) {
                bg = code - 100 + 8
            } else if (code === 38 || code === 48) {
                // 38;5;n  or  38;2;r;g;b
                var mode = parseInt(parts[i + 1], 10)
                if (mode === 5) {
                    var idx = parseInt(parts[i + 2], 10)
                    if (code === 38) fg = idx; else bg = idx
                    i += 2
                } else if (mode === 2) {
                    var r = parseInt(parts[i + 2], 10)
                    var g = parseInt(parts[i + 3], 10)
                    var b = parseInt(parts[i + 4], 10)
                    // truecolor: park the literal colour in a new palette slot so it
                    // travels through the same index-based path as everything else
                    PALETTE.push("rgb(" + r + "," + g + "," + b + ")")
                    if (code === 38) fg = PALETTE.length - 1
                    else bg = PALETTE.length - 1
                    i += 4
                }
            }
        }
    }

    var i = 0
    while (i < text.length) {
        var ch = text[i]
        if (ch === "\u001b" && text[i + 1] === "[") {
            var m = /^\u001b\[([0-9;]*)m/.exec(text.substr(i))
            if (m) {
                flush()
                applySgr(m[1])
                i += m[0].length
                continue
            }
            var other = /^\u001b\[[0-9;?]*[A-Za-z]/.exec(text.substr(i))
            if (other) { i += other[0].length; continue }
        }
        if (ch === "\u001b") {
            // OSC / other escapes: drop up to the terminator
            var osc = /^\u001b\][^\u0007\u001b]*(\u0007|\u001b\\)/.exec(text.substr(i))
            if (osc) { i += osc[0].length; continue }
            i += 1
            continue
        }
        run += ch
        i++
    }
    flush()
    return out.join("")
}
