// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
.pragma library

// Pinned launchers of the taskbar. Pure helpers (tested with node); TasksModel does the rest.
// A pin is a launcher URL the task manager understands: "applications:<id>.desktop" or file:///...

// a desktop file path (start menu entry) -> launcher URL
function urlFromPath(path) {
    path = String(path || "")
    if (path === "") return ""
    if (/^(applications|file):/.test(path)) return path
    var m = path.match(/\/applications\/(?:.*\/)?([^\/]+\.desktop)$/)
    return m ? "applications:" + m[1] : "file://" + path
}

// What to pin for a window: the application itself, never what it has open. A window can report a
// file:// (a folder in Dolphin) or other URL as its launcher; its app id still names the program.
function appUrl(launcherUrl, appId) {
    var url = clean(launcherUrl)
    if (/^applications:/.test(url)) return url
    var id = String(appId || "").replace(/^.*\//, "")
    if (id === "") return url
    return "applications:" + (/\.desktop$/.test(id) ? id : id + ".desktop")
}

// the same app can reach us as ?iconData=... or with a different scheme spelling
function clean(url) {
    url = String(url || "")
    var q = url.indexOf("?")
    return q >= 0 ? url.slice(0, q) : url
}

function normalize(list) {
    var seen = {}, out = []
    ;(Array.isArray(list) ? list : []).forEach(function (u) {
        u = clean(u)
        if (u === "" || seen[u]) return
        seen[u] = true
        out.push(u)
    })
    return out
}

function has(list, url) { return normalize(list).indexOf(clean(url)) >= 0 }

// taskbar.json body: the saved settings with the pins replaced; an unreadable file starts clean
function body(current, patch) {
    var c = {}
    try { c = JSON.parse(current) || {} } catch (e) { c = {} }
    if (typeof c !== "object" || Array.isArray(c)) c = {}
    Object.keys(patch).forEach(function (k) { c[k] = patch[k] })
    if (c.pins !== undefined) c.pins = normalize(c.pins)
    return JSON.stringify(c)
}

function fromConfig(text) {
    try { return normalize(JSON.parse(text).pins) } catch (e) { return [] }
}
