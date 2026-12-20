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
import "theme-cache.js" as Cache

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
    property bool hoverFocus: true    // hovering a widget focuses it (WidgetFocus.qml) ...
    property real hoverDelay: 3       // ... after this many seconds
    // Sizes in the QML are written for a 96 dpi screen; the target is a 16" 2560x1440 laptop (~184 ppi)
    // at 100% display scale, so every text and control size goes through this base factor. The two
    // sliders multiply on top of it: their 100% is this size.
    readonly property real density: 1.25
    // text never drops under 11 px at the default slider position
    function fb(n) { return Math.max(Math.round(11 * Math.min(1, pal.barScale)), Math.round(n * pal.density * pal.barScale)) }
    function fw(n) { return Math.max(Math.round(11 * Math.min(1, pal.widgetScale)), Math.round(n * pal.density * pal.widgetScale)) }
    // geometry that grows with the text: gb in the two bars and the start menu, gw in the widgets
    function gb(n) { return Math.round(n * pal.density * pal.barScale) }
    function gw(n) { return Math.round(n * pal.density * pal.widgetScale) }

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
    readonly property color faint: pal.mix(pal.text, pal.bg, pal.dark ? 0.65 : 0.40)   // paper needs more ink
    readonly property color accentSoft: pal.mix(pal.accent, pal.bg, 0.72)
    readonly property color warning: pal.neutral

    readonly property string themeSh: Qt.resolvedUrl("../code/theme.sh").toString().replace(/^file:\/\//, "")

    // The theme is read once for the whole process (theme-cache.js) and re-published by ThemeWatch when
    // it changes; a palette only applies the shared values. It used to spawn `sh theme.sh` every 5 s,
    // and every pane, button and dialog owns one.
    function apply(v) {
        if (v.bg) pal.bg = v.bg
        if (v.text) pal.text = v.text
        if (v.faint) pal.faintBase = v.faint
        if (v.accent) pal.accent = v.accent
        if (v.textOnAccent) pal.textOnAccent = v.textOnAccent
        if (v.positive) pal.positive = v.positive
        if (v.negative) pal.negative = v.negative
        if (v.neutral) pal.neutral = v.neutral
        if (v.view) pal.view = v.view
        if (v.corners !== undefined) pal.rounded = (v.corners === "rounded")
        // a key missing from ui.json (or the file removed by a reset) means the default
        if (v.bg) {
            pal.hoverFocus = v.hoverFocus !== "false"
            pal.hoverDelay = Math.max(0.5, Math.min(10, parseFloat(v.hoverDelay) || 3))
        }
        if (v.barScale !== undefined) pal.barScale = Math.max(0.7, Math.min(2.0, parseFloat(v.barScale) || 1.0))
        if (v.widgetScale !== undefined) pal.widgetScale = Math.max(0.7, Math.min(2.0, parseFloat(v.widgetScale) || 1.0))
    }
    Component.onCompleted: {
        Cache.subscribe(pal.apply)
        const have = Cache.get()
        if (have) pal.apply(have)
        else if (Cache.claim()) { probe.connectSource("sh " + JSON.stringify(pal.themeSh) + " colors"); giveUp.start() }
    }
    Component.onDestruction: Cache.unsubscribe(pal.apply)
    // the claimant's one spawn failed or hung: let the next palette try
    Timer { id: giveUp; interval: 4000; onTriggered: Cache.release() }
    P5Support.DataSource {
        id: probe
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            giveUp.stop()
            Cache.publish(Cache.parse(data["stdout"] || ""))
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
