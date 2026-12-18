// Network and firewall: what is listening, whether the firewall (firewalld) is on, and the
// presets and ports it lets through. Changes are helper verbs; the CLI validates ports again.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property var net: null
    property var zones: []
    property var presets: []
    property bool loading: false
    property string errorText: ""
    property string firewallNote: ""

    readonly property var win: applicationWindow()
    readonly property string state: net ? net.firewalld : "unknown"
    readonly property var exposed: net ? net.listening.filter(l => l.exposed) : []
    readonly property var local: net ? net.listening.filter(l => !l.exposed) : []

    function reload() {
        loading = true
        win.readSystem("net-listening", ["firewall", "listening", "--json"], (code, out, err) => {
            loading = false
            net = win.parse(out)
            errorText = net ? "" : "Could not list the listening ports: " + err
        })
        win.readSystem("firewall-status", ["firewall", "status", "--json"], (code, out, err) => {
            const data = win.parse(out)
            zones = data ? data.zones : []
            firewallNote = data ? "" : (err || "").trim()
        })
        win.readSystem("firewall-presets", ["firewall", "presets", "--json"], (code, out) => {
            const data = win.parse(out)
            presets = data ? data.presets : []
        })
    }
    function power(on) {
        win.confirmRun("network", {
            title: on ? "Turn the firewall on" : "Turn the firewall off",
            message: on ? "Starts firewalld now and at every boot. Incoming connections are limited to what the zones allow."
                        : "Stops firewalld now and at boot. Every program that listens will accept connections from the network.",
            confirmText: on ? "Turn on" : "Turn off",
            destructive: !on,
            steps: [{ title: on ? "Turn the firewall on" : "Turn the firewall off",
                      verb: on ? "firewall-enable" : "firewall-disable", args: [] }]
        })
    }
    function change(open, what, label) {
        win.confirmRun("network", {
            title: (open ? "Allow " : "Stop allowing ") + label,
            message: open ? "Opens the firewall for " + label + " in the default zone, now and after reboot."
                          : "Closes " + label + " in the default zone, now and after reboot.",
            confirmText: open ? "Allow" : "Close",
            destructive: false,
            steps: [{ title: (open ? "Allow " : "Close ") + label, verb: open ? "firewall-open" : "firewall-close", args: [what] }]
        })
    }

    title: "Network & firewall"
    actions: Kirigami.Action {
        text: "Refresh"
        icon.name: "view-refresh"
        enabled: !page.loading
        onTriggered: page.reload()
    }
    Component.onCompleted: reload()

    Connections {
        target: Backend
        function onFinished(tag, exitCode, output) {
            page.reload()
        }
    }

    PageBody {
        loading: page.loading
        errorText: page.errorText

        Card {
            heading: "Firewall"
            visible: page.net !== null
            Badge {
                text: page.state === "active" ? "on" : page.state === "inactive" ? "off" : "not installed"
                kind: page.state === "active" ? "positive" : "negative"
            }
            WLabel {
                text: page.state === "active"
                    ? "firewalld is running. Programs that listen are only reachable as far as the zones allow."
                    : page.state === "inactive" ? "firewalld is installed but stopped: everything that listens can be reached from the network."
                    : "firewalld is not installed (pacman -S firewalld)."
                opacity: 0.8
            }
            RowLayout {
                spacing: Washi.s3
                WButton {
                    text: "Turn on…"
                    kind: "primary"
                    visible: page.state === "inactive"
                    enabled: !Backend.busy
                    onClicked: page.power(true)
                }
                WButton {
                    text: "Turn off…"
                    visible: page.state === "active"
                    enabled: !Backend.busy
                    onClicked: page.power(false)
                }
            }
            WNotice {
                visible: page.firewallNote !== ""
                kind: "warning"
                text: page.win.escapeHtml(page.firewallNote)
            }
        }

        Card {
            heading: "Allow through the firewall"
            visible: page.state === "active"
            Repeater {
                model: page.presets
                ActionRow {
                    id: presetRow
                    required property var modelData
                    readonly property bool open: page.zones.some(z => z.default && modelData.services.every(s => z.services.includes(s)))
                    title: modelData.title + (open ? "  (allowed)" : "")
                    text: modelData.available ? modelData.ports + (modelData.warning !== "" ? " · " + modelData.warning : "") : "unavailable until firewalld knows this service"
                    buttonText: open ? "Close…" : "Allow…"
                    enabled: modelData.available
                    onClicked: page.change(!open, modelData.name, modelData.title)
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                WField {
                    id: port
                    Layout.fillWidth: true
                    placeholderText: "A port such as 8080/tcp or 1714-1764/udp"
                }
                WButton {
                    text: "Allow…"
                    enabled: !Backend.busy && /^[0-9]+(-[0-9]+)?\/(tcp|udp)$/.test(port.text)
                    onClicked: page.change(true, port.text, port.text)
                }
                WButton {
                    text: "Close…"
                    enabled: !Backend.busy && /^[0-9]+(-[0-9]+)?\/(tcp|udp)$/.test(port.text)
                    onClicked: page.change(false, port.text, port.text)
                }
            }
            Repeater {
                model: page.zones.filter(z => z.default)
                Plain {
                    required property var modelData
                    text: "Zone " + modelData.name + " (default) allows: " + (modelData.services.concat(modelData.ports).join(", ") || "nothing")
                    opacity: 0.8
                }
            }
        }

        Card {
            heading: "Reachable from the network (" + page.exposed.length + ")"
            visible: page.net !== null
            WLabel {
                visible: page.exposed.length === 0
                text: "Nothing listens on a network address."
                opacity: 0.7
            }
            Repeater {
                model: page.exposed
                Plain {
                    required property var modelData
                    text: modelData.proto + " " + modelData.port + " · " + modelData.address
                        + (modelData.process !== "" ? " · " + modelData.process : "")
                    font.family: "monospace"
                }
            }
        }

        Card {
            heading: "This computer only (" + page.local.length + ")"
            visible: page.net !== null && page.local.length > 0
            Repeater {
                model: page.local
                Plain {
                    required property var modelData
                    text: modelData.proto + " " + modelData.port + " · " + modelData.address
                        + (modelData.process !== "" ? " · " + modelData.process : "")
                    font.family: "monospace"
                    opacity: 0.8
                }
            }
        }
    }
}
