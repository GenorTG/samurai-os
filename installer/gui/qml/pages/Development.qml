import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

PageBody {
    readonly property var aiClis: window.facts.apps.filter(a => a.category === "ai-cli")

    Heading { text: "Python" }
    Card {
        spacing: Theme.s2
        PlainLabel {
            Layout.fillWidth: true
            text: "Python 3.14 is the system Python. Tick extra versions to have them ready; others can be fetched later with uv."
            color: Theme.muted
        }
        Flow {
            Layout.fillWidth: true
            spacing: Theme.s4
            Repeater {
                model: window.options.pythons
                delegate: CheckBox {
                    required property string modelData
                    text: "Python " + modelData
                    checked: installer.choices.python.indexOf(modelData) >= 0
                    onClicked: {
                        installer.toggle("python", modelData, checked)
                        checked = Qt.binding(() => installer.choices.python.indexOf(modelData) >= 0)
                    }
                }
            }
        }
    }

    Heading { text: "Docker and containers" }
    Repeater {
        model: window.options.docker
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            badge: modelData.id === "group" ? "Default" : ""
            checked: installer.choices.docker === modelData.id
            onPicked: installer.choices.docker = modelData.id
        }
    }

    Heading { text: "Conda" }
    Repeater {
        model: window.options.conda
        delegate: Choice {
            required property var modelData
            exclusive: true
            label: modelData.name
            text: modelData.text
            badge: modelData.id === "miniforge" ? "Default" : ""
            checked: installer.choices.conda === modelData.id
            onPicked: installer.choices.conda = modelData.id
        }
    }

    Heading { text: "Local AI" }
    Choice {
        label: "Ollama"
        text: installer.offlineInstall ? "Installs after the first boot (needs network)."
                                       : "Run language models on this computer."
        checked: installer.choices.ollama
        onPicked: on => installer.choices.ollama = on
    }

    Heading { text: "AI command-line tools" }
    PlainLabel {
        Layout.fillWidth: true
        text: "Terminal tools. Desktop editors such as Cursor IDE and Code - OSS are on the "
              + "Applications page."
        color: Theme.muted
    }
    PlainLabel {
        Layout.fillWidth: true
        visible: installer.offlineInstall
        text: "These need a network: they install after the first boot."
        color: Theme.muted
    }
    GridLayout {
        Layout.fillWidth: true
        columns: 2
        columnSpacing: Theme.s2
        rowSpacing: Theme.s2
        Repeater {
            model: aiClis
            delegate: Choice {
                required property var modelData
                Layout.preferredWidth: 10
                label: modelData.name
                checked: installer.choices.ai_clis.indexOf(modelData.id) >= 0
                onPicked: on => installer.toggle("ai_clis", modelData.id, on)
            }
        }
    }
    Item { Layout.preferredHeight: Theme.s4 }
}
