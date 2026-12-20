// Migration mode: a stick prepared by Samurai Migrate holds the answers (SAMURAI-MIG).
// Everything shown here comes from `samurai-install --migrate auto --preview-json`, which reads
// the stick and the old system read-only and writes nothing. The move starts only after the
// computer's name is typed; the engine checks the name again (--confirm-host).
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

Rectangle {
    id: page
    color: Theme.window
    readonly property var m: installer.migration
    readonly property var disk: m.disk ?? ({})
    property string typed: ""
    property bool removeOldSwap: false     // kept unless chosen
    signal cancelled()
    signal started()

    function bullets(list) { return (list ?? []).map(row => "•  " + row).join("\n") }

    Component.onCompleted: installer.loadMigration()
    Connections {
        target: installer
        // the keyboard lands on the name; nothing else is needed to confirm
        function onMigrationChanged() {
            if (installer.migrationState === "ready")
                Qt.callLater(() => nameField.forceActiveFocus())
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.s6
        spacing: Theme.s3

        Label {
            text: "MIGRATION"
            font.pointSize: Theme.fsCaption - 1
            font.letterSpacing: 1.2
            font.bold: true
            color: Theme.accent
        }
        Label {
            objectName: "migrateTitle"
            text: page.m.host ? "Move " + page.m.host + " to Samurai OS" : "Move this computer to Samurai OS"
            textFormat: Text.PlainText
            font.pointSize: Theme.fsTitle
            font.bold: true
        }
        Label {
            text: "Prepared with Samurai Migrate. Nothing has been changed yet."
            color: Theme.muted
            font.pointSize: Theme.fsBody
        }

        PageBody {
            Layout.fillWidth: true
            Layout.fillHeight: true

            Notice {
                visible: installer.migrationState === "loading" || installer.migrationState === ""
                title: "Reading the stick and the old system (read-only)…"
                text: "This takes a few seconds."
            }
            Notice {
                visible: installer.migrationState === "error"
                kind: "danger"
                title: "The migration cannot start"
                text: installer.migrationError + "\nNothing was changed."
                Button {
                    text: "Try again"
                    icon.name: "view-refresh"
                    onClicked: installer.loadMigration()
                }
            }

            ColumnLayout {
                visible: installer.migrationState === "ready"
                Layout.fillWidth: true
                spacing: Theme.s2

                Heading {
                    text: "Disk: " + (page.m.device ?? "") + "  —  btrfs, the old system's partition is kept"
                }
                LayoutBar { title: "Now"; states: false; segments: page.disk.before ?? [] }
                LayoutBar { title: "After the move"; segments: page.disk.layout ?? [] }
                DiskPlan { plan: page.disk }
                Notice {
                    kind: "ok"
                    title: "Subvolumes"
                    text: page.bullets((page.m.keep ?? []).map(k => k.subvol + " → " + k.mount + "  KEPT")
                        .concat([(page.m.old_root ?? "@") + " → " + (page.m.old_prefix ?? "")
                                 + "  RENAMED (the old system stays bootable: \"Old system\" in the boot menu)",
                                 (page.m.new_root ?? "@samurai") + "  NEW: Samurai OS"]))
                }
                Notice {
                    kind: "info"
                    title: "Safety snapshots, taken before anything else (read-only, no extra space)"
                    text: page.bullets(page.m.snapshots ?? [])
                }
                Notice {
                    visible: (page.m.swapfiles ?? []).length > 0
                    title: "Swap files of the old system"
                    text: page.bullets((page.m.swapfiles ?? []).map(f => f.path + " (" + f.size + ")"))
                        + "\nSamurai uses compressed memory swap instead. Kept unless ticked below."
                    CheckBox {
                        objectName: "migrateRemoveSwap"
                        text: "Remove them after Samurai has started once (frees "
                              + (page.m.swapfiles ?? []).map(f => f.size).join(" + ") + ")"
                        checked: page.removeOldSwap
                        onToggled: page.removeOldSwap = checked
                    }
                }
                Notice {
                    title: "Your answers"
                    text: page.bullets([
                        "Desktop at login: " + (page.m.desktop === "your-kde" ? "Your KDE" : "Samurai"),
                        "Encryption: " + (page.m.encryption === "none" ? "none" : page.m.encryption),
                        "Items carried over: " + (page.m.items ?? []).length,
                        "Packages installed again: " + (page.m.packages_keep ?? 0)
                            + (page.m.chaotic ? " (Chaotic-AUR on)" : ""),
                        "Packages left out: " + (page.m.packages_drop ?? []).length,
                    ].concat((page.m.exclude ?? []).map(e => "Not taken over: " + e)))
                }
                Notice {
                    visible: (page.m.packages_drop ?? []).length > 0
                    title: "Packages left out"
                    text: (page.m.packages_drop ?? []).join(", ")
                }
            }
        }

        // ---- confirmation: the computer's name, typed
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: Theme.border
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3
            Button {
                objectName: "migrateCancel"
                text: "Cancel"
                icon.name: "dialog-cancel"
                onClicked: page.cancelled()
            }
            Item { Layout.fillWidth: true }
            PlainLabel {
                visible: installer.migrationState === "ready"
                text: "Type the computer's name (" + (page.m.host ?? "") + ") to migrate it:"
            }
            TextField {
                id: nameField
                objectName: "migrateName"
                enabled: installer.migrationState === "ready"
                implicitWidth: 220
                placeholderText: page.m.host ?? ""
                onTextChanged: page.typed = text
            }
            Button {
                objectName: "migrateStart"
                text: "Migrate"
                icon.name: "run-install"
                highlighted: enabled
                implicitHeight: 38
                enabled: installer.migrationState === "ready"
                         && installer.migrationNameError(page.typed) === ""
                onClicked: page.started()
            }
        }
    }
}
