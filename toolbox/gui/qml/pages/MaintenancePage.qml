// Routine Arch upkeep with a button for each job: mirrors, keys, caches, orphans, package
// verification, TRIM, btrfs scrub/balance, journal, initramfs, boot menu, failed units, .pacnew.
// Every button runs a validated helper verb (samurai maintain|mirrors|fix|clean|pacnew|services).
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property var info: null
    property var failed: []
    property var pacnew: []
    property var orphans: []
    property bool loading: false
    property string errorText: ""

    readonly property var win: applicationWindow()
    readonly property bool btrfs: info !== null && info.btrfs === true

    function reload() {
        loading = true
        win.readSystem("maintain-status", ["maintain", "status", "--json"], (code, out, err) => {
            loading = false
            info = win.parse(out)
            errorText = info ? "" : "Could not read the maintenance state: " + err
        })
        Backend.query(["maintain", "orphans", "--json"], (code, out) => {
            const data = win.parse(out)
            orphans = data ? data.orphans : []
        })
        Backend.query(["services", "list", "--failed", "--json"], (code, out) => {
            const data = win.parse(out)
            failed = data ? data.units : []
        })
        Backend.query(["pacnew", "list", "--json"], (code, out) => {
            const data = win.parse(out)
            pacnew = data ? data : []
        })
    }
    function job(tag, title, message, verb, args, options) {
        const o = options || {}
        win.confirmRun(tag, {
            title: title,
            message: message,
            details: o.details || "",
            confirmText: o.confirmText || "Run",
            destructive: o.destructive === true,
            steps: [{ title: title, verb: verb, args: args || [] }]
        })
    }
    function verify() {
        win.readSystem("maintain-verify", ["maintain", "verify", "--json"], (code, out, err) => {
            const data = win.parse(out)
            if (!data) {
                win.inform("Package check failed", "The check did not finish.", err)
                return
            }
            const files = data.problems.filter(p => !p.backup)
            const lines = files.slice(0, 60).map(p => p.package + ": " + p.path + " (" + p.reason + ")")
            win.inform(files.length === 0 ? "Every package file matches its package"
                                          : files.length + " file(s) differ from their package",
                       data.root ? "Checked with administrator rights."
                                 : "Checked without administrator rights: files only root can read were skipped.",
                       lines.join("\n") + (files.length > 60 ? "\n…" : ""))
        })
    }
    function pacnewDiff(path) {
        Backend.query(["pacnew", "diff", path], (code, out, err) => {
            win.inform("Changes in " + path,
                       "Current file → new .pacnew. Lines starting with - are yours, + are new.",
                       code === 0 ? out : err)
        })
    }
    function pacnewSettle(verb, path) {
        const take = verb === "pacnew-take"
        win.confirmRun("maintain", {
            title: take ? "Use the new file" : "Keep your file",
            message: take ? "Your current file is saved next to it as .samurai-bak, then replaced by the new version."
                          : "The .pacnew/.pacsave file is deleted; your current configuration stays as it is.",
            details: path,
            confirmText: take ? "Use new" : "Keep mine",
            destructive: take,
            steps: [{ title: path, verb: verb, args: [path] }]
        })
    }

    title: "Maintenance"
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
            heading: "State"
            visible: page.info !== null
            Plain {
                text: page.info === null ? "" :
                    "Root file system: " + (page.info.root_fstype || "unknown") + "\n"
                    + "Weekly TRIM: " + (page.info.trim_timer ? "on" : "off") + "\n"
                    + (page.btrfs ? "btrfs scrub: " + page.info.scrub + " · balance: " + page.info.balance + "\n" : "")
                    + "Journal: " + (page.info.journal_bytes === null ? "unknown" : page.win.humanBytes(page.info.journal_bytes)) + "\n"
                    + "Unused packages: " + page.info.orphans + " · failed units: " + page.info.failed_units
            }
        }

        Card {
            heading: "Packages"
            ActionRow {
                title: "Rank the mirrors"
                text: "Picks the 20 fastest https mirrors with reflector. The old list is kept as .bak."
                buttonText: "Update mirrors…"
                onClicked: page.job("maintain", "Update the mirror list", "Fetches the current mirror list and keeps the fastest servers.", "mirrors-refresh", [])
            }
            ActionRow {
                title: "Refresh the signing keys"
                text: "Fixes \"invalid or corrupted package (PGP signature)\" errors."
                buttonText: "Refresh keys…"
                onClicked: page.job("maintain", "Refresh the signing keys", "Re-populates the pacman keyring from the installed key packages.", "fix-keyring", [])
            }
            ActionRow {
                title: "Clean the package cache"
                text: "Keeps the three newest versions of every package (paccache); the rest is deleted."
                buttonText: "Clean cache…"
                onClicked: page.job("maintain", "Clean the package cache", "Old cached package files are deleted. Installed packages are not touched.", "clean", ["pkgcache"], { confirmText: "Clean", destructive: true })
            }
            ActionRow {
                title: "Remove unused packages"
                text: page.orphans.length === 0 ? "No package is left without something that needs it."
                    : page.orphans.length + " package(s) nothing depends on: " + page.orphans.slice(0, 12).join(", ")
                      + (page.orphans.length > 12 ? ", …" : "")
                buttonText: "Remove…"
                enabled: page.orphans.length > 0
                onClicked: page.job("maintain", "Remove unused packages", "These packages were installed as dependencies and nothing needs them now.", "clean", ["orphans"], { details: page.orphans.join("\n"), confirmText: "Remove", destructive: true })
            }
            ActionRow {
                title: "Check installed files"
                text: "Compares every package's files with the package (pacman -Qkk). Changes nothing."
                buttonText: "Check…"
                onClicked: page.verify()
            }
            ActionRow {
                title: "Install CPU microcode"
                text: "Security and stability fixes for your processor (intel-ucode or amd-ucode), then the boot menu is updated."
                buttonText: "Install…"
                onClicked: page.job("maintain", "Install CPU microcode", "Installs the microcode package for this CPU and refreshes the boot entries. A restart applies it.", "maintain-microcode", [])
            }
            ActionRow {
                title: "Rebuild kernel modules"
                text: "Rebuilds DKMS modules (for example NVIDIA) for every installed kernel."
                buttonText: "Rebuild…"
                onClicked: page.job("maintain", "Rebuild kernel modules", "Rebuilds DKMS modules and the initramfs for every kernel with headers.", "fix-dkms", [])
            }
        }

        Card {
            heading: "Disks"
            ActionRow {
                title: "Trim free space (SSD)"
                text: "Tells SSDs which blocks are free (fstrim). Safe; keeps the disk fast."
                buttonText: "Trim now…"
                onClicked: page.job("maintain", "Trim free space", "Runs fstrim on every mounted file system that supports it.", "maintain-trim", [])
            }
            ActionRow {
                visible: page.btrfs
                title: "btrfs scrub"
                text: "Reads every block and checks it against its checksum. Runs in the background; state: " + (page.info ? page.info.scrub : "")
                buttonText: "Start scrub…"
                onClicked: page.job("maintain", "Start a btrfs scrub", "Checks the whole system disk. It keeps running after this window closes.", "maintain-scrub-start", [])
            }
            ActionRow {
                visible: page.btrfs
                title: "btrfs balance"
                text: "Packs nearly empty chunks together (only chunks under 10% full). State: " + (page.info ? page.info.balance : "")
                buttonText: "Start balance…"
                onClicked: page.job("maintain", "Start a btrfs balance", "Rewrites nearly empty data and metadata chunks to free space for new ones.", "maintain-balance-start", [])
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s4
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Plain {
                        text: "Shrink the system journal"
                        font.weight: Font.DemiBold
                    }
                    Plain {
                        text: "Deletes the oldest log entries until the journal is at most this big."
                        opacity: 0.7
                    }
                }
                QQC2.ComboBox {
                    id: journalSize
                    model: ["100M", "200M", "500M", "1G", "2G"]
                    currentIndex: 1
                }
                WButton {
                    text: "Shrink…"
                    enabled: !Backend.busy
                    onClicked: page.job("maintain", "Shrink the journal", "Old log entries beyond " + journalSize.currentText + " are deleted.", "maintain-journal", [journalSize.currentText], { confirmText: "Shrink", destructive: true })
                }
            }
        }

        Card {
            heading: "Boot"
            ActionRow {
                title: "Rebuild the initramfs"
                text: "mkinitcpio -P for every kernel. Use after changing hooks, modules or drivers."
                buttonText: "Rebuild…"
                onClicked: page.job("maintain", "Rebuild the initramfs", "Rebuilds the early-boot image of every installed kernel.", "maintain-initramfs", [])
            }
            ActionRow {
                title: "Regenerate the boot menu"
                text: "Brings the boot entries in step with the installed kernels and parameters."
                buttonText: "Regenerate…"
                onClicked: page.job("maintain", "Regenerate the boot menu", "Rewrites the boot entries for the installed kernels (samurai boot sync).", "maintain-bootloader", [])
            }
        }

        Card {
            heading: "Failed services (" + page.failed.length + ")"
            WLabel {
                text: "No unit has failed."
                visible: page.failed.length === 0
                opacity: 0.7
            }
            Repeater {
                model: page.failed
                ActionRow {
                    id: failedRow
                    required property var modelData
                    title: modelData.unit
                    text: modelData.description
                    buttonText: "Restart…"
                    onClicked: page.job("maintain", "Restart " + modelData.unit, "Starts the unit again.", "service-restart", [modelData.unit])
                }
            }
            ActionRow {
                visible: page.failed.length > 0
                title: "Clear the failed state"
                text: "Forgets the failures without restarting anything (systemctl reset-failed)."
                buttonText: "Clear…"
                onClicked: page.job("maintain", "Clear failed states", "The units stay stopped; only the failure marks go away.", "service-reset-failed", [])
            }
        }

        Card {
            heading: "Configuration files left by updates (" + page.pacnew.length + ")"
            WLabel {
                text: "No .pacnew or .pacsave files."
                visible: page.pacnew.length === 0
                opacity: 0.7
            }
            Repeater {
                model: page.pacnew
                RowLayout {
                    id: pac
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: Washi.s2
                    Plain {
                        text: pac.modelData.path + (pac.modelData.state === "identical" ? "  (identical)" : pac.modelData.state === "no-live-file" ? "  (new file)" : "")
                        font.family: "monospace"
                        wrapMode: Text.WrapAnywhere
                    }
                    WButton {
                        text: "Show changes"
                        onClicked: page.pacnewDiff(pac.modelData.path)
                    }
                    WButton {
                        text: "Keep mine"
                        enabled: !Backend.busy
                        onClicked: page.pacnewSettle("pacnew-keep", pac.modelData.path)
                    }
                    WButton {
                        text: "Use new"
                        visible: pac.modelData.path.endsWith(".pacnew")
                        enabled: !Backend.busy
                        onClicked: page.pacnewSettle("pacnew-take", pac.modelData.path)
                    }
                }
            }
            ActionRow {
                visible: page.pacnew.some(p => p.state === "identical")
                title: "Remove the identical ones"
                text: "A .pacnew that matches your file needs no merging."
                buttonText: "Remove…"
                onClicked: page.job("maintain", "Remove identical .pacnew files", "Only files that are byte-for-byte the same as your current file are deleted.", "pacnew-auto", [])
            }
        }
    }
}
