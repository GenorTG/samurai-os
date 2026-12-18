// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Tells the desktop which Konsole window is being moved and where the pointer is, so the console
// widget can light up and take the window in when it is dropped on it. A KWin script cannot write
// files or own a bus name; it can call a method, and the call is visible on the session bus even
// with no listener. /usr/lib/samurai/dock-watch listens for these calls and writes the latest to a
// file the desktop reads.
function isKonsole(w) {
    return w && w.resourceClass && String(w.resourceClass).toLowerCase().indexOf("konsole") >= 0;
}

// a fullscreen window that is not a terminal (a game, a video) owns the screen: no drop target then
function otherFullscreen() {
    return workspace.windowList().some(function (o) { return o.fullScreen && !isKonsole(o) && !o.minimized; });
}

function send(kind, w) {
    if (otherFullscreen())
        return;
    var c = workspace.cursorPos;
    callDBus("org.samurai.Dock", "/", "org.samurai.Dock", "Event",
             kind + "|" + w.pid + "|" + Math.round(c.x) + "|" + Math.round(c.y));
}

function hook(w) {
    if (!isKonsole(w))
        return;
    w.interactiveMoveResizeStarted.connect(function () { if (w.move) send("start", w); });
    w.interactiveMoveResizeStepped.connect(function () { if (w.move) send("move", w); });
    w.interactiveMoveResizeFinished.connect(function () { send("end", w); });
}

workspace.windowList().forEach(hook);
workspace.windowAdded.connect(hook);

// The desktop's Alt+Tab stand-in (taskbar plugin, widget-proxy.qml): keep it mapped but parked
// off-screen and out of the taskbar, so the switcher can draw a thumbnail without anything showing.
function isProxy(w) {
    return w && w.caption && String(w.caption).indexOf("\u2063") >= 0;
}
function park(w) {
    if (!isProxy(w))
        return;
    w.skipTaskbar = true;
    w.skipPager = true;
    w.keepBelow = true;
    var g = w.frameGeometry;
    if (g.x > -2500)
        w.frameGeometry = { x: -3000, y: 0, width: g.width, height: g.height };
}
function hookProxy(w) {
    w.captionChanged.connect(function () { park(w); });
    w.frameGeometryChanged.connect(function () { park(w); });
    park(w);
}
workspace.windowList().forEach(hookProxy);
workspace.windowAdded.connect(hookProxy);
