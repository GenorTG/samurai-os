import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property var report: null
    property bool loading: false
    property bool complete: true
    property bool showPassed: false
    property string errorText: ""

    readonly property var win: applicationWindow()
    readonly property var issues: win.healthIssues(report)
    readonly property var passed: report ? report.results.filter(r => r.status === "ok") : []
    readonly property var skipped: report ? report.results.filter(r => r.status === "skipped") : []
    readonly property var safeFixes: issues.filter(r => r.fixable && r.fix_risk === "safe")

    readonly property var repairs: [
        { verb: "fix-lock", title: "Remove a stale package lock", destructive: false,
          text: "Use when pacman reports a locked database after a crash. Refused while a package manager is running." },
        { verb: "fix-keyring", title: "Refresh signing keys", destructive: false,
          text: "Use when packages fail signature checks." },
        { verb: "fix-keyring-reset", title: "Reset the keyring", destructive: true,
          text: "Deletes the pacman keyring and builds it again. A snapshot is taken first." },
        { verb: "fix-dkms", title: "Rebuild kernel modules", destructive: false,
          text: "Rebuilds DKMS modules (for example NVIDIA) for the installed kernels." }
    ]

    // Extra "Fix it" buttons per finding, for the checks that report a problem the Toolbox can
    // act on but that are not repaired by `health --fix` on their own (manual-only checks), or
    // that have a better home on another page. verb/args run through the helper after a
    // confirmation; `page` jumps to the page that handles it.
    readonly property var quick: ({
        "services.failed": [
            { label: "Clear failed state", verb: "service-reset-failed", args: [], title: "Clear failed service states",
              message: "The units stay stopped; only the failure marks go away." },
            { label: "Open Services", page: "services" }],
        "pacman.keyring": [
            { label: "Refresh keys", verb: "fix-keyring", args: [], title: "Refresh the signing keys",
              message: "Re-populates the pacman keyring from the installed key packages." }],
        "pacman.mirrors": [
            { label: "Update mirrors", verb: "mirrors-refresh", args: [], title: "Update the mirror list",
              message: "Fetches the current mirror list and keeps the fastest servers." }],
        "packages.outdated": [{ label: "Open Updates", page: "updates" }],
        "packages.partial-upgrade": [{ label: "Open Updates", page: "updates" }],
        "storage.disk-free": [
            { label: "Clean package cache", verb: "clean", args: ["pkgcache"], title: "Clean the package cache",
              message: "Old cached package files are deleted. Installed packages are not touched.", destructive: true },
            { label: "Open Cleanup", page: "cleanup" }],
        "storage.btrfs-errors": [
            { label: "Start a scrub", verb: "maintain-scrub-start", args: [], title: "Start a btrfs scrub",
              message: "Checks every block of the system disk. It keeps running after this window closes." },
            { label: "Open Maintenance", page: "maintenance" }],
        "boot.kernels-present": [{ label: "Open Kernels & boot", page: "kernels" }],
        "boot.esp-space": [{ label: "Open Kernels & boot", page: "kernels" }],
        "boot.pending-reboot": [{ label: "Open Updates", page: "updates" }],
        "drivers.microcode": [
            { label: "Install microcode", verb: "maintain-microcode", args: [], title: "Install CPU microcode",
              message: "Installs the microcode package for this CPU and refreshes the boot entries. A restart applies it." }],
        "drivers.gpu-unlock": [{ label: "Open Hardware", page: "hardware" }],
        "hardware.gamepads": [{ label: "Open Hardware", page: "hardware" }],
        "security.firewall": [{ label: "Open Network", page: "network" }],
        "security.listening": [{ label: "Open Network", page: "network" }],
        "pacman.pacnew": [{ label: "Open Maintenance", page: "maintenance" }],
        "snapshots.services": [{ label: "Open Snapshots", page: "snapshots" }]
    })

    function runQuick(item) {
        if (item.page !== undefined) {
            win.currentPage = item.page
            return
        }
        win.confirmRun("health", {
            title: item.title,
            message: item.message,
            confirmText: item.label,
            destructive: item.destructive === true,
            steps: [{ title: item.title, verb: item.verb, args: item.args }]
        })
    }
    function reload() {
        loading = true
        win.readSystem("health-read", ["health", "--json"], (code, out, err, asRoot) => {
            loading = false
            const parsed = win.parse(out)
            errorText = parsed ? "" : "The health check failed: " + err
            report = parsed
            complete = asRoot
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
        win.confirmRun("health", {
            title: take ? "Use the new file" : "Keep your file",
            message: take ? "Your current file is saved next to it as .samurai-bak, then replaced by the new version."
                          : "The .pacnew/.pacsave file is deleted; your current configuration stays as it is.",
            details: path,
            confirmText: take ? "Use new" : "Keep mine",
            destructive: take,
            steps: [{ title: path, verb: verb, args: [path] }]
        })
    }
    function repair(finding) {
        win.confirmRun("health", {
            title: "Repair " + finding.id,
            message: finding.summary + "\n\nA snapshot is taken before the repair"
                + (finding.fix_risk === "needs-confirm" ? ". This repair changes more than usual; read the details." : "."),
            details: [finding.details].concat(finding.evidence).filter(t => t !== "").join("\n"),
            confirmText: "Repair",
            destructive: finding.fix_risk !== "safe",
            steps: [{ title: "Repair " + finding.id, verb: "health-fix", args: [finding.id] }]
        })
    }

    title: "Health"
    actions: [
        Kirigami.Action {
            text: "Check again"
            icon.name: "view-refresh"
            enabled: !page.loading
            onTriggered: page.reload()
        },
        Kirigami.Action {
            text: "Apply safe repairs (" + page.safeFixes.length + ")"
            icon.name: "tools-wizard"
            enabled: page.safeFixes.length > 0 && !Backend.busy
            onTriggered: page.win.confirmRun("health", {
                title: "Apply the safe repairs",
                message: "A snapshot is taken first. Repairs that need a decision are left alone.",
                details: page.safeFixes.map(r => r.id + ": " + r.summary).join("\n"),
                confirmText: "Repair",
                steps: [{ title: "Safe repairs", verb: "health-fix-safe", args: [], okCodes: [0, 1] }]
            })
        }
    ]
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

        Kirigami.InlineMessage {
            Layout.fillWidth: true
            visible: !page.complete
            text: "Checked without administrator rights: boot checks were skipped."
        }

        Kirigami.Heading {
            level: 2
            visible: page.report !== null
            text: page.issues.length === 0 ? "No problems found"
                : page.issues.length + " finding(s)"
        }

        Repeater {
            model: page.issues

            Card {
                id: finding
                required property var modelData

                RowLayout {
                    spacing: Kirigami.Units.largeSpacing

                    Badge {
                        text: finding.modelData.severity
                        kind: page.win.severityKind(finding.modelData.severity)
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 5
                        Layout.alignment: Qt.AlignTop
                    }
                    ColumnLayout {
                        spacing: Kirigami.Units.smallSpacing
                        Plain {
                            text: finding.modelData.summary
                            font.bold: true
                        }
                        Plain {
                            text: finding.modelData.details
                            visible: text !== ""
                        }
                        Plain {
                            text: finding.modelData.evidence.slice(0, 8).join("\n")
                                + (finding.modelData.evidence.length > 8 ? "\n…" : "")
                            visible: finding.modelData.evidence.length > 0
                            font.family: "monospace"
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                            wrapMode: Text.WrapAnywhere
                            opacity: 0.8
                        }
                        Repeater {
                            model: finding.modelData.id === "pacman.pacnew" ? finding.modelData.evidence : []
                            RowLayout {
                                id: pacRow
                                required property string modelData
                                spacing: Kirigami.Units.smallSpacing
                                Plain {
                                    text: pacRow.modelData
                                    font.family: "monospace"
                                    Layout.fillWidth: true
                                    wrapMode: Text.WrapAnywhere
                                }
                                QQC2.Button {
                                    text: "Show changes"
                                    icon.name: "view-list-details"
                                    onClicked: page.pacnewDiff(pacRow.modelData)
                                }
                                QQC2.Button {
                                    text: "Keep mine"
                                    enabled: !Backend.busy
                                    onClicked: page.pacnewSettle("pacnew-keep", pacRow.modelData)
                                }
                                QQC2.Button {
                                    text: "Use new"
                                    visible: pacRow.modelData.endsWith(".pacnew")
                                    enabled: !Backend.busy
                                    onClicked: page.pacnewSettle("pacnew-take", pacRow.modelData)
                                }
                            }
                        }
                        Flow {
                            Layout.fillWidth: true
                            spacing: Washi.s2
                            visible: quickList.count > 0
                            Repeater {
                                id: quickList
                                model: page.quick[finding.modelData.id] || []
                                WButton {
                                    required property var modelData
                                    text: modelData.label + (modelData.page === undefined ? "…" : "")
                                    enabled: modelData.page !== undefined || !Backend.busy
                                    onClicked: page.runQuick(modelData)
                                }
                            }
                        }
                        Plain {
                            text: finding.modelData.id + (finding.modelData.fixable ? ""
                                : " · manual: follow the advice above")
                            opacity: 0.6
                            font: Kirigami.Theme.smallFont
                        }
                    }
                    QQC2.Button {
                        text: finding.modelData.id === "pacman.pacnew" ? "Remove identical"
                            : finding.modelData.id === "services.failed" ? "Restart failed units"
                            : "Repair…"
                        icon.name: "tools-wizard"
                        visible: finding.modelData.fixable
                        enabled: !Backend.busy
                        Layout.alignment: Qt.AlignTop
                        onClicked: page.repair(finding.modelData)
                    }
                }
            }
        }

        Card {
            visible: page.report !== null
            heading: "Passed " + page.passed.length + " · skipped " + page.skipped.length

            QQC2.Button {
                text: page.showPassed ? "Hide" : "Show"
                icon.name: page.showPassed ? "arrow-up" : "arrow-down"
                onClicked: page.showPassed = !page.showPassed
            }
            Repeater {
                model: page.showPassed ? page.passed.concat(page.skipped) : []

                RowLayout {
                    required property var modelData
                    Badge {
                        text: modelData.status === "ok" ? "ok" : "skipped"
                        kind: modelData.status === "ok" ? "positive" : "neutral"
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 5
                    }
                    Plain {
                        text: modelData.id + (modelData.summary ? " (" + modelData.summary + ")" : "")
                    }
                }
            }
        }

        Card {
            heading: "Repairs"

            Repeater {
                model: page.repairs

                RowLayout {
                    id: row
                    required property var modelData
                    spacing: Kirigami.Units.largeSpacing

                    ColumnLayout {
                        spacing: 0
                        Plain {
                            text: row.modelData.title
                            font.bold: true
                        }
                        Plain {
                            text: row.modelData.text
                            opacity: 0.7
                        }
                    }
                    QQC2.Button {
                        text: "Run…"
                        icon.name: row.modelData.destructive ? "dialog-warning" : "system-run"
                        enabled: !Backend.busy
                        onClicked: page.win.confirmRun("repair", {
                            title: row.modelData.title,
                            message: row.modelData.text,
                            confirmText: "Run",
                            destructive: row.modelData.destructive,
                            steps: [{ title: row.modelData.title, verb: row.modelData.verb, args: [] }]
                        })
                    }
                }
            }
        }
    }
}
