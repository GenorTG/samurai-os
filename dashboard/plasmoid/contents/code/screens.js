.pragma library
// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Multi-screen desktop (docs/MULTI-DISPLAY.md). Plasma runs one containment, so one Dashboard, per
// screen, all in one QML engine: this shared library is how they agree. It holds the per-screen
// configuration (~/.config/samurai/displays.json), who is on which screen, and passes messages.
//
// Modes of a screen: "main" (the main widget set, dashboard.json; two "main" screens mirror each
// other), "own" (its own widgets, remembered for this monitor set), "off" (no widgets).

var MODES = ["main", "own", "off"]

// ---- pure ------------------------------------------------------------------
function screenKey(name, model, serial) {
    return [name, model, serial].map(function (s) { return String(s || "").trim() }).filter(Boolean).join(" ") || "screen"
}
function setKey(keys) { return keys.slice().sort().join(" + ") }

function parse(text) {
    try {
        var d = JSON.parse(text)
        if (d && typeof d.sets === "object" && d.sets !== null)
            return { version: 1, sets: d.sets }
    } catch (e) { }
    return { version: 1, sets: {} }
}

// What a screen shows under this monitor set. A set not seen before takes the screen's choice from
// another set it was part of; a screen never seen gets "main" when primary, else its own small set.
function entry(config, set, key, primary) {
    var sets = (config && config.sets) || {}
    var found = sets[set] && sets[set][key]
    if (!found) {
        for (var s in sets)
            if (sets[s][key]) { found = sets[s][key]; break }
    }
    var mode = found && MODES.indexOf(found.mode) >= 0 ? found.mode : (primary ? "main" : "own")
    return { mode: mode, panes: found && Array.isArray(found.panes) ? found.panes : null }
}

// A new config with `patch` ({mode?, panes?}) applied to one screen of one set.
function withEntry(config, set, key, primary, patch) {
    var next = JSON.parse(JSON.stringify(config || { version: 1, sets: {} }))
    var cur = entry(next, set, key, primary)
    var e = { mode: patch.mode !== undefined ? patch.mode : cur.mode }
    var panes = patch.panes !== undefined ? patch.panes : cur.panes
    if (panes) e.panes = panes
    if (!next.sets[set]) next.sets[set] = {}
    next.sets[set][key] = e
    return next
}

// The one instance that does the once-only work (requests, popped tabs, heartbeat, snapshots): the
// lowest screen that shows widgets, else the lowest screen. `members`: [{index, mode}].
function leaderIndex(members) {
    var live = members.filter(function (m) { return m.index >= 0 })
    live.sort(function (a, b) { return a.index - b.index })
    var shown = live.filter(function (m) { return m.mode !== "off" })
    var first = shown.length ? shown[0] : live[0]
    return first ? first.index : -1
}

// The one widget reported as open full-size: the most recently opened over all screens, "" if none.
function openType(members) {
    var best = null
    members.forEach(function (m) {
        if (m.index >= 0 && m.open && (!best || m.openedAt > best.openedAt)) best = m
    })
    return best ? best.open : ""
}

// ---- shared store ----------------------------------------------------------
var _members = []      // {owner, index, key, mode, types, notify}
var _config = null     // null until the first instance has read the file
var _claimed = false

function join(owner, notify) { _members.push({ owner: owner, index: -1, key: "", mode: "", types: [], open: "", openedAt: 0, notify: notify }) }
function leave(owner) {
    _members = _members.filter(function (m) { return m.owner !== owner })
    broadcast(owner, "members", null)
}
function update(owner, info) {
    var changed = false
    _members.forEach(function (m) {
        if (m.owner !== owner) return
        for (var k in info)
            if (JSON.stringify(m[k]) !== JSON.stringify(info[k])) { m[k] = info[k]; changed = true }
    })
    if (changed) broadcast(owner, "members", null)
}
function members() {
    return _members.map(function (m) { return { index: m.index, key: m.key, mode: m.mode, types: m.types, open: m.open, openedAt: m.openedAt } })
}
function claimLoad() { if (_claimed) return false; _claimed = true; return true }
function config() { return _config }
function setConfig(owner, value) { _config = value; broadcast(owner, "config", value) }
// to everyone but the sender ("members" also reaches the sender: its own role may have changed)
function broadcast(owner, kind, payload) {
    _members.slice().forEach(function (m) {
        if (m.owner === owner && kind !== "members" && kind !== "config") return
        try { m.notify(kind, payload) } catch (e) { }
    })
}
function sendTo(index, kind, payload) {
    _members.forEach(function (m) { if (m.index === index) m.notify(kind, payload) })
}
