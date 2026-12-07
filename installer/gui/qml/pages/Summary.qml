import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

PageBody {
    id: page
    property string saveMessage: ""
    readonly property var disk: installer.summary.disk ?? ({})
    readonly property var rows: {
        installer.revision
        installer.summary
        const c = installer.choices
        const on = list => list.length ? list.join(", ") : "none"
        const gaming = c.gaming_enabled && c.desktop !== "none"
                       ? window.options.gaming.filter(g => c[g.id]).map(g => g.name).join(", ") : "off"
        return [
            ["Computer", 1, c.hostname + "  ·  " + c.timezone + "  ·  " + c.locale + "  ·  keyboard " + c.keyboard],
            ["User", 3, c.username + "  ·  shell " + c.shell + "  ·  root locked"],
            ["Kernels", 4, c.kernels.join(", ") + "  (default: " + c.default_kernel + ")"],
            ["Bootloader", 5, c.bootloader + "  ·  boot screen " + (c.boot_splash && c.desktop !== "none" ? "on" : "off")],
            ["Desktop", 6, c.desktop === "kde" ? "KDE Plasma, Breeze Dark, widgets "
                        + (c.monitor_widgets ? "on" : "off") + ", reduced effects "
                        + (c.reduced_effects ? "on" : "off") : c.desktop],
            ["Graphics", 7, "NVIDIA driver: " + c.nvidia + "  ·  CUDA "
                        + (c.cuda && window.facts.gpus.some(g => g.cuda)
                           && (c.nvidia === "yes" || (c.nvidia === "auto" && !window.facts.gpus.some(g => g.legacy)))
                           ? "on (about 4 GB)" : "off")],
            ["Gaming", 8, gaming],
            ["Development", 9, "Python: " + on(c.python) + "  ·  conda: " + c.conda + "  ·  Docker: " + c.docker
                            + "  ·  AI tools: " + on(c.ai_clis) + (c.ollama ? "  ·  Ollama" : "")],
            ["Browsers", 10, c.desktop === "none" ? "none" : on(c.browsers)
                + (c.desktop !== "none" && c.browsers.length > 0 ? "  (default: " + c.default_browser + ")" : "")],
            ["Applications", 10, on(installer.summary.apps ?? c.apps)],
            ["Network", 11, "Firewall: " + c.firewall + "  ·  Tailscale " + (c.tailscale ? "on" : "off")
                        + "  ·  SSH " + (c.ssh_server ? "on" : "off") + "  ·  proxy " + c.reverse_proxy],
        ].concat(c.arch_mirror === "auto" ? [] : [["Package mirror", -1, c.arch_mirror + "  (from the loaded profile)"]])
    }

    Heading {
        text: "Disk: " + (page.disk.path ?? "?") + "  —  " + (page.disk.size ?? "") + "  "
              + (page.disk.model ?? "")
    }
    LayoutBar { title: "Now"; states: false; segments: installer.summary.plan?.before ?? [] }
    LayoutBar { title: "After the install"; segments: installer.summary.plan?.layout ?? [] }
    DiskPlan { plan: installer.summary.plan ?? ({}) }
    Card {
        padding: Theme.s2
        spacing: 0
        Repeater {
            model: page.rows
            delegate: ColumnLayout {
                id: line
                required property var modelData
                required property int index
                Layout.fillWidth: true
                spacing: 0
                Rectangle {
                    visible: line.index > 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Theme.border
                    opacity: 0.6
                }
                RowLayout {
                    Layout.fillWidth: true
                    Layout.margins: Theme.s2
                    spacing: Theme.s3
                    PlainLabel {
                        Layout.preferredWidth: 120
                        Layout.alignment: Qt.AlignTop
                        text: line.modelData[0]
                        font.bold: true
                    }
                    PlainLabel {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignTop
                        text: line.modelData[2]
                        color: Theme.muted
                    }
                    Button {
                        visible: line.modelData[1] >= 0
                        Layout.alignment: Qt.AlignTop
                        text: "Change"
                        flat: true
                        onClicked: window.go(line.modelData[1])
                    }
                }
            }
        }
    }
    Notice {
        visible: (installer.summary.error ?? "") !== ""
        kind: "danger"
        title: "This setup cannot be installed"
        text: installer.summary.error ?? ""
    }
    Notice {
        visible: (installer.summary.notes ?? []).length > 0
        title: "Please note"
        text: (installer.summary.notes ?? []).join("\n")
    }
    Notice {
        visible: (installer.summary.deferred ?? []).length > 0
        kind: "warning"
        title: "Installs after the first boot (needs network)"
        text: (installer.summary.deferred ?? []).map(d => d.id + ":  " + d.command).join("\n")
    }
    CheckBox {
        id: details
        text: "Show all " + (installer.summary.count ?? 0) + " selected packages (plus the base system)"
    }
    Repeater {
        model: details.checked ? (installer.summary.groups ?? []) : []
        delegate: PlainLabel {
            required property var modelData
            Layout.fillWidth: true
            text: modelData.name + ": " + modelData.packages
            opacity: 0.8
        }
    }

    Heading { text: "Save this setup" }
    PlainLabel {
        Layout.fillWidth: true
        text: "Keep these answers (without passwords) to reuse them on another computer."
        color: Theme.muted
    }
    RowLayout {
        Layout.fillWidth: true
        TextField { id: path; Layout.fillWidth: true; text: installer.defaultProfilePath }
        Button {
            text: "Save profile"
            icon.name: "document-save"
            onClicked: page.saveMessage = installer.saveProfile(path.text)
        }
    }
    PlainLabel { Layout.fillWidth: true; visible: text !== ""; text: page.saveMessage }
    Item { Layout.preferredHeight: 8 }
}
