// Design tokens for the installer: one place for spacing, type sizes and colours.
// Colours come from the active palette (Breeze Dark on the live medium), so the wizard follows
// the system theme; surfaces are the window colour nudged toward the text colour, which keeps
// contrast right in both light and dark schemes. One accent (the palette highlight) marks the
// current step, the selected choice and the primary button; red/orange/green are kept for
// meaning (danger, warning, success) and never used for decoration.
pragma Singleton
import QtQuick

QtObject {
    id: theme

    readonly property SystemPalette palette: SystemPalette { colorGroup: SystemPalette.Active }

    // spacing scale (4-pt grid)
    readonly property int s1: 4
    readonly property int s2: 8
    readonly property int s3: 12
    readonly property int s4: 16
    readonly property int s5: 24
    readonly property int s6: 32
    readonly property int radius: 10
    readonly property int radiusSmall: 6
    readonly property int contentWidth: 780       // readable measure for forms and choice lists
    readonly property int sidebarWidth: 248

    // type scale (points): few sizes, clear hierarchy
    readonly property real fsTitle: 20
    readonly property real fsSection: 11
    readonly property real fsBody: 10.5
    readonly property real fsCaption: 9

    function mix(a, b, t) {
        return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
    }
    function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

    readonly property color window: palette.window
    readonly property color text: palette.windowText
    readonly property color accent: palette.highlight
    readonly property color sidebar: mix(palette.window, palette.shadow, 0.22)
    readonly property color surface: mix(palette.window, palette.windowText, 0.045)
    readonly property color surfaceHover: mix(palette.window, palette.windowText, 0.09)
    readonly property color border: mix(palette.window, palette.windowText, 0.18)
    readonly property color muted: mix(palette.windowText, palette.window, 0.35)
    readonly property color faint: mix(palette.windowText, palette.window, 0.55)

    readonly property color ok: "#2ecc71"
    readonly property color warning: "#f67400"
    readonly property color danger: "#ed5565"
    readonly property color info: accent

    function kindColor(kind) {
        return kind === "danger" ? danger : kind === "warning" ? warning : kind === "ok" ? ok : info
    }
}
