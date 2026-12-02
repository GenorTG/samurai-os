import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

PageBody {
    Notice {
        visible: installer.choices.desktop === "none"
        kind: "warning"
        text: "Gaming needs a desktop: nothing from this page will be installed."
    }
    Choice {
        enabled: installer.choices.desktop !== "none"
        label: "Set this computer up for gaming"
        text: "Installs the launchers, tools and compatibility layers you tick below."
        checked: installer.choices.gaming_enabled
        onPicked: on => installer.choices.gaming_enabled = on
    }
    GridLayout {
        Layout.fillWidth: true
        columns: 2
        columnSpacing: Theme.s2
        rowSpacing: Theme.s2
        enabled: installer.choices.gaming_enabled && installer.choices.desktop !== "none"
        Repeater {
            model: window.options.gaming
            delegate: Choice {
                required property var modelData
                Layout.preferredWidth: 10
                Layout.fillHeight: true
                Layout.alignment: Qt.AlignTop
                label: modelData.name
                text: modelData.text
                checked: installer.choices[modelData.id]
                onPicked: on => installer.choices[modelData.id] = on
            }
        }
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
