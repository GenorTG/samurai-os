// Performance and power: CPU governor and power profile, zram, swappiness, hugepages, the I/O
// scheduler of each disk, what slowed the last boot down, login programs and the graphics cards.
// Settings are persistent (files under /etc that `samurai perf` owns); each is one helper verb.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property var status: null
    property var boot: null
    property var startup: []
    property var gpus: []
    property bool loading: false
    property string errorText: ""

    readonly property var win: applicationWindow()
    readonly property var zramSizes: ["Automatic (half the RAM, at most 8 GiB)", "2048", "4096", "8192", "16384"]

    function reload() {
        loading = true
        win.readSystem("perf-status", ["perf", "status", "--json"], (code, out, err) => {
            loading = false
            status = win.parse(out)
            errorText = status ? "" : "Could not read the settings: " + err
        })
        win.readSystem("services-blame", ["services", "blame", "--json", "--top", "40"], (code, out) => {
            boot = win.parse(out)
        })
        Backend.query(["perf", "autostart", "list", "--json"], (code, out) => {
            const data = win.parse(out)
            startup = data ? data.apps : []
        })
        win.readSystem("perf-gpu", ["perf", "gpu", "--json"], (code, out) => {
            const data = win.parse(out)
            gpus = data ? data : []
        })
    }
    function apply(title, message, verb, args) {
        win.confirmRun("perf", {
            title: title,
            message: message,
            confirmText: "Apply",
            steps: [{ title: title, verb: verb, args: args }]
        })
    }
    function profile(name) {
        win.run("perf", [{ title: "Power profile " + name, cli: ["perf", "profile", name] }])
    }
    function disableUnit(unit) {
        win.confirmRun("perf", {
            title: "Disable " + unit,
            message: "The service stops now and no longer starts at boot. You can enable it again on the Services page.",
            confirmText: "Disable",
            destructive: true,
            steps: [{ title: "Disable " + unit, verb: "service-disable", args: [unit] }]
        })
    }
    function toggleStartup(file, on) {
        win.run("perf", [{ title: (on ? "Start at login: " : "Do not start at login: ") + file,
                           cli: ["perf", "autostart", on ? "enable" : "disable", file] }])
    }

    title: "Performance & power"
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
            heading: "Processor"
            visible: page.status !== null
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s4
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Plain {
                        text: "CPU governor: " + (page.status && page.status.governor ? page.status.governor : "not available")
                        font.weight: Font.DemiBold
                    }
                    Plain {
                        text: "How fast the cores clock up. performance keeps them high; powersave saves energy. Resets at reboot unless a power profile sets it."
                        opacity: 0.7
                    }
                }
                QQC2.ComboBox {
                    id: governor
                    model: page.status ? page.status.governors : []
                    currentIndex: page.status ? Math.max(0, page.status.governors.indexOf(page.status.governor)) : 0
                    enabled: model.length > 0
                }
                WButton {
                    text: "Apply…"
                    enabled: !Backend.busy && governor.model.length > 0
                    onClicked: page.apply("Set the CPU governor", "All cores use " + governor.currentText + " until the next restart.", "perf-governor", [governor.currentText])
                }
            }
            RowLayout {
                Layout.fillWidth: true
                visible: page.status !== null && page.status.profiles.length > 0
                spacing: Washi.s3
                Plain {
                    text: "Power profile"
                    font.weight: Font.DemiBold
                    Layout.fillWidth: true
                }
                Repeater {
                    model: page.status ? page.status.profiles : []
                    WButton {
                        required property string modelData
                        text: modelData
                        kind: page.status && page.status.profile === modelData ? "primary" : "secondary"
                        enabled: !Backend.busy
                        onClicked: page.profile(modelData)
                    }
                }
            }
            WLabel {
                visible: page.status !== null && page.status.profiles.length === 0
                text: "power-profiles-daemon is not running: install and enable it for laptop-style profiles."
                opacity: 0.7
            }
        }

        Card {
            heading: "Memory"
            visible: page.status !== null
            Plain {
                text: page.status === null ? "" : "zram (compressed swap in RAM): "
                    + (page.status.zram.active ? "on" + (page.status.zram.size_mib !== null ? ", " + page.status.zram.size_mib + " MiB" : "") : "off")
                font.weight: Font.DemiBold
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                QQC2.ComboBox {
                    id: zramSize
                    model: page.zramSizes
                    Layout.preferredWidth: Kirigami.Units.gridUnit * 18
                }
                WButton {
                    text: "Turn on…"
                    enabled: !Backend.busy
                    onClicked: zramSize.currentIndex === 0
                        ? page.apply("Turn on zram", "Compressed swap in RAM, sized automatically. Kept after reboot.", "perf-zram-on", [])
                        : page.apply("Turn on zram", "Compressed swap of " + zramSize.currentText + " MiB. Kept after reboot.", "perf-zram-on-size", [zramSize.currentText])
                }
                WButton {
                    text: "Turn off…"
                    enabled: !Backend.busy && page.status !== null && page.status.zram.active
                    onClicked: page.apply("Turn off zram", "The compressed swap is released and not created at the next boot.", "perf-zram-off", [])
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Plain {
                        text: "Swappiness: " + (page.status && page.status.swappiness !== null ? page.status.swappiness : "?")
                        font.weight: Font.DemiBold
                    }
                    Plain {
                        text: "0-200. Lower keeps programs in RAM longer; with zram 100 or more is common. Default 60."
                        opacity: 0.7
                    }
                }
                QQC2.SpinBox {
                    id: swappiness
                    from: 0
                    to: 200
                    value: page.status && page.status.swappiness !== null ? page.status.swappiness : 60
                }
                WButton {
                    text: "Apply…"
                    enabled: !Backend.busy
                    onClicked: page.apply("Set swappiness", "vm.swappiness = " + swappiness.value + ", now and after reboot.", "perf-swappiness", [String(swappiness.value)])
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Washi.s3
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Plain {
                        text: "Transparent hugepages: " + (page.status && page.status.thp ? page.status.thp : "not available")
                        font.weight: Font.DemiBold
                    }
                    Plain {
                        text: "madvise (default) is the safe choice; always can speed up some workloads and slow others; never avoids latency spikes."
                        opacity: 0.7
                    }
                }
                QQC2.ComboBox {
                    id: thp
                    model: page.status ? page.status.thp_choices : []
                    currentIndex: page.status ? Math.max(0, page.status.thp_choices.indexOf(page.status.thp)) : 0
                    enabled: model.length > 0
                }
                WButton {
                    text: "Apply…"
                    enabled: !Backend.busy && thp.model.length > 0
                    onClicked: page.apply("Set hugepages", "Mode " + thp.currentText + ", now and after reboot.", "perf-thp", [thp.currentText])
                }
            }
        }

        Card {
            heading: "Disks"
            visible: page.status !== null && page.status.disks.length > 0
            Repeater {
                model: page.status ? page.status.disks : []
                RowLayout {
                    id: diskRow
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: Washi.s3
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Plain {
                            text: diskRow.modelData.name + " · " + (diskRow.modelData.rotational ? "hard disk" : "SSD / NVMe")
                            font.weight: Font.DemiBold
                        }
                        Plain {
                            text: "I/O scheduler: " + diskRow.modelData.scheduler + ". SSDs do well with none or mq-deadline, hard disks with bfq."
                            opacity: 0.7
                        }
                    }
                    QQC2.ComboBox {
                        id: sched
                        model: diskRow.modelData.choices
                        currentIndex: Math.max(0, diskRow.modelData.choices.indexOf(diskRow.modelData.scheduler))
                    }
                    WButton {
                        text: "Apply…"
                        enabled: !Backend.busy
                        onClicked: page.apply("Set the I/O scheduler of " + diskRow.modelData.name, diskRow.modelData.name + " uses " + sched.currentText + ", now and after reboot.", "perf-scheduler", [diskRow.modelData.name, sched.currentText])
                    }
                }
            }
        }

        Card {
            heading: "Last boot" + (page.boot && page.boot.summary ? ": " + page.boot.summary.replace("Startup finished in ", "") : "")
            visible: page.boot !== null
            WLabel {
                text: "Slowest services at the last boot. Disabling one that you do not need makes the next boot faster."
                opacity: 0.7
            }
            Repeater {
                model: page.boot ? page.boot.units.slice(0, 12) : []
                RowLayout {
                    id: blameRow
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: Washi.s3
                    Plain {
                        text: blameRow.modelData.seconds.toFixed(1) + " s"
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 4
                        Layout.fillWidth: false
                    }
                    Plain {
                        text: blameRow.modelData.unit
                        font.family: "monospace"
                        wrapMode: Text.WrapAnywhere
                    }
                    WButton {
                        text: "Disable…"
                        enabled: !Backend.busy && !blameRow.modelData.protected && blameRow.modelData.unit.endsWith(".service")
                        onClicked: page.disableUnit(blameRow.modelData.unit)
                    }
                }
            }
        }

        Card {
            heading: "Programs started at login (" + page.startup.length + ")"
            visible: page.startup.length > 0
            Repeater {
                model: page.startup
                WCheck {
                    id: startRow
                    required property var modelData
                    text: modelData.name + (modelData.system ? "" : "  (yours)")
                    checked: modelData.enabled
                    onToggled: page.toggleStartup(modelData.file, checked)
                }
            }
            WLabel {
                text: "Only this account is changed; the system's list in /etc/xdg/autostart stays as it is."
                opacity: 0.7
            }
        }

        Card {
            heading: "Graphics"
            WLabel {
                visible: page.gpus.length === 0
                text: "No graphics card reported."
                opacity: 0.7
            }
            Repeater {
                model: page.gpus
                Plain {
                    required property var modelData
                    text: modelData.vendor.toUpperCase() + " " + modelData.card + " · driver " + modelData.driver
                        + (modelData.busy_percent !== null ? " · " + modelData.busy_percent + "% busy" : "")
                        + (modelData.vram_total_mib !== null ? " · " + modelData.vram_used_mib + " / " + modelData.vram_total_mib + " MiB" : "")
                        + (modelData.temp_c !== null ? " · " + modelData.temp_c + " °C" : "")
                }
            }
            ActionRow {
                title: "Driver profile"
                text: "Install the drivers that match this hardware (NVIDIA, AMD, hybrid graphics). Details on the Hardware page."
                buttonText: "Apply…"
                onClicked: page.win.confirmRun("perf", {
                    title: "Apply driver profiles",
                    message: "Installs or switches the drivers recommended for this hardware. A snapshot is taken first.",
                    confirmText: "Apply",
                    steps: [{ title: "Apply driver profiles", verb: "hw-apply", args: [] }]
                })
            }
            ActionRow {
                title: "Hardware details"
                text: "Devices, driver profiles and gpu-unlock."
                buttonText: "Open Hardware"
                onClicked: page.win.currentPage = "hardware"
            }
        }
    }
}
