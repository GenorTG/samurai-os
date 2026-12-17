/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A context menu that stays on screen: a plain Controls.Menu opens next to the pointer and was
cut off at the bottom of the screen. With margins the popup is moved back inside the window, and a
menu taller than the window gets the window's height and scrolls.
*/
import QtQuick
import QtQuick.Controls as Controls

Controls.Menu {
    margins: 8
    height: Math.min(implicitHeight,
                     (Controls.Overlay.overlay ? Controls.Overlay.overlay.height : 100000) - 2 * margins)
}
