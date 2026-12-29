// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Suffix that makes a command of Plasma's "executable" engine run again. The engine's
// consumers keep a property for every source name ever seen and rebuild their meta object
// for each new one, so names must come from a small set: a time stamp there froze the
// desktop for seconds after some hours (2026-12-29).
.pragma library
var last = 0
function next() { last = (last + 1) % 16; return last }

// Saves without a command name per content. A command that carries the JSON is a new source
// name for every distinct payload, and Plasma keeps all of them. stage() puts the text into a
// file of the user's runtime directory instead (XMLHttpRequest PUT, needs QML_XHR_ALLOW_FILE_WRITE=1,
// environment/50-samurai-desktop.conf) and reads it back; the caller then runs the fixed
// `state.sh commit <path> <slot>`. False = could not stage: use the old command (once per session).
var dir = ""            // $XDG_RUNTIME_DIR/samurai-desktop, set by the dashboard at start
var staging = true
function slotOf(where) { return String(where).replace(/[^A-Za-z0-9]/g, "_") }
function stage(where, text) {
    if (!staging || dir === "") return false
    const url = "file://" + dir + "/stage-" + slotOf(where) + ".json"
    try {
        const put = new XMLHttpRequest()
        put.open("PUT", url, false)
        put.send(text)
        const get = new XMLHttpRequest()
        get.open("GET", url, false)
        get.send()
        if (get.responseText === text) return true
    } catch (e) { }
    staging = false
    return false
}
