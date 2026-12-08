// Migration prep wizard (docs/MIGRATION.md, "Decided flow"): a client of
// `samurai migrate scan | answers | prep fetch | prep disks | prep usb`. No migration logic here.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    readonly property var win: applicationWindow()
    readonly property string dir: Backend.migrateDir()
    readonly property string answersPath: dir + "/answers.toml"

    property var inventory: null
    property bool scanning: false
    property string errorText: ""
    // item id -> checked, for items whose state differs from the scan's default
    property var picked: ({})
    property string desktop: "samurai"
    property bool encrypt: false
    property bool backupConfirmed: false
    property string answersSaved: ""
    property string isoPath: ""
    property var disks: []

    readonly property var choosable: inventory
        ? inventory.items.filter(i => i.how !== "info") : []

    function isOn(item) {
        return picked[item.id] !== undefined ? picked[item.id] : item.default_on
    }
    function setOn(item, on) {
        const p = Object.assign({}, picked)
        if (on === item.default_on) {
            delete p[item.id]
        } else {
            p[item.id] = on
        }
        picked = p
        answersSaved = ""
    }

    function scan(asRoot) {
        scanning = true
        const done = (code, out, err) => {
            scanning = false
            const data = win.parse(out)
            errorText = data ? "" : "Scan failed: " + err.trim()
            if (data) {
                inventory = data
                picked = {}
                answersSaved = ""
            }
        }
        if (asRoot) {
            win.readSystem("migrate-scan", null, done)
        } else {
            Backend.query(["migrate", "scan", "--json", "--no-sizes"], done)
        }
    }

    /// `samurai migrate answers` arguments for the current choices.
    function answersArgs() {
        const skip = choosable.filter(i => i.default_on && !isOn(i)).map(i => i.id)
        const add = choosable.filter(i => !i.default_on && isOn(i)).map(i => i.id)
        let a = ["migrate", "answers", "--out", answersPath, "--desktop", desktop]
        if (skip.length > 0) {
            a.push("--skip", skip.join(","))
        }
        if (add.length > 0) {
            a.push("--add", add.join(","))
        }
        if (encrypt) {
            a.push("--encryption", "reencrypt-in-place")
            if (backupConfirmed) {
                a.push("--backup-confirmed")
            }
        }
        return a
    }

    function reloadDisks() {
        Backend.query(["migrate", "prep", "disks", "--json"], (code, out, err) => {
            const data = win.parse(out)
            disks = data ? data.disks : []
        })
    }

    title: "Move to Samurai OS"
    actions: Kirigami.Action {
        text: "Scan again"
        icon.name: "view-refresh"
        enabled: !page.scanning
        onTriggered: page.scan(false)
    }
    Component.onCompleted: {
        scan(false)
        reloadDisks()
    }

    Connections {
        target: Backend
        function onFinished(tag, exitCode, output) {
            if (tag === "migrate-answers" && exitCode === 0) {
                page.answersSaved = page.answersPath
            } else if (tag === "migrate-fetch" && exitCode === 0) {
                const m = /verified: (\S+\.iso)/.exec(output)
                if (m) {
                    page.isoPath = m[1]
                }
            } else if (tag === "migrate-usb") {
                page.reloadDisks()
            }
        }
    }

    PageBody {
        loading: page.scanning
        errorText: page.errorText

        Kirigami.InlineMessage {
            Layout.fillWidth: true
            visible: true
            text: "This prepares a USB stick. Nothing on this computer changes until you start "
                + "the stick and confirm the move in the installer. The old system stays one boot "
                + "entry away (\"Old system\") and `samurai migrate rollback` brings it back."
        }

        Card {
            objectName: "migrateScan"
            heading: "1. This system"
            visible: page.inventory !== null

            Plain {
                text: page.inventory ? page.inventory.distro + " on " + page.inventory.host
                    + " · " + page.inventory.root_fs + " · " + page.inventory.bootloader : ""
            }
            Repeater {
                model: page.inventory ? page.inventory.warnings : []
                Kirigami.InlineMessage {
                    required property string modelData
                    Layout.fillWidth: true
                    visible: true
                    type: Kirigami.MessageType.Warning
                    text: modelData
                }
            }
            QQC2.Button {
                text: "Scan as administrator"
                icon.name: "dialog-password"
                enabled: !page.scanning
                onClicked: page.scan(true)
                QQC2.ToolTip.visible: hovered
                QQC2.ToolTip.text: "Sees root-only state too: Tailscale, Docker, network secrets"
            }
        }

        Card {
            heading: "2. What comes along"
            visible: page.inventory !== null

            Repeater {
                model: page.choosable
                // a CheckBox label would render markup from the scan: the text is a Plain beside it
                RowLayout {
                    id: row
                    required property var modelData
                    Layout.fillWidth: true
                    QQC2.CheckBox {
                        objectName: "item:" + row.modelData.id
                        checked: page.isOn(row.modelData)
                        onToggled: page.setOn(row.modelData, checked)
                    }
                    Plain {
                        text: row.modelData.label + "  (" + row.modelData.id + ")"
                        wrapMode: Text.Wrap
                    }
                }
            }
        }

        Card {
            heading: "3. Desktop at login"
            visible: page.inventory !== null

            Plain {
                text: "Both sessions are installed and can be picked at login. \"Your KDE\" keeps "
                    + "your current Plasma settings, panels and widgets."
                opacity: 0.8
            }
            QQC2.RadioButton {
                objectName: "desktopSamurai"
                text: "Samurai desktop (default)"
                checked: page.desktop === "samurai"
                onToggled: if (checked) { page.desktop = "samurai"; page.answersSaved = "" }
            }
            QQC2.RadioButton {
                objectName: "desktopYourKde"
                text: "Your KDE"
                checked: page.desktop === "your-kde"
                onToggled: if (checked) { page.desktop = "your-kde"; page.answersSaved = "" }
            }
        }

        Card {
            heading: "4. Encryption"
            visible: page.inventory !== null

            QQC2.RadioButton {
                text: "Keep the disk unencrypted"
                checked: !page.encrypt
                onToggled: if (checked) { page.encrypt = false; page.answersSaved = "" }
            }
            QQC2.RadioButton {
                text: "Encrypt the whole partition in place (rewrites every used block)"
                checked: page.encrypt
                onToggled: if (checked) { page.encrypt = true; page.answersSaved = "" }
            }
            QQC2.CheckBox {
                visible: page.encrypt
                text: "I have a backup of everything I cannot replace"
                checked: page.backupConfirmed
                onToggled: { page.backupConfirmed = checked; page.answersSaved = "" }
            }
        }

        Card {
            heading: "5. Save the answers"
            visible: page.inventory !== null

            RowLayout {
                QQC2.Button {
                    objectName: "saveAnswers"
                    text: "Save answers"
                    icon.name: "document-save"
                    enabled: !Backend.busy && (!page.encrypt || page.backupConfirmed)
                    onClicked: page.win.run("migrate-answers", [{
                        title: "Write " + page.answersPath, cli: page.answersArgs()
                    }])
                }
                Plain {
                    objectName: "answersState"
                    text: page.answersSaved !== "" ? "Saved: " + page.answersSaved
                                                   : "Not saved yet"
                    opacity: 0.8
                }
            }
        }

        Card {
            heading: "6. Samurai OS image"
            visible: page.inventory !== null

            Plain {
                text: "Downloads the latest release into " + page.dir + ". Its signature and "
                    + "checksum are checked before it is kept."
                opacity: 0.8
            }
            RowLayout {
                QQC2.Button {
                    text: "Download and verify"
                    icon.name: "download"
                    enabled: !Backend.busy
                    onClicked: page.win.run("migrate-fetch", [{
                        title: "Download Samurai OS", capture: true,
                        cli: ["migrate", "prep", "fetch", "--dir", page.dir]
                    }])
                }
                QQC2.TextField {
                    objectName: "isoPath"
                    Layout.fillWidth: true
                    placeholderText: "or the path of a verified .iso"
                    text: page.isoPath
                    onTextEdited: page.isoPath = text.trim()
                }
            }
        }

        Card {
            heading: "7. Write the USB stick"
            visible: page.inventory !== null

            RowLayout {
                QQC2.ComboBox {
                    id: disk
                    objectName: "disk"
                    Layout.fillWidth: true
                    model: page.disks.map(d => d.path + "  " + d.model + "  "
                        + Math.round(d.size / 1e9) + " GB" + (d.refused ? "  (" + d.refused + ")" : ""))
                    // disk models come from the device: never rich text
                    delegate: QQC2.ItemDelegate {
                        id: del
                        required property string modelData
                        required property int index
                        width: ListView.view ? ListView.view.width : implicitWidth
                        highlighted: disk.highlightedIndex === index
                        contentItem: Plain {
                            text: del.modelData
                        }
                    }
                }
                QQC2.Button {
                    text: "Refresh"
                    icon.name: "view-refresh"
                    onClicked: page.reloadDisks()
                }
            }
            Plain {
                visible: page.disks.length === 0
                text: "No USB stick found. Plug one in (at least 4 GB) and press Refresh."
            }
            QQC2.Button {
                objectName: "writeStick"
                readonly property var target: page.disks[disk.currentIndex]
                text: "Write the stick…"
                icon.name: "drive-removable-media"
                enabled: !Backend.busy && page.answersSaved !== "" && page.isoPath !== ""
                         && target !== undefined && !target.refused
                onClicked: page.win.confirmRun("migrate-usb", {
                    title: "Erase " + target.path + "?",
                    message: "Everything on " + target.model + " is lost. It receives the Samurai OS "
                        + "image and a SAMURAI-MIG partition with your answers.",
                    details: page.isoPath + "\n" + page.answersSaved,
                    confirmText: "Erase and write",
                    destructive: true,
                    steps: [{ title: "Write the migration stick", verb: "migrate-usb",
                              args: [page.isoPath, page.answersSaved, target.path] }]
                })
            }
        }
    }
}
