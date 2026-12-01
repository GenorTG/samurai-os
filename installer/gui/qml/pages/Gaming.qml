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
    CheckBox {
        enabled: installer.choices.desktop !== "none"
        text: "Set this computer up for gaming"
        checked: installer.choices.gaming_enabled
        onClicked: {
            installer.choices.gaming_enabled = checked
            checked = Qt.binding(() => installer.choices.gaming_enabled)
        }
    }
    ColumnLayout {
        Layout.fillWidth: true
        spacing: 10
        enabled: installer.choices.gaming_enabled && installer.choices.desktop !== "none"
        Repeater {
            model: window.options.gamingGroups
            delegate: ColumnLayout {
                id: section
                required property var modelData
                Layout.fillWidth: true
                spacing: 6
                Heading { text: section.modelData.title }
                GridLayout {
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: 16
                    uniformCellWidths: true
                    Repeater {
                        model: window.options.gaming.filter(
                                   g => section.modelData.ids.indexOf(g.id) >= 0)
                        delegate: Choice {
                            required property var modelData
                            Layout.preferredWidth: 10
                            Layout.alignment: Qt.AlignTop
                            label: modelData.name
                            text: modelData.text
                            checked: installer.choices[modelData.id]
                            onToggled: on => installer.choices[modelData.id] = on
                        }
                    }
                }
            }
        }
    }
    PlainLabel {
        Layout.fillWidth: true
        text: "More launchers and tools (Lutris, Bottles, ProtonUp-Qt) are on the Applications page."
        opacity: 0.75
    }
}
