import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

PageBody {
    function activate() { name.forceActiveFocus() }

    Card {
        spacing: Theme.s2
        PlainLabel { text: "Your name for logging in"; font.bold: true }
        TextField {
            id: name
            Layout.fillWidth: true
            maximumLength: 32
            inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
            placeholderText: "lowercase letters, e.g. alex"
            text: installer.choices.username
            onTextEdited: installer.choices.username = text
        }
        PlainLabel { text: "Password"; font.bold: true; topPadding: Theme.s2 }
        TextField {
            id: pass
            Layout.fillWidth: true
            echoMode: reveal.checked ? TextInput.Normal : TextInput.Password
            inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            placeholderText: "At least 6 characters"
            onTextChanged: installer.setPassword(text, repeat.text)
        }
        PlainLabel { text: "Password again"; font.bold: true }
        TextField {
            id: repeat
            Layout.fillWidth: true
            echoMode: pass.echoMode
            inputMethodHints: pass.inputMethodHints
            onTextChanged: installer.setPassword(pass.text, text)
        }
        CheckBox { id: reveal; text: "Show password" }
        PlainLabel { text: "Computer name"; font.bold: true; topPadding: Theme.s2 }
        TextField {
            Layout.fillWidth: true
            maximumLength: 63
            inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
            text: installer.choices.hostname
            onTextEdited: installer.choices.hostname = text
        }
        PlainLabel {
            Layout.fillWidth: true
            color: Theme.muted
            font.pointSize: Theme.fsCaption + 0.5
            text: "This account is the administrator (sudo). The root account stays locked."
        }
    }

    Heading { text: "Terminal shell" }
    Repeater {
        model: window.options.shells
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            badge: modelData.id === "fish" ? "Default" : ""
            checked: installer.choices.shell === modelData.id
            onPicked: installer.choices.shell = modelData.id
        }
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
