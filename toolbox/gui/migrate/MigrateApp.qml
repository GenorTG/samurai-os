// Samurai Migrate's window: the migration wizard (MigratePage.qml) with the toolbox's task log
// and confirmation dialog. The helper functions are the subset of the toolbox's Main.qml the
// wizard calls through applicationWindow().
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ApplicationWindow {
    id: app

    property bool runningAsRoot: false
    property int startStep: 0
    property bool openEntries: false
    property bool closeAnyway: false

    function parse(text) {
        try {
            return JSON.parse(text)
        } catch (e) {
            return null
        }
    }
    function escapeHtml(text) {
        return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
            .replace(/\n/g, "<br>")
    }
    function humanBytes(bytes) {
        if (bytes === null || bytes === undefined) {
            return "unknown size"
        }
        const units = ["B", "KiB", "MiB", "GiB", "TiB"]
        let value = bytes
        let unit = 0
        while (value >= 1024 && unit < units.length - 1) {
            value /= 1024
            unit++
        }
        return (unit === 0 || value >= 10 ? Math.round(value) : value.toFixed(1)) + " " + units[unit]
    }
    function readSystem(verb, fallback, callback) {
        Backend.privilegedQuery(verb, [], (code, out, err) => {
            if (fallback && (code === 126 || code === 127 || code === -1)) {
                Backend.query(fallback, (c, o, e) => callback(c, o, e, false))
            } else {
                callback(code, out, err, true)
            }
        })
    }
    function ask(options) {
        confirm.ask(options)
    }
    function inform(title, message, details) {
        confirm.ask({ title: title, message: message, details: details })
    }
    function run(tag, steps) {
        if (Backend.start(tag, steps)) {
            logPanel.expanded = true
        } else {
            showPassiveNotification("Another task is still running.")
        }
    }
    function confirmRun(tag, options) {
        const refused = options.steps.map(s => Backend.refusal(s)).filter(r => r !== "")
        if (refused.length > 0) {
            inform("Not possible here", "This value is not accepted.", refused.join("\n"))
            return
        }
        options.action = () => run(tag, options.steps)
        confirm.ask(options)
    }

    title: "Samurai Migrate" + (runningAsRoot ? " (administrator)" : "")
    width: Kirigami.Units.gridUnit * 50
    height: Kirigami.Units.gridUnit * 38
    minimumWidth: Kirigami.Units.gridUnit * 34
    minimumHeight: Kirigami.Units.gridUnit * 28
    visible: true

    // Washi: the wizard draws its own header; Back / Next live at the bottom of the page
    color: Washi.bg
    pageStack.globalToolBar.style: Kirigami.ApplicationHeaderStyle.None
    Kirigami.Theme.inherit: false
    Kirigami.Theme.textColor: Washi.ink
    Kirigami.Theme.backgroundColor: Washi.bg
    Kirigami.Theme.highlightColor: Washi.ai
    Kirigami.Theme.highlightedTextColor: Washi.indigoInk
    Kirigami.Theme.disabledTextColor: Washi.faint
    Kirigami.Theme.linkColor: Washi.ai
    palette.window: Washi.bg
    palette.windowText: Washi.ink
    palette.base: Washi.field
    palette.text: Washi.ink
    palette.button: Washi.surface
    palette.buttonText: Washi.ink
    palette.highlight: Washi.indigo
    palette.highlightedText: Washi.indigoInk
    palette.toolTipBase: Washi.raised
    palette.toolTipText: Washi.ink

    header: Rectangle {
        implicitHeight: headerRow.implicitHeight + Washi.s3 * 2 + Washi.ruleWidth
        color: Washi.bg
        Rectangle {   // the ink rule
            width: parent.width
            height: Washi.ruleWidth
            color: Washi.rule
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: Washi.hairline
            color: Washi.line
        }
        RowLayout {
            id: headerRow
            anchors.fill: parent
            anchors.margins: Washi.s4
            anchors.topMargin: Washi.s3 + Washi.ruleWidth
            anchors.bottomMargin: Washi.s3
            spacing: Washi.s3
            Image {
                source: Qt.resolvedUrl("smart-samurai-icon.svg")
                sourceSize: Qt.size(Washi.s6, Washi.s6)
                Layout.preferredWidth: Washi.s6
                Layout.preferredHeight: Washi.s6
                smooth: true
            }
            WHeading {
                level: 2
                text: "Samurai Migrate"
                Layout.fillWidth: true
                wrapMode: Text.NoWrap
            }
            WLabel {
                visible: app.runningAsRoot
                text: "ADMINISTRATOR"
                color: Washi.muted
                font.pixelSize: Washi.textCaption
                font.letterSpacing: Washi.labelSpacing
            }
        }
    }
    pageStack.globalToolBar.showNavigationButtons: Kirigami.ApplicationHeaderStyle.NoNavigationButtons
    Component.onCompleted: pageStack.push(Qt.resolvedUrl("MigratePage.qml"), { startStep: startStep, openEntries: openEntries })

    onClosing: close => {
        if (Backend.busy && !closeAnyway) {
            close.accepted = false
            confirm.ask({
                title: "A task is still running",
                message: Backend.privileged
                    ? "\"" + Backend.title + "\" runs as administrator and keeps running until it "
                      + "is done. Do not unplug the stick."
                    : "Closing stops \"" + Backend.title + "\".",
                confirmText: "Close anyway",
                destructive: true,
                action: () => {
                    Backend.cancel()
                    app.closeAnyway = true
                    app.close()
                }
            })
        }
    }

    footer: LogPanel {
        id: logPanel
        visible: active
    }

    ConfirmDialog {
        id: confirm
    }
}
