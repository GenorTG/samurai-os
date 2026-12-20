// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
.pragma library

// the Alt+Tab stand-in (widget-proxy.qml) marks its caption with U+2063; it is not an app window
function isProxy(title) { return String(title).indexOf("\u2063") >= 0 }

function anyUp(windows) {
    return windows.some(function (w) { return !w.min && !isProxy(w.title) })
}

// What the taskbar lights: "desktop", the type of the full-size widget, or "" (an app window is up).
// showingDesktop is KWin's Meta+D, which hides windows without minimising them.
function shown(windowsUp, showingDesktop, openType) {
    if (windowsUp && !showingDesktop) return ""
    return openType || "desktop"
}

// an app entry: the focused window, unless Meta+D has put the desktop or a widget in front of it
function windowLit(active, minimized, shown) { return active && !minimized && shown === "" }
