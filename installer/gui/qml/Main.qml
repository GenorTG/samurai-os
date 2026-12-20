// Samurai OS graphical installer: step list on the left, one page on the right.
// It only edits choices; `installer` (Python) validates them and runs the one install engine.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "components"

ApplicationWindow {
    id: window
    title: "Install Samurai OS (" + (facts.flavor === "offline" ? "offline" : "online") + " edition)"
    width: 1024
    height: 720
    minimumWidth: 900
    minimumHeight: 620
    visible: true
    visibility: Window.Maximized
    color: Theme.window

    readonly property var facts: installer.facts
    readonly property var options: installer.options
    property int index: 0
    property string welcomeMessage: ""
    property bool confirmed: false
    // a stick prepared by Samurai Migrate: the migration screen comes first
    property bool migrating: installer.migrationAvailable

    readonly property var pages: [
        { id: "welcome", group: "Start", file: "Welcome", title: "Welcome", hint: "Check this computer before you start" },
        { id: "region", group: "Start", file: "Region", title: "Language & region", hint: "Language, time zone and keyboard" },
        { id: "disk", group: "Your system", file: "Disk", title: "Disk", hint: "Where Samurai OS goes, and its encryption" },
        { id: "user", group: "Your system", file: "User", title: "User", hint: "Your account and the computer's name" },
        { id: "kernels", group: "Your system", file: "Kernels", title: "Kernels", hint: "At least one; two give you a fallback" },
        { id: "bootloader", group: "Your system", file: "Bootloader", title: "Bootloader", hint: "The menu that starts the system" },
        { id: "desktop", group: "Your system", file: "Desktop", title: "Desktop & theme", hint: "How your system looks" },
        { id: "hardware", group: "Your system", file: "Hardware", title: "Hardware", hint: "Graphics drivers" },
        { id: "gaming", group: "Software", file: "Gaming", title: "Gaming", hint: "Launchers, tools and compatibility layers" },
        { id: "development", group: "Software", file: "Development", title: "Development", hint: "Languages, containers and AI tools" },
        { id: "apps", group: "Software", file: "Apps", title: "Applications", hint: "Search and tick what you want" },
        { id: "network", group: "Software", file: "Network", title: "Network & security", hint: "Firewall and remote access" },
        { id: "summary", group: "Finish", file: "Summary", title: "Summary", hint: "Nothing has been changed yet" },
        { id: "install", group: "Finish", file: "Install", title: "Installing", hint: "Keep the computer powered on" },
        { id: "done", group: "Finish", file: "Done", title: "Done", hint: "Samurai OS is installed" }
    ]
    readonly property string pageId: pages[index].id
    readonly property int summaryIndex: 12
    readonly property bool wizard: index <= summaryIndex
    readonly property string pageError: {
        installer.revision
        return installer.pageError(pageId)
    }
    readonly property string blocker: {
        installer.revision
        if (pageId !== "summary")
            return pageError
        for (let i = 0; i < summaryIndex; i++) {
            const problem = installer.pageError(pages[i].id)
            if (problem !== "")
                return pages[i].title + ": " + problem
        }
        if (installer.summary.error)
            return installer.summary.error
        return installer.networkRequirement()
    }

    function go(target) {
        if (target < 0 || target >= pages.length)
            return
        if (target !== summaryIndex)
            confirmed = false
        if (pages[target].id === "summary")
            installer.buildSummary()
        if (pages[target].id === "disk")
            installer.refreshDisks()
        index = target
        Qt.callLater(activatePage)
    }
    function activatePage() {
        if (pageId === "summary") {
            // the keyboard lands on the confirmation; nothing is ticked for the user
            confirmBox.forceActiveFocus(Qt.TabFocusReason)
            return
        }
        const item = pageRepeater.itemAt(index)
        if (item && item.item && item.item.activate)
            item.item.activate()
    }
    function next() {
        if (wizard && index < summaryIndex && blocker === "")
            go(index + 1)
    }
    function back() {
        if (wizard && index > 0)
            go(index - 1)
    }
    function install() {
        if (pageId === "summary" && blocker === "" && confirmed) {
            go(summaryIndex + 1)
            installer.startInstall()
        }
    }

    onClosing: close => {
        if (installer.state === "running") {
            close.accepted = false
            busyDialog.open()
        }
    }
    Component.onCompleted: Qt.callLater(activatePage)

    Connections {
        target: installer
        function onStateChanged() {
            if (installer.state === "done")
                window.go(window.summaryIndex + 2)
        }
        function onChoicesReset() {
            pageRepeater.model = 0
            pageRepeater.model = window.pages.length
        }
    }

    // arrows and Ctrl+Return: letter shortcuts collide with the style's automatic
    // button mnemonics and then neither fires
    Shortcut { sequence: "Alt+Right"; onActivated: window.next() }
    Shortcut { sequence: "Alt+Left"; onActivated: window.back() }
    Shortcut { sequences: ["Ctrl+Return", "Ctrl+Enter"]; onActivated: window.install() }

    Dialog {
        id: busyDialog
        anchors.centerIn: parent
        modal: true
        title: "Installation in progress"
        standardButtons: Dialog.Ok
        Label { text: "Closing now would not stop the installation.\nPlease wait until it finishes." }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // ---- step list: grouped (4 chunks instead of 15 loose items), done steps get a tick
        Rectangle {
            Layout.fillHeight: true
            Layout.preferredWidth: Theme.sidebarWidth
            color: Theme.sidebar

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: Theme.s5
                anchors.bottomMargin: Theme.s4
                anchors.leftMargin: Theme.s3
                anchors.rightMargin: Theme.s3
                spacing: 0

                RowLayout {
                    Layout.leftMargin: Theme.s2
                    Layout.bottomMargin: Theme.s4
                    spacing: Theme.s3
                    Rectangle {
                        implicitWidth: 36
                        implicitHeight: 36
                        radius: 9
                        color: Theme.accent
                        Label {
                            anchors.centerIn: parent
                            text: "S"
                            font.bold: true
                            font.pointSize: 16
                            color: Theme.window
                        }
                    }
                    ColumnLayout {
                        spacing: 0
                        Label { text: "Samurai OS"; font.bold: true; font.pointSize: 14 }
                        Label { text: "Installer"; color: Theme.muted; font.pointSize: Theme.fsCaption }
                    }
                }

                Repeater {
                    model: window.pages
                    delegate: ColumnLayout {
                        id: step
                        required property var modelData
                        required property int index
                        readonly property bool current: index === window.index
                        readonly property bool done: index < window.index
                        // going back is always safe; forward only through Next
                        readonly property bool reachable: window.wizard && index <= window.index
                        readonly property bool firstOfGroup: index === 0
                                || window.pages[index - 1].group !== modelData.group
                        // after the summary the sidebar only shows where the install is
                        Layout.fillWidth: true
                        spacing: 0

                        Label {
                            visible: step.firstOfGroup
                            Layout.topMargin: step.index === 0 ? 0 : Theme.s3
                            Layout.leftMargin: Theme.s2
                            Layout.bottomMargin: 2
                            text: step.modelData.group.toUpperCase()
                            font.pointSize: Theme.fsCaption - 1
                            font.letterSpacing: 1.2
                            font.bold: true
                            color: Theme.faint
                        }
                        AbstractButton {
                            id: button
                            Layout.fillWidth: true
                            implicitHeight: 34
                            hoverEnabled: step.reachable
                            focusPolicy: step.reachable ? Qt.StrongFocus : Qt.NoFocus
                            text: step.modelData.title
                            onClicked: if (step.reachable) window.go(step.index)
                            background: Rectangle {
                                radius: Theme.radiusSmall
                                color: step.current ? Theme.alpha(Theme.accent, 0.20)
                                       : button.hovered ? Theme.alpha(Theme.text, 0.07) : "transparent"
                                border.width: button.visualFocus ? 2 : 0
                                border.color: Theme.accent
                            }
                            contentItem: RowLayout {
                                spacing: Theme.s3
                                Rectangle {
                                    Layout.leftMargin: Theme.s2
                                    implicitWidth: 20
                                    implicitHeight: 20
                                    radius: 10
                                    color: step.current ? Theme.accent
                                           : step.done ? Theme.alpha(Theme.ok, 0.9) : "transparent"
                                    border.width: step.current || step.done ? 0 : 1
                                    border.color: Theme.faint
                                    Label {
                                        anchors.centerIn: parent
                                        text: step.done ? "✓" : String(step.index + 1)
                                        font.pointSize: Theme.fsCaption - 1
                                        font.bold: step.current || step.done
                                        color: step.current || step.done ? "#1b1e20" : Theme.faint
                                    }
                                }
                                Label {
                                    Layout.fillWidth: true
                                    text: button.text
                                    elide: Text.ElideRight
                                    font.bold: step.current
                                    color: step.current ? Theme.text : step.reachable ? Theme.text : Theme.faint
                                }
                            }
                        }
                    }
                }
                Item { Layout.fillHeight: true }
                RowLayout {
                    Layout.leftMargin: Theme.s2
                    spacing: Theme.s2
                    Rectangle {
                        implicitWidth: 8
                        implicitHeight: 8
                        radius: 4
                        color: installer.online ? Theme.ok : Theme.warning
                    }
                    Label {
                        Layout.fillWidth: true
                        text: (window.facts.flavor === "offline" ? "Offline" : "Online") + " edition  ·  "
                              + (installer.online ? "internet connected"
                                 : window.facts.flavor === "offline" ? "no network (not needed for KDE)"
                                 : "no internet: required")
                        color: installer.online || window.facts.flavor === "offline" ? Theme.muted : Theme.danger
                        font.pointSize: Theme.fsCaption
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // ---- page header
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.s6
                Layout.rightMargin: Theme.s6
                Layout.topMargin: Theme.s5
                Layout.bottomMargin: Theme.s3
                spacing: 2
                Label {
                    visible: window.wizard
                    text: "STEP " + (window.index + 1) + " OF " + (window.summaryIndex + 1)
                    font.pointSize: Theme.fsCaption - 1
                    font.letterSpacing: 1.2
                    font.bold: true
                    color: Theme.accent
                }
                Label {
                    text: window.pages[window.index].title
                    textFormat: Text.PlainText
                    font.pointSize: Theme.fsTitle
                    font.bold: true
                }
                Label {
                    text: window.pages[window.index].hint
                    color: Theme.muted
                    font.pointSize: Theme.fsBody
                }
            }

            // stays on screen on every later page until the connection is back
            NetworkCard {
                Layout.leftMargin: Theme.s6
                Layout.rightMargin: Theme.s6
                Layout.bottomMargin: Theme.s2
                visible: window.wizard && window.index > 0 && installer.networkProblem !== ""
                title: "No internet: the installation cannot start"
                text: installer.networkProblem
            }

            StackLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.leftMargin: Theme.s6
                Layout.rightMargin: Theme.s3
                currentIndex: window.index
                Repeater {
                    id: pageRepeater
                    model: window.pages.length
                    delegate: Loader {
                        required property int index
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        source: "pages/" + window.pages[index].file + ".qml"
                    }
                }
            }

            // ---- footer: what is blocking Next is said right next to the button
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Theme.border
                visible: window.wizard
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.s6
                Layout.rightMargin: Theme.s6
                Layout.topMargin: Theme.s3
                Layout.bottomMargin: Theme.s3
                spacing: Theme.s3
                visible: window.wizard

                Button {
                    text: "Back"
                    icon.name: "go-previous"
                    flat: true
                    enabled: window.index > 0
                    onClicked: window.back()
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2
                    Item { Layout.fillWidth: true }
                    Rectangle {
                        visible: window.blocker !== ""
                        implicitWidth: 8
                        implicitHeight: 8
                        radius: 4
                        color: Theme.warning
                    }
                    PlainLabel {
                        Layout.maximumWidth: 520
                        text: window.blocker
                        horizontalAlignment: Text.AlignRight
                        color: Theme.muted
                    }
                }
                // in the footer so it is on screen however long the summary is
                CheckBox {
                    id: confirmBox
                    visible: window.pageId === "summary"
                    enabled: window.blocker === ""
                    font.bold: true
                    text: {
                        installer.revision
                        return installer.confirmText
                    }
                    checked: window.confirmed
                    onClicked: {
                        window.confirmed = checked
                        checked = Qt.binding(() => window.confirmed)
                    }
                }
                Button {
                    visible: window.index < window.summaryIndex
                    text: "Next"
                    icon.name: "go-next"
                    highlighted: true
                    implicitWidth: 120
                    implicitHeight: 38
                    enabled: window.blocker === ""
                    onClicked: window.next()
                }
                Button {
                    visible: window.pageId === "summary"
                    text: "Install now"
                    icon.name: "run-install"
                    highlighted: enabled
                    implicitHeight: 38
                    enabled: window.blocker === "" && window.confirmed
                    onClicked: window.install()
                }
            }
        }
    }

    // ---- migration mode (SAMURAI-MIG): its own screen over the wizard until cancelled
    Loader {
        id: migrateLoader
        anchors.fill: parent
        z: 10
        active: window.migrating && window.wizard
        source: "pages/Migrate.qml"
        Connections {
            target: migrateLoader.item
            ignoreUnknownSignals: true
            function onCancelled() {
                window.migrating = false
                window.welcomeMessage = "Migration cancelled: nothing was written to any disk."
            }
            function onStarted() {
                // read the name before go(): leaving the wizard unloads this screen
                const typed = migrateLoader.item.typed
                const removeSwap = migrateLoader.item.removeOldSwap
                installer.startMigration(typed, removeSwap)
                window.go(window.summaryIndex + 1)
            }
        }
    }
}
