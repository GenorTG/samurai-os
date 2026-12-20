// Tailscale: this machine and the tailnet, what is reachable over Tailscale, and the `tailscale
// serve` entries. Everything comes from `samurai tailscale`. Serve runs as the user (never root);
// only reading other users' process names and giving the account the operator right go through
// the helper. Refreshed on open and on the button, never on a timer.
import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property var net: null          // status --json
    property var entries: []
    property bool funnel: false
    property var listening: []
    property var conflicts: ({})    // port -> warning text
    property bool loading: false
    property string errorText: ""
    property string serveError: ""

    readonly property var win: applicationWindow()
    readonly property bool running: net !== null && net.state === "Running"
    readonly property bool hasCerts: net !== null && (net.cert_domains || []).length > 0
    readonly property var reachable: listening.filter(l => l.tailnet)
    readonly property var local: listening.filter(l => !l.tailnet)

    function reload() {
        loading = true
        Backend.query(["tailscale", "status", "--json"], (code, out, err) => {
            loading = false
            net = win.parse(out)
            errorText = net ? "" : "Could not read Tailscale: " + err
        })
        Backend.query(["tailscale", "serve", "list", "--json"], (code, out, err) => {
            const data = win.parse(out)
            entries = data ? data.entries : []
            funnel = data ? data.funnel : false
            serveError = data ? "" : (err || "").trim()
        })
        win.readSystem("tailscale-listening", ["tailscale", "listening", "--json"], (code, out) => {
            const data = win.parse(out)
            listening = data ? data.listening : []
            conflicts = data ? data.conflicts : ({})
        })
    }
    function validPort(text) {
        return /^[1-9][0-9]{0,4}$/.test(text) && Number(text) <= 65535
    }
    function add(https, to) {
        const warning = conflicts[https] || ""
        win.confirmRun("tailscale", {
            title: "Publish on the tailnet",
            message: "https://" + net.self.dns + (https === "443" ? "" : ":" + https)
                + " will lead to http://127.0.0.1:" + to + " for your tailnet only. Other entries stay."
                + (warning !== "" ? "\n\n" + warning : ""),
            confirmText: "Publish",
            steps: [{ title: "Add serve entry", cli: ["tailscale", "serve", "add", "--https", https, "--to", to] }]
        })
    }
    function remove(entry) {
        const flag = { "https": "--https", "http": "--http", "tcp": "--tcp", "tls-tcp": "--tls-tcp" }[entry.kind]
        let args = ["tailscale", "serve", "remove", flag, String(entry.port)]
        if (entry.path !== "") {
            args = args.concat(["--path", entry.path])
        }
        win.confirmRun("tailscale", {
            title: "Stop publishing",
            message: entry.url + " stops answering. Other entries stay.",
            confirmText: "Remove",
            destructive: true,
            steps: [{ title: "Remove serve entry", cli: args }]
        })
    }
    function allowAccount() {
        win.confirmRun("tailscale", {
            title: "Let your account manage Tailscale",
            message: "Sets " + net.user + " as the Tailscale operator. Your account (and every program "
                + "running as you) can then change serve and other Tailscale settings without a password."
                + (net.operator !== "" ? " This replaces the current operator, " + net.operator + "." : ""),
            confirmText: "Allow",
            steps: [{ title: "Set the Tailscale operator", verb: "tailscale-operator", args: [] }]
        })
    }

    title: "Tailscale"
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
            if (tag === "tailscale") {
                page.reload()
            }
        }
    }

    PageBody {
        loading: page.loading
        errorText: page.errorText

        WNotice {
            visible: page.funnel
            kind: "warning"
            text: "Funnel is on: an entry below marked PUBLIC is open to the whole internet. Remove it to close it."
        }
        WNotice {
            visible: page.net !== null && !page.net.installed
            text: "Tailscale is not installed (Applications, or pacman -S tailscale)."
        }

        Card {
            heading: "This computer"
            visible: page.net !== null && page.net.installed
            Badge {
                text: !page.net ? "" : page.running ? "connected" : page.net.state
                kind: page.running ? "positive" : "negative"
            }
            Plain {
                visible: page.running
                text: page.running ? page.net.self.name + "  ·  " + page.net.self.dns + "\n"
                    + page.net.self.ips.join("  ·  ") + "\nTailscale " + page.net.version : ""
            }
            Plain {
                visible: page.net !== null && !page.running
                text: "Not connected. Sign in or start it with: tailscale up (service: tailscaled)."
            }
            Plain {
                visible: page.running
                text: page.hasCerts ? "HTTPS certificates: enabled for " + page.net.cert_domains.join(", ")
                    + ". serve gets and renews them itself; there are no key files to look after."
                    : "HTTPS certificates are not enabled for this tailnet. Open login.tailscale.com/admin/dns, "
                    + "turn on MagicDNS and HTTPS Certificates, then press Refresh. "
                    + "(Machine names then appear in public certificate logs.)"
            }
        }

        Card {
            heading: "Serve: published on your tailnet (" + page.entries.length + ")"
            visible: page.running
            WNotice {
                visible: page.serveError !== ""
                kind: "error"
                text: page.win.escapeHtml(page.serveError)
            }
            Plain {
                visible: page.entries.length === 0 && page.serveError === ""
                text: "Nothing is published."
                opacity: 0.7
            }
            Repeater {
                model: page.entries
                ActionRow {
                    id: entryRow
                    required property var modelData
                    title: modelData.url + (modelData.funnel ? "  (PUBLIC)" : "")
                    text: "to " + modelData.target
                        + (modelData.owner === "node" ? ""
                           : modelData.owner === "foreground" ? "  ·  held by a running tailscale command"
                           : "  ·  " + modelData.owner)
                    buttonText: "Remove…"
                    enabled: modelData.owner === "node" && page.net !== null && page.net.can_serve
                    onClicked: page.remove(modelData)
                }
            }
            WNotice {
                visible: page.net !== null && page.net.installed && !page.net.can_serve
                text: "Your account may not change serve yet."
            }
            WButton {
                text: "Allow my account…"
                kind: "primary"
                visible: page.net !== null && page.net.installed && !page.net.can_serve
                enabled: !Backend.busy
                onClicked: page.allowAccount()
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                WField {
                    id: httpsPort
                    objectName: "httpsPort"
                    Layout.fillWidth: true
                    placeholderText: "HTTPS port (443, 8443, …)"
                }
                WField {
                    id: localPort
                    objectName: "localPort"
                    Layout.fillWidth: true
                    placeholderText: "Local port on 127.0.0.1"
                }
                WButton {
                    text: "Publish…"
                    enabled: !Backend.busy && page.hasCerts && page.net.can_serve
                             && page.validPort(httpsPort.text) && page.validPort(localPort.text)
                    onClicked: page.add(httpsPort.text, localPort.text)
                }
            }
            WNotice {
                visible: (page.conflicts[httpsPort.text] || "") !== ""
                kind: "warning"
                text: page.win.escapeHtml(page.conflicts[httpsPort.text] || "")
            }
        }

        Card {
            heading: "Reachable over Tailscale (" + page.reachable.length + ")"
            visible: page.running
            Plain {
                text: "TCP ports listening on the Tailscale address or on every address. The firewall and "
                    + "your tailnet's access rules still apply."
                opacity: 0.7
            }
            Repeater {
                model: page.reachable
                Plain {
                    required property var modelData
                    text: modelData.port + "  ·  " + modelData.address
                        + (modelData.process !== "" ? "  ·  " + modelData.process : "")
                    font.family: Washi.monoFamily
                }
            }
        }

        Card {
            heading: "This computer only (" + page.local.length + ")"
            visible: page.running && page.local.length > 0
            Plain {
                text: "Listening on 127.0.0.1: not reachable from the tailnet unless you publish it."
                opacity: 0.7
            }
            Repeater {
                model: page.local
                ActionRow {
                    id: localRow
                    required property var modelData
                    title: modelData.port + (modelData.process !== "" ? "  ·  " + modelData.process : "")
                    text: modelData.address
                    buttonText: "Use"
                    onClicked: {
                        localPort.text = String(modelData.port)
                        httpsPort.text = String(modelData.port)
                        page.flickable.contentY = 0
                        httpsPort.forceActiveFocus()
                    }
                }
            }
        }

        Card {
            heading: "Tailnet devices (" + (page.running ? page.net.devices.length : 0) + ")"
            visible: page.running
            Repeater {
                model: page.running ? page.net.devices : []
                RowLayout {
                    id: deviceRow
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: Washi.s3
                    Badge {
                        text: deviceRow.modelData.online ? "online" : "offline"
                        kind: deviceRow.modelData.online ? "positive" : "neutral"
                        Layout.preferredWidth: Washi.minTarget * 2
                    }
                    Plain {
                        text: deviceRow.modelData.name + "  ·  " + deviceRow.modelData.os + "  ·  "
                            + deviceRow.modelData.ips.join(", ")
                            + (deviceRow.modelData.last_seen !== ""
                               ? "  ·  last seen " + deviceRow.modelData.last_seen.slice(0, 16).replace("T", " ") + " UTC" : "")
                    }
                }
            }
        }
    }
}
