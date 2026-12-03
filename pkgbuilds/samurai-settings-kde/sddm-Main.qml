// Samurai OS login screen (SDDM, Qt 6). Same marks and palette as the boot screen and the
// website. Context objects (sddm, userModel, sessionModel, keyboard) come from the greeter.
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Rectangle {
    id: root
    width: 1920
    height: 1080
    color: "#171c27"

    readonly property color ink: "#ede4d3"
    readonly property color muted: "#a9a6a0"
    readonly property color vermilion: "#f06a4f"
    readonly property color field: "#242b3a"
    readonly property color edge: "#3a4356"
    property string message: ""
    property date now: new Date()

    function login() {
        root.message = ""
        sddm.login(users.currentText, password.text, sessions.currentIndex)
    }

    Connections {
        target: sddm
        function onLoginFailed() {
            root.message = "That password did not work."
            password.clear()
            password.forceActiveFocus()
        }
    }
    Timer { interval: 1000; running: true; repeat: true; onTriggered: root.now = new Date() }

    Image {
        anchors.fill: parent
        source: "background.png"
        fillMode: Image.PreserveAspectCrop
    }

    component Field: Rectangle {
        radius: 8
        color: root.field
        border.width: 1
        border.color: root.edge
    }
    component Choice: ComboBox {
        id: box
        implicitHeight: 40
        font.pixelSize: 15
        background: Field { border.color: box.activeFocus ? root.vermilion : root.edge }
        contentItem: Text {
            leftPadding: 14
            rightPadding: 30
            text: box.displayText
            textFormat: Text.PlainText
            color: root.ink
            font: box.font
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        indicator: Text {
            x: box.width - width - 14
            anchors.verticalCenter: parent.verticalCenter
            text: "▾"
            color: root.muted
        }
        delegate: ItemDelegate {
            id: entry
            required property int index
            width: box.width
            highlighted: box.highlightedIndex === index
            contentItem: Text {
                text: box.textAt(entry.index)
                textFormat: Text.PlainText
                color: root.ink
                font: box.font
                verticalAlignment: Text.AlignVCenter
            }
            background: Rectangle { color: entry.highlighted ? root.edge : "transparent" }
        }
        popup.background: Field {}
    }
    component Action: Button {
        id: action
        implicitHeight: 36
        leftPadding: 16
        rightPadding: 16
        font.pixelSize: 14
        background: Field {
            color: action.hovered || action.activeFocus ? root.edge : "transparent"
            border.color: action.activeFocus ? root.vermilion : root.edge
        }
        contentItem: Text {
            text: action.text
            color: root.ink
            font: action.font
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        Keys.onReturnPressed: clicked()
    }

    ColumnLayout {
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 40
        spacing: 0
        Text {
            Layout.alignment: Qt.AlignRight
            text: Qt.formatTime(root.now, "HH:mm")
            color: root.ink
            font.pixelSize: 56
            font.weight: Font.Light
        }
        Text {
            Layout.alignment: Qt.AlignRight
            text: Qt.formatDate(root.now, Qt.locale(), Locale.LongFormat)
            color: root.muted
            font.pixelSize: 16
        }
    }

    ColumnLayout {
        anchors.centerIn: parent
        width: 340
        spacing: 12

        Image {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 280
            Layout.preferredHeight: 160
            Layout.bottomMargin: 20
            source: "logo.png"
            fillMode: Image.PreserveAspectFit
        }
        Choice {
            id: users
            Layout.fillWidth: true
            model: userModel
            textRole: "name"
            currentIndex: userModel.lastIndex
            onActivated: password.forceActiveFocus()
        }
        TextField {
            id: password
            Layout.fillWidth: true
            implicitHeight: 40
            leftPadding: 14
            focus: true
            echoMode: TextInput.Password
            placeholderText: "Password"
            placeholderTextColor: root.muted
            color: root.ink
            font.pixelSize: 15
            background: Field { border.color: password.activeFocus ? root.vermilion : root.edge }
            onAccepted: root.login()
        }
        Button {
            id: submit
            Layout.fillWidth: true
            implicitHeight: 42
            text: "Log in"
            onClicked: root.login()
            Keys.onReturnPressed: root.login()
            background: Rectangle {
                radius: 8
                color: submit.down || submit.hovered ? Qt.darker(root.vermilion, 1.12) : root.vermilion
                border.width: submit.activeFocus ? 2 : 0
                border.color: root.ink
            }
            contentItem: Text {
                text: submit.text
                color: root.color
                font.pixelSize: 15
                font.bold: true
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
        }
        Text {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            horizontalAlignment: Text.AlignHCenter
            text: keyboard.capsLock ? "Caps Lock is on" : root.message
            color: root.vermilion
            font.pixelSize: 14
        }
    }

    RowLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 40
        spacing: 12
        Choice {
            id: sessions
            Layout.preferredWidth: 240
            model: sessionModel
            textRole: "name"
            currentIndex: sessionModel.lastIndex
        }
        Choice {
            id: layouts
            Layout.preferredWidth: 200
            visible: keyboard.layouts.length > 1
            model: keyboard.layouts
            textRole: "longName"
            currentIndex: keyboard.currentLayout
            onActivated: index => keyboard.currentLayout = index
        }
        Item { Layout.fillWidth: true }
        Action { text: "Sleep"; visible: sddm.canSuspend; onClicked: sddm.suspend() }
        Action { text: "Restart"; visible: sddm.canReboot; onClicked: sddm.reboot() }
        Action { text: "Shut down"; visible: sddm.canPowerOff; onClicked: sddm.powerOff() }
    }

    Component.onCompleted: password.forceActiveFocus()
}
