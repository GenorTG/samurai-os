/*
Monitor pane: CPU, memory, swap and GPU, drawn as plain bars.

The bars are hand-drawn on purpose: QtQuick Controls' ProgressBar picks up the Plasma
style, and that style needs a sized background -- it throws at desktop sizes.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support

ColumnLayout {
    id: root
    spacing: 16

    DesktopPalette { id: pal }

    property real cpu: 0
    property real memUsed: 0
    property real memTotal: 1
    property real swapUsed: 0
    property real swapTotal: 0
    property real gpuUtil: -1
    property string gpuName: ""
    property int gpuTemp: -1
    property real load1: 0
    property string uptime: ""
    property int interval: 2000

    readonly property string helperPath: Qt.resolvedUrl("../code/monitor.sh").toString().replace(/^file:\/\//, "")

    function uptimeText(mins) {
        return mins >= 1440 ? Math.floor(mins / 1440) + "d " + Math.floor((mins % 1440) / 60) + "h"
             : mins >= 60 ? Math.floor(mins / 60) + "h " + (mins % 60) + "m"
             : mins + "m"
    }

    DesktopState {
        id: daemon
        interval: Math.max(1000, root.interval)
        onSnapshotChanged: {
            const m = daemon.metrics
            if (!m || !daemon.live)
                return
            root.cpu = m.cpu
            root.memUsed = m.mem_used_mib
            root.memTotal = m.mem_total_mib || 1
            root.swapUsed = m.swap_used_mib
            root.swapTotal = m.swap_total_mib
            root.load1 = m.load[0]
            root.uptime = root.uptimeText(m.uptime_min)
            if (m.gpu && m.gpu.state === "active" && m.gpu.util !== null) {
                root.gpuUtil = m.gpu.util
                root.gpuTemp = m.gpu.temp === null ? -1 : m.gpu.temp
                root.gpuName = m.gpu.name.replace(/^NVIDIA\s+(GeForce\s+)?/, "")
            }
        }
    }

    P5Support.DataSource {
        id: probe
        engine: "executable"
        interval: root.interval
        connectedSources: daemon.settled && !daemon.live ? ["sh " + JSON.stringify(root.helperPath)] : []
        onNewData: (source, data) => {
            const lines = (data["stdout"] || "").trim().split("\n")
            for (let n = 0; n < lines.length; n++) {
                const line = lines[n].trim()
                if (line === "")
                    continue
                const sp = line.indexOf(" ")
                const key = sp < 0 ? line : line.slice(0, sp)
                const parts = (sp < 0 ? "" : line.slice(sp + 1).trim()).split(/\s+/)
                switch (key) {
                case "cpu":  root.cpu = parseFloat(parts[0]) || 0; break
                case "mem":  root.memUsed = parseFloat(parts[0]) || 0
                             root.memTotal = parseFloat(parts[1]) || 1; break
                case "swap": root.swapUsed = parseFloat(parts[0]) || 0
                             root.swapTotal = parseFloat(parts[1]) || 0; break
                case "load": root.load1 = parseFloat(parts[0]) || 0; break
                case "up": {
                    const mins = parseInt(parts[0]) || 0
                    root.uptime = mins >= 1440 ? Math.floor(mins / 1440) + "d " + Math.floor((mins % 1440) / 60) + "h"
                                : mins >= 60 ? Math.floor(mins / 60) + "h " + (mins % 60) + "m"
                                : mins + "m"
                    break
                }
                case "gpu": {
                    const bits = line.slice(4).split("|")
                    if (bits.length >= 3) {
                        root.gpuUtil = parseFloat(bits[0]) || 0
                        root.gpuTemp = parseInt(bits[1]) || -1
                        root.gpuName = bits[2].trim().replace(/^NVIDIA\s+(GeForce\s+)?/, "")
                    }
                    break
                }
                }
            }
        }
    }

    component Bar: ColumnLayout {
        id: bar
        property string label: ""
        property real value: 0        // 0..1
        property string detail: ""
        spacing: 3
        Layout.fillWidth: true

        RowLayout {
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing
            Controls.Label {
                text: bar.label
                color: pal.dim
                font.pixelSize: 9
                font.letterSpacing: 0.7
                font.capitalization: Font.AllUppercase
            }
            Item { Layout.fillWidth: true }
            Controls.Label {
                text: bar.detail
                color: pal.text
                font.pixelSize: 11
                font.bold: true
            }
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 8
            radius: 4
            color: pal.sunken
            Rectangle {
                width: Math.max(3, parent.width * Math.max(0, Math.min(1, bar.value)))
                height: parent.height
                radius: 4
                color: bar.value > 0.85 ? pal.negative : (bar.value > 0.65 ? pal.neutral : pal.positive)
                Behavior on width { NumberAnimation { duration: 250; easing.type: Easing.OutCubic } }
                Behavior on color { ColorAnimation { duration: 250 } }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 14
        Layout.topMargin: 2

        Controls.Label {
            text: Math.round(root.cpu) + "%"
            color: root.cpu > 85 ? pal.negative : pal.text
            font.pixelSize: 34
            font.weight: Font.DemiBold
        }
        ColumnLayout {
            spacing: -2
            Controls.Label {
                text: "processor"
                color: pal.dim
                font.pixelSize: 9
                font.letterSpacing: 1.0
                font.capitalization: Font.AllUppercase
            }
            Controls.Label {
                text: "load " + root.load1.toFixed(2) + "  ·  up " + root.uptime
                color: pal.faint
                font.pixelSize: 10
            }
        }
        Item { Layout.fillWidth: true }
    }

    Bar {
        label: "CPU"
        value: root.cpu / 100
        detail: Math.round(root.cpu) + "%  ·  load " + root.load1.toFixed(2)
    }
    Bar {
        label: "Memory"
        value: root.memTotal > 0 ? root.memUsed / root.memTotal : 0
        detail: Math.round(root.memUsed) + " / " + Math.round(root.memTotal) + " MiB"
    }
    Bar {
        label: "Swap"
        value: root.swapTotal > 0 ? root.swapUsed / root.swapTotal : 0
        detail: root.swapTotal > 0 ? Math.round(root.swapUsed) + " / " + Math.round(root.swapTotal) + " MiB"
                                   : "none"
    }
    Bar {
        visible: root.gpuName !== ""
        label: root.gpuName
        value: root.gpuUtil / 100
        detail: Math.round(root.gpuUtil) + "%" + (root.gpuTemp > 0 ? "  ·  " + root.gpuTemp + "°C" : "")
    }

    Item { Layout.fillHeight: true }

}
