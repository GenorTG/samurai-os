// Migration prep wizard (docs/MIGRATION.md, "Decided flow"), one step at a time: a client of
// `samurai migrate scan | answers | prep fetch | prep disks | prep usb`. No migration logic here:
// every default comes from the scan (`default_on`, packages' `default_keep` and `service`).
// Used by the toolbox ("Move to Samurai") and by the standalone Samurai Migrate app.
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

    readonly property var steps: ["This system", "What comes along", "Packages",
        "Desktop and encryption", "Left behind", "Save the answers", "Samurai OS image", "USB stick", "Done"]
    property int step: 0
    // tests/screenshots: jump here once the first scan has answered
    property int startStep: 0

    property var inventory: null
    property bool scanning: false
    property bool scannedAsRoot: false
    property string errorText: ""
    // item id -> checked, for items whose state differs from the scan's default
    property var picked: ({})
    // package name -> kept, where it differs from the default
    property var pkgPicked: ({})
    property string pkgFilter: ""
    property string desktop: "samurai"
    property bool encrypt: false
    property bool backupConfirmed: false
    property string answersSaved: ""
    property string isoPath: ""
    property var disks: []
    property int diskIndex: -1
    property string written: ""

    readonly property var choosable: inventory
        ? inventory.items.filter(i => i.how !== "info") : []
    readonly property var packages: inventory ? inventory.packages : []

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
    function itemOn(id) {
        const item = choosable.find(i => i.id === id)
        return item === undefined || isOn(item)
    }
    // what `samurai migrate answers` does with a package when nobody touches it: the scan's
    // default, and a skipped service takes its packages along
    function pkgDefault(p) {
        return p.default_keep && !(p.service && !itemOn(p.service))
    }
    function pkgOn(p) {
        return pkgPicked[p.name] !== undefined ? pkgPicked[p.name] : pkgDefault(p)
    }
    function setPkg(p, on) {
        const m = Object.assign({}, pkgPicked)
        m[p.name] = on
        pkgPicked = m
        answersSaved = ""
    }
    function resetPkgs() {
        pkgPicked = {}
        answersSaved = ""
    }
    // unticked items and what the scan could not carry (info items of the left-behind scan)
    readonly property var notComing: inventory ? inventory.items.filter(i =>
        (i.how !== "info" && !isOn(i))
        || (i.how === "info" && (i.id === "leftover.unreadable" || i.id === "leftover.nested"))) : []
    readonly property var pkgsLeft: packages.filter(p => !pkgOn(p))
    readonly property int aurCount: packages.filter(p => p.map === "aur" && pkgOn(p)).length
    readonly property int keptCount: {
        let n = 0
        for (const p of packages) {
            n += pkgOn(p) ? 1 : 0
        }
        return n
    }

    function scan(asRoot) {
        scanning = true
        const done = (code, out, err) => {
            scanning = false
            const data = win.parse(out)
            errorText = data ? "" : "Scan failed: " + err.trim()
            if (data) {
                inventory = data
                scannedAsRoot = asRoot
                picked = {}
                pkgPicked = {}
                answersSaved = ""
                if (startStep > 0) {
                    step = startStep
                    startStep = 0
                    if (step === 7) {
                        reloadDisks()
                    }
                }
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
        // `answers` runs as the user and scans again: after a scan as administrator every chosen
        // item is named, or what only root can read (service state under /var/lib, network
        // secrets) silently drops out of the stick's answers (VM run 15)
        const add = choosable.filter(i => isOn(i) && (!i.default_on || scannedAsRoot)).map(i => i.id)
        const drop = packages.filter(p => pkgDefault(p) && !pkgOn(p)).map(p => p.name)
        const keep = packages.filter(p => !pkgDefault(p) && pkgOn(p)).map(p => p.name)
        let a = ["migrate", "answers", "--out", answersPath, "--desktop", desktop]
        if (skip.length > 0) {
            a.push("--skip", skip.join(","))
        }
        if (add.length > 0) {
            a.push("--add", add.join(","))
        }
        if (drop.length > 0) {
            a.push("--drop-pkg", drop.join(","))
        }
        if (keep.length > 0) {
            a.push("--keep-pkg", keep.join(","))
        }
        a.push("--encryption", encrypt ? "reencrypt-in-place" : "none")
        if (encrypt && backupConfirmed) {
            a.push("--backup-confirmed")
        }
        return a
    }

    function reloadDisks() {
        Backend.query(["migrate", "prep", "disks", "--json"], (code, out, err) => {
            const data = win.parse(out)
            disks = data ? data.disks : []
            const ok = disks.findIndex(d => !d.refused)
            diskIndex = disks.length === 0 ? -1 : (ok >= 0 ? ok : 0)
        })
    }

    readonly property bool canNext: {
        switch (step) {
        case 0: return inventory !== null && !scanning
        case 3: return !encrypt || backupConfirmed
        case 5: return answersSaved !== ""
        case 6: return isoPath.endsWith(".iso")
        default: return step < 7
        }
    }

    title: "Move to Samurai OS"
    actions: [
        Kirigami.Action {
            text: "Back"
            icon.name: "go-previous"
            visible: page.step > 0 && page.step < 8
            enabled: !Backend.busy
            onTriggered: page.step--
        },
        Kirigami.Action {
            objectName: "next"
            text: "Next"
            icon.name: "go-next"
            visible: page.step < 7
            enabled: page.canNext && !Backend.busy
            onTriggered: {
                page.step++
                if (page.step === 7) {
                    page.reloadDisks()
                }
            }
        }
    ]
    Component.onCompleted: scan(false)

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
                if (exitCode === 0) {
                    page.step = 8
                } else {
                    page.reloadDisks()
                }
            }
        }
    }

    PageBody {
        loading: page.scanning
        errorText: page.errorText

        // ------------------------------------------------------------ where we are
        RowLayout {
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing
            Repeater {
                model: page.steps
                Rectangle {
                    required property string modelData
                    required property int index
                    Layout.fillWidth: true
                    implicitHeight: 4
                    radius: 2
                    color: index <= page.step ? Kirigami.Theme.highlightColor
                                              : Kirigami.Theme.disabledTextColor
                    opacity: index <= page.step ? 1 : 0.35
                }
            }
        }
        Kirigami.Heading {
            objectName: "stepHeading"
            level: 2
            text: (page.step + 1) + " / " + page.steps.length + " · " + page.steps[page.step]
        }

        // ------------------------------------------------------------ 1. scan
        Card {
            objectName: "migrateScan"
            heading: "This system"
            visible: page.step === 0

            Plain {
                text: "Samurai Migrate prepares a USB stick. Nothing on this computer changes "
                    + "until you start the stick and confirm the move in the installer. The old "
                    + "system stays one boot entry away (\"Old system\") and `samurai migrate "
                    + "rollback` brings it back."
                opacity: 0.85
            }
            Plain {
                visible: page.inventory !== null
                font.bold: true
                text: page.inventory ? page.inventory.distro + " on " + page.inventory.host
                    + " · " + page.inventory.root_fs + " · " + page.inventory.bootloader
                    + " · " + page.inventory.packages.length + " packages" : ""
            }
            Plain {
                visible: page.inventory !== null
                text: page.scannedAsRoot ? "Scanned as administrator."
                    : "Scanned as you. Scan as administrator to include Tailscale, Docker and "
                      + "network secrets."
                opacity: 0.8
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
            RowLayout {
                QQC2.Button {
                    text: "Scan as administrator"
                    icon.name: "dialog-password"
                    enabled: !page.scanning
                    onClicked: page.scan(true)
                }
                QQC2.Button {
                    text: "Scan again"
                    icon.name: "view-refresh"
                    enabled: !page.scanning
                    onClicked: page.scan(false)
                }
            }
        }

        // ------------------------------------------------------------ 2. items
        Card {
            heading: "What comes along"
            visible: page.step === 1

            Plain {
                text: "Ticked items move to Samurai. Big data (Steam, ComfyUI, Docker, VM disks) "
                    + "stays where it is and is only registered again."
                opacity: 0.8
            }
            Repeater {
                model: page.step === 1 ? page.choosable : []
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
                        Layout.fillWidth: true
                        text: row.modelData.label + "  (" + row.modelData.id + ")"
                            + (row.modelData.bytes ? " · " + page.win.humanBytes(row.modelData.bytes) : "")
                        wrapMode: Text.Wrap
                    }
                }
            }
        }

        // ------------------------------------------------------------ 3. packages
        Card {
            heading: "Packages"
            visible: page.step === 2

            Plain {
                text: page.keptCount + " of " + page.packages.length + " packages are installed "
                    + "again. Unticked ones are left out: distro tools Samurai replaces, a second "
                    + "boot loader or kernel, and the packages of services you skipped."
                wrapMode: Text.Wrap
                opacity: 0.8
            }
            RowLayout {
                Layout.fillWidth: true
                Kirigami.SearchField {
                    objectName: "pkgFilter"
                    Layout.fillWidth: true
                    placeholderText: "Filter packages"
                    onTextChanged: page.pkgFilter = text.trim()
                }
                QQC2.Button {
                    text: "Defaults"
                    icon.name: "edit-undo"
                    onClicked: page.resetPkgs()
                }
            }
            Repeater {
                model: page.step === 2
                    ? page.packages.filter(p => page.pkgFilter === "" || p.name.includes(page.pkgFilter))
                    : []
                RowLayout {
                    id: prow
                    required property var modelData
                    Layout.fillWidth: true
                    QQC2.CheckBox {
                        objectName: "pkg:" + prow.modelData.name
                        checked: page.pkgOn(prow.modelData)
                        onToggled: page.setPkg(prow.modelData, checked)
                    }
                    Plain {
                        Layout.fillWidth: true
                        text: prow.modelData.name + "  ·  " + prow.modelData.map
                            + (prow.modelData.with ? " → " + prow.modelData.with : "")
                            + (prow.modelData.service && !page.itemOn(prow.modelData.service)
                               ? "  ·  " + prow.modelData.service + " skipped" : "")
                        elide: Text.ElideRight
                    }
                }
            }
        }

        // ------------------------------------------------------------ 4. desktop + encryption
        Card {
            heading: "Desktop at login"
            visible: page.step === 3

            Plain {
                text: "Both sessions are installed and can be picked at login. \"Your KDE\" keeps "
                    + "your current Plasma settings, panels and widgets."
                opacity: 0.8
            }
            QQC2.RadioButton {
                objectName: "desktopSamurai"
                text: "Samurai desktop"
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
            heading: "Encryption"
            visible: page.step === 3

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

        // ------------------------------------------------------------ 5. nothing silently lost
        Card {
            objectName: "leftBehind"
            heading: "What will NOT come over"
            visible: page.step === 4

            Plain {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: page.notComing.length === 0 && page.pkgsLeft.length === 0
                    ? "Everything the scan found comes along."
                    : "Nothing below is deleted: it stays in the old system's subvolume "
                      + "(\"Old system\" boot entry) until you remove it. Go back to change it."
                opacity: 0.85
            }
            Repeater {
                model: page.step === 4 ? page.notComing : []
                Plain {
                    required property var modelData
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: "• " + modelData.label + "  (" + modelData.id + ")"
                        + (modelData.bytes ? " · " + page.win.humanBytes(modelData.bytes) : "")
                        + (modelData.how === "info" && modelData.detail.length > 0
                           ? "\n    " + modelData.detail.slice(0, 6).join("\n    ")
                             + (modelData.detail.length > 6 ? "\n    …" : "") : "")
                }
            }
            Plain {
                visible: page.pkgsLeft.length > 0
                font.bold: true
                text: page.pkgsLeft.length + " packages not installed again"
            }
            Plain {
                visible: page.pkgsLeft.length > 0
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: page.pkgsLeft.map(p => p.name + (p.why ? " (" + p.why + ")"
                    : p.map === "unmapped" ? " (unknown repository " + p.repo + ")" : "")).join(", ")
            }
            Plain {
                visible: page.aurCount > 0
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                opacity: 0.8
                text: page.aurCount + " kept packages come from the AUR: they are rebuilt with yay "
                    + "after the first boot."
            }
        }

        // ------------------------------------------------------------ 6. save
        Card {
            heading: "Save the answers"
            visible: page.step === 5

            Plain {
                text: "Items: " + page.choosable.filter(i => page.isOn(i)).length + " of "
                    + page.choosable.length + " · packages kept: " + page.keptCount + " of "
                    + page.packages.length + " · desktop: "
                    + (page.desktop === "your-kde" ? "Your KDE" : "Samurai")
                    + " · encryption: " + (page.encrypt ? "in place" : "none")
                wrapMode: Text.Wrap
            }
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
                    Layout.fillWidth: true
                    text: page.answersSaved !== "" ? "Saved: " + page.answersSaved
                                                   : "Not saved yet"
                    opacity: 0.8
                }
            }
        }

        // ------------------------------------------------------------ 6. ISO
        Card {
            heading: "Samurai OS image"
            visible: page.step === 6

            Plain {
                text: "Downloads the newest release from GitHub into " + page.dir + " (an "
                    + "interrupted download continues). Its signature and checksum are checked "
                    + "before it is kept."
                wrapMode: Text.Wrap
                opacity: 0.8
            }
            RowLayout {
                QQC2.Button {
                    objectName: "download"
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
                    Accessible.name: "Path of a verified image"
                    Layout.fillWidth: true
                    placeholderText: "or the path of a verified .iso"
                    text: page.isoPath
                    onTextEdited: page.isoPath = text.trim()
                }
            }
            Plain {
                visible: page.isoPath.endsWith(".iso")
                text: "Image: " + page.isoPath
            }
        }

        // ------------------------------------------------------------ 7. stick
        Card {
            heading: "USB stick"
            visible: page.step === 7

            Plain {
                text: "Pick the stick. Everything on it is erased. Disks inside the computer "
                    + "are never offered."
                opacity: 0.8
            }
            Repeater {
                model: page.step === 7 ? page.disks : []
                // one block per disk, separated, so the choice is unmistakable
                QQC2.Frame {
                    id: diskCard
                    required property var modelData
                    required property int index
                    objectName: "disk:" + modelData.path
                    Layout.fillWidth: true
                    enabled: !modelData.refused
                    RowLayout {
                        anchors.fill: parent
                        QQC2.RadioButton {
                            checked: page.diskIndex === diskCard.index
                            onToggled: if (checked) page.diskIndex = diskCard.index
                        }
                        Kirigami.Icon {
                            source: "drive-removable-media-usb"
                            implicitWidth: Kirigami.Units.iconSizes.large
                            implicitHeight: Kirigami.Units.iconSizes.large
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            Plain {
                                font.bold: true
                                text: diskCard.modelData.path + "  ·  "
                                    + page.win.humanBytes(diskCard.modelData.size)
                            }
                            Plain {
                                text: (diskCard.modelData.model || "unknown model")
                                    + (diskCard.modelData.tran ? "  ·  " + diskCard.modelData.tran : "")
                            }
                            Plain {
                                visible: !!diskCard.modelData.refused
                                color: Kirigami.Theme.negativeTextColor
                                text: "Not usable: " + diskCard.modelData.refused
                            }
                        }
                    }
                    TapHandler {
                        onTapped: if (!diskCard.modelData.refused) page.diskIndex = diskCard.index
                    }
                }
            }
            Plain {
                visible: page.disks.length === 0
                text: "No USB stick found. Plug one in (at least 4 GB) and press Refresh."
            }
            RowLayout {
                QQC2.Button {
                    text: "Refresh"
                    icon.name: "view-refresh"
                    onClicked: page.reloadDisks()
                }
                QQC2.Button {
                    objectName: "writeStick"
                    readonly property var target: page.disks[page.diskIndex]
                    text: "Write the stick…"
                    icon.name: "drive-removable-media"
                    enabled: !Backend.busy && page.answersSaved !== "" && page.isoPath !== ""
                             && target !== undefined && !target.refused
                    onClicked: page.win.confirmRun("migrate-usb", {
                        title: "Erase " + target.path + "?",
                        message: "Everything on " + (target.model || target.path) + " ("
                            + page.win.humanBytes(target.size) + ") is lost. It receives the "
                            + "Samurai OS image and a SAMURAI-MIG partition with your answers.",
                        details: page.isoPath + "\n" + page.answersSaved,
                        confirmText: "Erase and write",
                        destructive: true,
                        steps: [{ title: "Write the migration stick", verb: "migrate-usb",
                                  args: [page.isoPath, page.answersSaved, target.path] }]
                    })
                    onTargetChanged: if (target) page.written = target.path
                }
            }
        }

        // ------------------------------------------------------------ 8. done
        Card {
            objectName: "done"
            heading: "The stick is ready"
            visible: page.step === 8

            Plain {
                wrapMode: Text.Wrap
                text: "1. Leave the stick in and restart the computer.\n"
                    + "2. Open the firmware boot menu (often F12, F11, F8 or Esc right after power "
                    + "on) and pick the USB stick (" + page.written + ").\n"
                    + "3. The Samurai OS live desktop starts and the installer opens in migration "
                    + "mode with your answers. It shows what is kept, renamed and formatted.\n"
                    + "4. Nothing changes until you type this computer's name ("
                    + (page.inventory ? page.inventory.host : "") + ") there. Cancel leaves the "
                    + "disks untouched."
            }
        }
    }
}
