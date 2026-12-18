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
    // Mostly off-screen but with one column still on it: a window wholly outside every screen gets
    // no frame callbacks, so it would never draw and its Alt+Tab thumbnail would stay an icon.
    var g = w.frameGeometry;
    var area = workspace.clientArea(KWin.FullScreenArea, w);
    var wantX = area.x + area.width - 2;
    if (Math.abs(g.x - wantX) > 1)
        w.frameGeometry = { x: wantX, y: area.y, width: g.width, height: g.height };
}
function hookProxy(w) {
    w.captionChanged.connect(function () { park(w); });
    w.frameGeometryChanged.connect(function () { park(w); });
    park(w);
}
workspace.windowList().forEach(hookProxy);
workspace.windowAdded.connect(hookProxy);

// Alt+Tab lands on the proxy, which only exists so the switcher has an entry. Once the desktop is
// showing, the keyboard is handed on to it (see the shortcut below), or typing would go to a parked window.
function desktopWindow() {
    var list = workspace.windowList();
    for (var i = 0; i < list.length; i++)
        if (list[i].desktopWindow)
            return list[i];
    return null;
}
// Invoked over D-Bus by the proxy a moment after it asked the taskbar to show the desktop (doing it
// at the instant of activation meant the proxy never saw itself active, so it never sent the request).
registerShortcut("SamuraiFocusDesktop", "Samurai: focus the desktop", "", function () {
    var d = desktopWindow();
    if (d)
        workspace.activeWindow = d;
});
