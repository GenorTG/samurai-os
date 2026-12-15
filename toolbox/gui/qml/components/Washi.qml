// Washi: the Smart Knife / Smart Samurai look ("B · Washi", docs/DESIGN.md in Samurai-Knife).
// Every colour, radius, size and font of the Samurai Migrate window comes from here; no component
// carries its own literals. Values are the :root[data-design="b"] tokens of src/app/designs.css
// (dark = default, light when the system colour scheme is light).
// Square 2px corners, no shadows, a 2px ink rule on top of cards, vermilion only for the primary
// action / seal / one brush stroke per screen, indigo for secondary emphasis.
pragma Singleton
import QtQuick

QtObject {
    id: washi

    // hsl in CSS notation (degrees, percent) -> colour
    function hsl(h, s, l, a) {
        return Qt.hsla(h / 360, s / 100, l / 100, a === undefined ? 1 : a)
    }

    readonly property bool dark: Qt.styleHints.colorScheme !== Qt.ColorScheme.Light

    // ---- colour tokens
    readonly property color bg: dark ? hsl(225, 32, 6) : hsl(40, 24, 87)
    readonly property color surface: dark ? hsl(224, 23, 13.5) : hsl(44, 56, 98.5)
    readonly property color raised: dark ? hsl(224, 20, 19) : hsl(42, 28, 91)
    readonly property color field: dark ? hsl(225, 28, 9) : hsl(42, 34, 94.5)
    readonly property color line: dark ? hsl(224, 16, 24) : hsl(36, 16, 83)
    readonly property color lineStrong: dark ? hsl(222, 14, 46) : hsl(30, 8, 42)
    readonly property color ink: dark ? hsl(40, 36, 90) : hsl(222, 18, 11)
    readonly property color muted: dark ? hsl(38, 14, 75) : hsl(222, 9, 29)
    readonly property color faint: dark ? hsl(36, 8, 64) : hsl(222, 8, 33)
    readonly property color accent: dark ? hsl(9, 86, 62) : hsl(8, 80, 40)
    readonly property color accentSoft: dark ? hsl(12, 92, 73) : hsl(6, 76, 33)
    readonly property color accentFg: dark ? hsl(225, 35, 7) : hsl(42, 60, 98)
    readonly property color good: dark ? hsl(95, 38, 62) : hsl(100, 45, 23)
    readonly property color warn: dark ? hsl(40, 84, 62) : hsl(32, 88, 28)
    readonly property color danger: dark ? hsl(350, 82, 72) : hsl(350, 72, 37)
    readonly property color ai: dark ? hsl(222, 72, 78) : hsl(224, 50, 32)
    readonly property color indigo: dark ? hsl(224, 40, 16) : hsl(224, 46, 22)
    readonly property color indigoInk: dark ? hsl(40, 36, 92) : hsl(42, 50, 95)
    readonly property color brush: dark ? hsl(9, 86, 58) : hsl(8, 80, 46)
    readonly property color scrim: dark ? hsl(225, 40, 3, 0.64) : hsl(222, 25, 10, 0.36)
    // the rule on top of a card: ink, dimmed in the dark (DESIGN.md)
    readonly property color rule: dark ? Qt.alpha(ink, 0.55) : ink

    // ---- shape
    readonly property int radius: 2
    readonly property int ruleWidth: 2
    readonly property int hairline: 1
    readonly property int focusWidth: 2

    // ---- spacing scale (DESIGN-RULES: 4/8/12/16/24/32/48/64) and the minimum target
    readonly property int s1: 4
    readonly property int s2: 8
    readonly property int s3: 12
    readonly property int s4: 16
    readonly property int s5: 24
    readonly property int s6: 32
    readonly property int s7: 48
    readonly property int s8: 64
    readonly property int minTarget: 32

    // ---- type scale (pixels)
    readonly property int textCaption: 12
    readonly property int textSmall: 13
    readonly property int textBody: 14
    readonly property int textH3: 16
    readonly property int textH2: 20
    readonly property int textH1: 26
    readonly property real labelSpacing: 1.2   // small uppercase labels

    // ---- fonts: the bundled OFL faces, then the system's
    readonly property FontLoader plex: FontLoader { source: Qt.resolvedUrl("ibm-plex-sans.woff2") }
    readonly property FontLoader mincho: FontLoader { source: Qt.resolvedUrl("shippori-mincho-700.woff2") }
    // one family each; fontconfig substitutes the system's sans / serif / mono when a face is missing
    readonly property string sansFamily: plex.status === FontLoader.Ready ? plex.name : "IBM Plex Sans"
    readonly property string displayFamily: mincho.status === FontLoader.Ready ? mincho.name : "Shippori Mincho"
    readonly property string monoFamily: "monospace"
}
