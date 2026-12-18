// The Samurai desktop's look and shell, kept thin: corners and text sizes (~/.config/samurai/ui.json,
// no administrator rights) and a restart of the desktop shell. The widget list is read-only.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property var look: null
    property string layoutText: ""
    property string statusText: ""
    property bool loading: false
    property string errorText: ""

    readonly property var win: applicationWindow()

    function reload() {
        loading = true
        Backend.query(["ui", "show", "--json"], (code, out, err) => {
            loading = false
            look = win.parse(out)
            errorText = look ? "" : "Could not read the desktop settings: " + err
        })
        Backend.query(["ui", "layout"], (code, out, err) => {
            layoutText = code === 0 ? out.trim() : ""
        })
        Backend.query(["desktop", "status"], (code, out) => {
            statusText = out.trim()
        })
    }
    function set(what, value) {
        win.run("desktop", [{ title: what + " " + value, cli: ["ui", "set", what, String(value)] }])
    }
    function reset() {
        win.confirmRun("desktop", {
            title: "Reset the look",
            message: "Corners, bar scale and widget scale go back to the defaults. The old file is kept as ui.json.bak.",
            confirmText: "Reset",
            destructive: true,
            steps: [{ title: "Reset the look", cli: ["ui", "reset"] }]
        })
    }
    function restartShell() {
        win.confirmRun("desktop", {
            title: "Restart the desktop shell",
            message: "The panels and widgets disappear for a few seconds and come back. Open windows stay open.",
            confirmText: "Restart",
            steps: [{ title: "Restart plasmashell", cli: ["ui", "restart-shell"] }]
        })
    }

    title: "Desktop"
    actions: Kirigami.Action {
        text: "Refresh"
        icon.name: "view-refresh"
        enabled: !page.loading
        onTriggered: page.reload()
    }
    Component.onCompleted: reload()

    Connections {
        target: Backend
        function onFinished(tag, exitCode, output) {
            page.reload()
        }
    }

    PageBody {
        loading: page.loading
        errorText: page.errorText

        Card {
            heading: "Look"
            visible: page.look !== null
            RowLayout {
                spacing: Washi.s3
                Plain {
                    text: "Corners"
                    font.weight: Font.DemiBold
                    Layout.fillWidth: true
                }
                WButton {
                    text: "Sharp"
                    kind: page.look && page.look.corners === "sharp" ? "primary" : "secondary"
                    enabled: !Backend.busy
                    onClicked: page.set("corners", "sharp")
                }
                WButton {
                    text: "Rounded"
                    kind: page.look && page.look.corners === "rounded" ? "primary" : "secondary"
                    enabled: !Backend.busy
                    onClicked: page.set("corners", "rounded")
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                Plain {
                    text: "Bar text size: " + (barScale.value * 100).toFixed(0) + "%"
                    font.weight: Font.DemiBold
                    Layout.preferredWidth: Kirigami.Units.gridUnit * 12
                    Layout.fillWidth: false
                }
                QQC2.Slider {
                    id: barScale
                    Layout.fillWidth: true
                    from: 0.7
                    to: 2.0
                    stepSize: 0.05
                    value: page.look ? page.look.barScale : 1.0
                }
                WButton {
                    text: "Apply"
                    enabled: !Backend.busy
                    onClicked: page.set("bar-scale", barScale.value.toFixed(2))
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                Plain {
                    text: "Widget text size: " + (widgetScale.value * 100).toFixed(0) + "%"
                    font.weight: Font.DemiBold
                    Layout.preferredWidth: Kirigami.Units.gridUnit * 12
                    Layout.fillWidth: false
                }
                QQC2.Slider {
                    id: widgetScale
                    Layout.fillWidth: true
                    from: 0.7
                    to: 2.0
                    stepSize: 0.05
                    value: page.look ? page.look.widgetScale : 1.0
                }
                WButton {
                    text: "Apply"
                    enabled: !Backend.busy
                    onClicked: page.set("widget-scale", widgetScale.value.toFixed(2))
                }
            }
            ActionRow {
                title: "Reset the look"
                text: "Back to sharp corners and 100% text."
                buttonText: "Reset…"
                onClicked: page.reset()
            }
        }

        Card {
            heading: "Shell"
            Plain {
                text: page.statusText
                visible: text !== ""
                font.family: "monospace"
                opacity: 0.8
            }
            ActionRow {
                title: "Restart the desktop shell"
                text: "Reloads panels and widgets after an update or a change that did not show up. Open windows stay open."
                buttonText: "Restart…"
                onClicked: page.restartShell()
            }
        }

        Card {
            heading: "Widgets on the desktop"
            visible: page.layoutText !== ""
            Plain {
                text: page.layoutText
                font.family: "monospace"
            }
            WLabel {
                text: "Add, remove and arrange widgets from the desktop's own menu."
                opacity: 0.7
            }
        }
    }
}
