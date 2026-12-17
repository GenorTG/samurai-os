// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Tells the desktop which Konsole window is being moved and where the pointer is, so the console
// widget can light up and take the window in when it is dropped on it. A KWin script cannot write
// files or own a bus name; it can call a method, and the call is visible on the session bus even
// with no listener. /usr/lib/samurai/dock-watch listens for these calls and writes the latest to a
// file the desktop reads.
function send(kind, w) {
    var c = workspace.cursorPos;
    callDBus("org.samurai.Dock", "/", "org.samurai.Dock", "Event",
             kind + "|" + w.pid + "|" + Math.round(c.x) + "|" + Math.round(c.y));
}

function hook(w) {
    if (!w || !w.resourceClass || String(w.resourceClass).toLowerCase().indexOf("konsole") < 0)
        return;
    w.interactiveMoveResizeStarted.connect(function () { if (w.move) send("start", w); });
    w.interactiveMoveResizeStepped.connect(function () { if (w.move) send("move", w); });
    w.interactiveMoveResizeFinished.connect(function () { send("end", w); });
}

workspace.windowList().forEach(hook);
workspace.windowAdded.connect(hook);
