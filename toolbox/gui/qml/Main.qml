import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ApplicationWindow {
    id: app

    property string currentPage: "overview"
    property bool closeAnyway: false
    // `currentPage` may be set before the page stack exists
    property bool ready: false
    // the Tailscale page is listed only when the client is installed
    property bool hasTailscale: false

    readonly property var pages: [
        { id: "overview", title: "Overview", icon: "go-home", file: "OverviewPage.qml" },
        { id: "health", title: "Health", icon: "security-high", file: "HealthPage.qml" },
        { id: "apps", title: "Applications", icon: "applications-all", file: "AppsPage.qml" },
        { id: "cleanup", title: "Cleanup", icon: "edit-clear-history", file: "CleanupPage.qml" },
        { id: "maintenance", title: "Maintenance", icon: "tools-wizard", file: "MaintenancePage.qml" },
        { id: "performance", title: "Performance & power", icon: "speedometer", file: "PerformancePage.qml" },
        { id: "services", title: "Services & startup", icon: "system-run", file: "ServicesPage.qml" },
        { id: "network", title: "Network & firewall", icon: "network-wired", file: "NetworkPage.qml" },
        { id: "tailscale", title: "Tailscale", icon: "network-vpn", file: "TailscalePage.qml" },
        { id: "desktop", title: "Desktop", icon: "preferences-desktop-theme", file: "DesktopPage.qml" },
        { id: "kernels", title: "Kernels & boot", icon: "cpu", file: "KernelsPage.qml" },
        { id: "hardware", title: "Hardware", icon: "computer", file: "HardwarePage.qml" },
        { id: "web", title: "Web & sign-in", icon: "internet-web-browser", file: "WebPage.qml" },
        { id: "updates", title: "Updates", icon: "system-software-update", file: "UpdatesPage.qml" },
        { id: "snapshots", title: "Snapshots", icon: "document-save-all", file: "SnapshotsPage.qml" },
        { id: "migrate", title: "Move to Samurai", icon: "go-next", file: "MigratePage.qml" },
        { id: "diagnostics", title: "Diagnostics", icon: "tools-report-bug", file: "DiagnosticsPage.qml" },
        { id: "welcome", title: "Welcome", icon: "help-about", file: "WelcomePage.qml" }
    ]

    // ------------------------------------------------------------ helpers shared by the pages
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
    function severityRank(severity) {
        return ["info", "warning", "error", "critical"].indexOf(severity)
    }
    function severityKind(severity) {
        return severity === "info" ? "info" : severity === "warning" ? "warning" : "negative"
    }
    function mix(a, b, t) {
        return Qt.rgba(a.r + (b.r - a.r) * t,
                       a.g + (b.g - a.g) * t,
                       a.b + (b.b - a.b) * t, 1.0)
    }
    // health findings that are issues, worst first
    function healthIssues(report) {
        return report ? report.results.filter(r => r.status === "issue")
            .sort((a, b) => severityRank(b.severity) - severityRank(a.severity)) : []
    }
    // A read that is better as root and needs no password in the local session; when it is not
    // allowed (remote or inactive session) the unprivileged command answers instead.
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
    // confirm first, then run
    function confirmRun(tag, options) {
        const refused = options.steps.map(s => Backend.refusal(s)).filter(r => r !== "")
        if (refused.length > 0) {
            inform("Not possible from the toolbox",
                   "This value is not accepted here. If you are sure, use a terminal.",
                   refused.join("\n"))
            return
        }
        options.action = () => run(tag, options.steps)
        confirm.ask(options)
    }

    function showPage() {
        const wanted = pages.find(p => p.id === currentPage) || pages[0]
        pageStack.clear()
        pageStack.push(Qt.resolvedUrl(wanted.file))
    }

    title: "Samurai Toolbox"
    width: Kirigami.Units.gridUnit * 60
    height: Kirigami.Units.gridUnit * 38
    minimumWidth: Kirigami.Units.gridUnit * 40
    minimumHeight: Kirigami.Units.gridUnit * 28
    visible: true

    pageStack.globalToolBar.style: Kirigami.ApplicationHeaderStyle.ToolBar
    pageStack.globalToolBar.showNavigationButtons: Kirigami.ApplicationHeaderStyle.NoNavigationButtons

    onCurrentPageChanged: {
        if (ready) {
            showPage()
        }
    }
    Component.onCompleted: {
        ready = true
        showPage()
        Backend.query(["tailscale", "installed"], code => app.hasTailscale = code === 0)
    }
    onClosing: close => {
        if (Backend.busy && !closeAnyway) {
            close.accepted = false
            confirm.ask({
                title: "A task is still running",
                message: Backend.privileged
                    ? "\"" + Backend.title + "\" runs as administrator. If you close the toolbox it "
                      + "keeps running in the background until it is done; do not power off."
                    : "Closing the toolbox stops \"" + Backend.title + "\".",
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

    // The toolbox is its own application, not a KCM list: a branded rail with a mark, the
    // tool's name, and navigation that reads as cards rather than as a settings sidebar.
    // Colours come from the active colour scheme; only the mark uses the accent.
    globalDrawer: Kirigami.OverlayDrawer {
        id: drawer

        edge: Qt.LeftEdge
        modal: false
        drawerOpen: true
        handleVisible: false
        interactive: false
        width: Kirigami.Units.gridUnit * 13
        leftPadding: 0
        rightPadding: 0

        contentItem: ColumnLayout {
            id: drawerContent

            Kirigami.Theme.inherit: false
            Kirigami.Theme.colorSet: Kirigami.Theme.Window

            readonly property color cBg: Kirigami.Theme.backgroundColor
            readonly property color cText: Kirigami.Theme.textColor
            readonly property color cAccent: Kirigami.Theme.highlightColor
            readonly property color cLine: app.mix(cBg, cText, 0.14)
            readonly property color cDim: app.mix(cText, cBg, 0.46)
            readonly property color cHot: app.mix(cBg, cText, 0.08)

            spacing: 0

            // ------------------------------------------------------------ brand
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 88
                color: "transparent"

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 16
                    anchors.rightMargin: 14
                    spacing: 11

                    Rectangle {
                        implicitWidth: 36
                        implicitHeight: 36
                        radius: 10
                        color: drawerContent.cAccent

                        QQC2.Label {
                            anchors.centerIn: parent
                            text: "S"
                            color: Kirigami.Theme.highlightedTextColor
                            font.pixelSize: 20
                            font.weight: Font.Bold
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        QQC2.Label {
                            text: "SAMURAI"
                            color: drawerContent.cText
                            font.pixelSize: 14
                            font.weight: Font.DemiBold
                            font.letterSpacing: 2.4
                        }
                        QQC2.Label {
                            text: "Toolbox"
                            color: drawerContent.cDim
                            font.pixelSize: 10
                            font.letterSpacing: 0.6
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.leftMargin: 14
                Layout.rightMargin: 14
                implicitHeight: 1
                color: drawerContent.cLine
            }

            // --------------------------------------------------------------- nav
            ListView {
                id: nav
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.topMargin: 10
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                spacing: 2
                model: app.pages.filter(p => p.id !== "tailscale" || app.hasTailscale)

                delegate: QQC2.ItemDelegate {
                    id: entry
                    required property var modelData
                    width: nav.width
                    implicitHeight: 38
                    highlighted: app.currentPage === entry.modelData.id
                    onClicked: app.currentPage = entry.modelData.id

                    background: Rectangle {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        radius: 8
                        color: entry.highlighted ? app.mix(drawerContent.cBg, drawerContent.cAccent, 0.20)
                             : entry.hovered ? drawerContent.cHot : "transparent"
                    }

                    contentItem: RowLayout {
                        spacing: 9
                        anchors.leftMargin: 6

                        Rectangle {
                            implicitWidth: 3
                            implicitHeight: 16
                            radius: 2
                            color: entry.highlighted ? drawerContent.cAccent : "transparent"
                        }
                        Kirigami.Icon {
                            implicitWidth: 16
                            implicitHeight: 16
                            source: entry.modelData.icon
                        }
                        QQC2.Label {
                            Layout.fillWidth: true
                            text: entry.modelData.title
                            color: entry.highlighted ? drawerContent.cText : drawerContent.cDim
                            font.pixelSize: 11
                            font.weight: entry.highlighted ? Font.DemiBold : Font.Normal
                            elide: Text.ElideRight
                        }
                    }
                }
            }

            // ------------------------------------------------------------- footer
            Rectangle {
                Layout.fillWidth: true
                Layout.leftMargin: 14
                Layout.rightMargin: 14
                implicitHeight: 1
                color: drawerContent.cLine
            }
            QQC2.Label {
                Layout.fillWidth: true
                Layout.leftMargin: 18
                Layout.rightMargin: 18
                Layout.topMargin: 8
                Layout.bottomMargin: 10
                text: "Arch Linux · signed Samurai repo"
                color: drawerContent.cDim
                font.pixelSize: 8
                elide: Text.ElideRight
            }
        }
    }

    // Kirigami moves the footer left under the sidebar but keeps the page width: the wrapper
    // lets the panel span the whole window
    footer: Item {
        visible: logPanel.active
        implicitHeight: logPanel.active ? logPanel.implicitHeight : 0

        LogPanel {
            id: logPanel
            x: -parent.x
            width: app.width
        }
    }

    ConfirmDialog {
        id: confirm
    }
}
