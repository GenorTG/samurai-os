/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One palette for the whole desktop, taken from the active KDE colour scheme.

A widget drops `DesktopPalette { id: pal }` beside its content and reads pal.surface,
pal.text, pal.accent; `visible: false` keeps it out of layouts.

Why not Kirigami.Theme: this item lives in a desktop containment, whose window never gets
an application palette, and both Kirigami.Theme and Platform.Theme resolve to #000000
there (verified in the live shell). The desktop therefore reads the same kdeglobals Plasma
writes the scheme to (code/theme.sh), and refreshes it so a scheme change is picked up.

The type is not called Palette on purpose: QtQuick already exports a Palette type, and a
component with that name silently resolves to Qt's instead of this file.
*/
import QtQuick
import org.kde.plasma.plasma5support as P5Support

Item {
    id: pal

    visible: false
    width: 0
    height: 0

    // defaults: the Samurai scheme, used until the first read lands
    property color bg: "#171c27"
    property color text: "#ede4d3"
    property color faintBase: "#a9a6a0"
    property color accent: "#f06a4f"
    property color textOnAccent: "#ffffff"
    property color positive: "#27ae60"
    property color negative: "#da4453"
    property color neutral: "#f67400"
    property color view: "#11151e"

    // look, from ~/.config/samurai/ui.json (Appearance in the desktop menu): sharp corners by default
    property bool rounded: false
    property real barScale: 1.0       // text size of the top and bottom bars and the start menu
    property real widgetScale: 1.0    // text size inside the desktop widgets
    function r(n) { return pal.rounded ? n : 0 }
    function fb(n) { return Math.round(n * pal.barScale) }
    function fw(n) { return Math.round(n * pal.widgetScale) }

    readonly property bool dark: pal.bg.hslLightness < 0.5
    readonly property color surface: pal.dark ? Qt.lighter(pal.bg, 1.18) : Qt.lighter(pal.bg, 1.035)
    readonly property color surfaceHi: pal.dark ? Qt.lighter(pal.bg, 1.30) : "#ffffff"
    readonly property color sunken: pal.dark ? Qt.darker(pal.bg, 1.22) : Qt.darker(pal.bg, 1.05)
    // the one border of the desktop: 2 px, clearly lighter than the surface, on containers only
    readonly property int borderWidth: 2
    readonly property color edge: pal.mix(pal.bg, pal.text, pal.dark ? 0.34 : 0.30)
    readonly property color line: pal.mix(pal.bg, pal.text, pal.dark ? 0.15 : 0.12)
    readonly property color lineHot: pal.mix(pal.bg, pal.accent, 0.45)
    readonly property color dim: pal.faintBase
    readonly property color faint: pal.mix(pal.text, pal.bg, 0.65)
    readonly property color accentSoft: pal.mix(pal.accent, pal.bg, 0.72)
    readonly property color warning: pal.neutral

    readonly property string themeSh: Qt.resolvedUrl("../code/theme.sh").toString().replace(/^file:\/\//, "")

    // One tiny read every half minute: a colour-scheme change then lands without a shell
    // restart, and fifteen widgets cost one awk on a small file each.
    P5Support.DataSource {
        id: probe
        engine: "executable"
        interval: 5000
        connectedSources: ["sh " + JSON.stringify(pal.themeSh) + " colors"]
        onNewData: (source, data) => {
            const lines = (data["stdout"] || "").split("\n")
            for (let i = 0; i < lines.length; i++) {
                const at = lines[i].indexOf("=")
                if (at < 1)
                    continue
                const key = lines[i].slice(0, at)
                const value = lines[i].slice(at + 1).trim()
                if (key === "bg") pal.bg = value
                else if (key === "text") pal.text = value
                else if (key === "faint") pal.faintBase = value
                else if (key === "accent") pal.accent = value
                else if (key === "textOnAccent") pal.textOnAccent = value
                else if (key === "positive") pal.positive = value
                else if (key === "negative") pal.negative = value
                else if (key === "neutral") pal.neutral = value
                else if (key === "view") pal.view = value
                else if (key === "corners") pal.rounded = (value === "rounded")
                else if (key === "barScale") pal.barScale = Math.max(0.7, Math.min(2.0, parseFloat(value) || 1.0))
                else if (key === "widgetScale") pal.widgetScale = Math.max(0.7, Math.min(2.0, parseFloat(value) || 1.0))
            }
        }
    }

    function mix(a, b, t) {
        return Qt.rgba(a.r + (b.r - a.r) * t,
                       a.g + (b.g - a.g) * t,
                       a.b + (b.b - a.b) * t, 1.0)
    }

    function alpha(color, a) {
        return Qt.rgba(color.r, color.g, color.b, a)
    }
}
