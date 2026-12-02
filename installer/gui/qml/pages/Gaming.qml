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
    ColumnLayout {
        Layout.fillWidth: true
        spacing: Theme.s2
        enabled: installer.choices.gaming_enabled && installer.choices.desktop !== "none"
        Repeater {
            model: window.options.gamingGroups
            delegate: ColumnLayout {
                id: section
                required property var modelData
                Layout.fillWidth: true
                spacing: Theme.s2
                Heading { text: section.modelData.title }
                GridLayout {
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: Theme.s2
                    rowSpacing: Theme.s2
                    Repeater {
                        model: window.options.gaming.filter(g => section.modelData.ids.indexOf(g.id) >= 0)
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
            }
        }
    }
    PlainLabel {
        Layout.fillWidth: true
        text: "More launchers and tools (Lutris, Bottles, ProtonUp-Qt) are on the Applications page."
        color: Theme.muted
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
