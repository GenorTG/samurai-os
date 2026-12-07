import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

// The browser that opens links, and passkeys (samurai browser / samurai passkeys).
Kirigami.ScrollablePage {
    id: page

    property var browsers: []
    property var current: null          // {desktop, from}
    property var passkeys: null         // samurai passkeys status --json
    property string message: ""

    readonly property var win: applicationWindow()

    function reload() {
        Backend.query(["browser", "list", "--json"], (code, out, err) => {
            browsers = win.parse(out) || []
        })
        Backend.query(["browser", "default", "--json"], (code, out, err) => {
            current = win.parse(out)
        })
        Backend.query(["passkeys", "status", "--json"], (code, out, err) => {
            passkeys = win.parse(out)
        })
    }
    // the account's own default: the CLI as the user, no root
    function setDefault(desktop) {
        Backend.query(["browser", "default", desktop], (code, out, err) => {
            message = (code === 0 ? out : err).trim()
            reload()
        })
    }

    title: "Web & sign-in"
    actions: Kirigami.Action {
        text: "Refresh"
        icon.name: "view-refresh"
        onTriggered: page.reload()
    }
    Component.onCompleted: reload()

    ColumnLayout {
        spacing: Kirigami.Units.largeSpacing

        Card {
            heading: "Default browser"
            QQC2.Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: "Opens links from every app (http, https and web pages)."
            }
            RowLayout {
                spacing: Kirigami.Units.largeSpacing
                QQC2.ComboBox {
                    id: browserBox
                    objectName: "defaultBrowser"
                    Layout.preferredWidth: Kirigami.Units.gridUnit * 16
                    model: page.browsers.map(b => b.name)
                    currentIndex: page.current && page.current.desktop
                        ? page.browsers.findIndex(b => b.desktop === page.current.desktop) : -1
                    displayText: currentIndex < 0 ? "None chosen" : currentText
                    onActivated: at => page.setDefault(page.browsers[at].desktop)
                }
                QQC2.Button {
                    text: "Also for new accounts"
                    icon.name: "system-users"
                    enabled: browserBox.currentIndex >= 0
                    onClicked: win.confirmRun("web", {
                        title: "Default browser for new accounts",
                        message: page.browsers[browserBox.currentIndex].name
                            + " opens links for accounts created later and accounts that never chose.",
                        confirmText: "Apply",
                        steps: [{ title: "Default browser for new accounts", verb: "browser-system",
                                  args: [page.browsers[browserBox.currentIndex].desktop] }]
                    })
                }
            }
            QQC2.Label {
                visible: page.current !== null
                color: Kirigami.Theme.disabledTextColor
                text: page.current && page.current.desktop ? "Now: " + page.current.desktop + " (" + page.current.from + ")"
                                                          : "No browser chosen: the desktop takes the first one by name."
            }
            QQC2.Label {
                visible: page.message !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: page.message
            }
        }

        Card {
            heading: "Passkeys"
            QQC2.Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: "Sign in to websites without a password or codes. A passkey can live in this "
                    + "computer's TPM (confirmed with your account password), on a security key, on "
                    + "your phone or in a password manager."
            }
            GridLayout {
                columns: 2
                columnSpacing: Kirigami.Units.largeSpacing
                visible: page.passkeys !== null
                QQC2.Label { text: "This computer (TPM)" }
                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: !page.passkeys ? "" : !page.passkeys.tpm2 ? "Not possible: no TPM 2.0"
                        : page.passkeys.active ? "On (your password confirms each sign-in)"
                        : page.passkeys.installed ? "Off" : "Available, not set up"
                }
                QQC2.Label { text: "Security keys" }
                QQC2.Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: !page.passkeys ? "" : (page.passkeys.security_keys.filter(k => k.toLowerCase().indexOf("passkey") < 0).join(", ")
                          || "None plugged in (they work as soon as they are)")
                }
                QQC2.Label { text: "Phone (QR + Bluetooth)" }
                QQC2.Label {
                    text: !page.passkeys ? "" : page.passkeys.bluetooth ? "In Chromium" : "No Bluetooth adapter"
                }
                QQC2.Label { text: "Fingerprint" }
                QQC2.Label {
                    text: !page.passkeys ? "" : !page.passkeys.fingerprint_reader ? "No reader"
                        : page.passkeys.fprintd ? "Reader ready" : "Reader found, fprintd not installed"
                }
                QQC2.Label { text: "Password managers" }
                QQC2.Label {
                    text: !page.passkeys ? "" : (page.passkeys.password_managers.join(", ") || "None (see Applications: KeePassXC, Bitwarden)")
                }
            }
            RowLayout {
                visible: page.passkeys !== null && page.passkeys.tpm2
                QQC2.Button {
                    text: "Turn on passkeys in the TPM"
                    icon.name: "security-high"
                    visible: page.passkeys !== null && !page.passkeys.active
                    onClicked: win.confirmRun("web", {
                        title: "Passkeys in the TPM",
                        message: "Installs samurai-passkeys if needed and starts it for your account. "
                            + "Websites then offer it as a security key in Firefox and Chromium; every "
                            + "registration and sign-in asks for your account password.",
                        confirmText: "Turn on",
                        steps: [{ title: "Turn on passkeys in the TPM", verb: "passkeys-setup", args: [] }]
                    })
                }
                QQC2.Button {
                    text: "Turn off"
                    visible: page.passkeys !== null && page.passkeys.active
                    onClicked: win.confirmRun("web", {
                        title: "Turn off passkeys in the TPM",
                        message: "Stored passkeys are kept and work again when you turn it back on.",
                        confirmText: "Turn off",
                        steps: [{ title: "Turn off passkeys in the TPM", verb: "passkeys-off", args: [] }]
                    })
                }
            }
        }
    }
    Connections {
        target: Backend
        function onFinished(tag, exitCode, output) { if (tag === "web") page.reload() }
    }
}
