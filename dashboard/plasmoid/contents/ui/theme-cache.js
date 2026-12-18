// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// One copy of the desktop theme for every DesktopPalette in the process. Each palette used to run
// its own `sh theme.sh` every 5 s (dozens of shell + awk processes per tick: every pane, button and
// dialog owns a palette). Now the first palette asks once, the rest read this cache, and ThemeWatch
// publishes again only when the colour scheme or ui.json really changes.
.pragma library

var values = null
var pending = false
var subs = []

function get() { return values }
// true for exactly one caller until a value is published (or release() after a failed spawn)
function claim() {
    if (values || pending) return false
    pending = true
    return true
}
function release() { pending = false }
function subscribe(fn) { subs.push(fn) }
function unsubscribe(fn) { subs = subs.filter(function (f) { return f !== fn }) }

function parse(stdout) {
    var out = {}
    var lines = (stdout || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
        var at = lines[i].indexOf("=")
        if (at < 1) continue
        out[lines[i].slice(0, at)] = lines[i].slice(at + 1).trim()
    }
    return out
}

function publish(v) {
    values = v
    pending = false
    subs.slice().forEach(function (f) { try { f(v) } catch (e) { } })
}
