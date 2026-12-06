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
    // nothing is shown as a number until a real sample arrived (a fresh widget used to
    // read "0 / 1 MiB" and "swap none")
    property bool loaded: false
    // last 120 samples (2 min at 1 s), drawn when the widget is tall enough (full screen)
    property var cpuHist: []
    property var memHist: []
    property var gpuHist: []
    function pushHist() {
        const add = (a, v) => { const n = a.slice(-119); n.push(v); return n }
        root.cpuHist = add(root.cpuHist, root.cpu)
        root.memHist = add(root.memHist, root.memTotal > 0 ? 100 * root.memUsed / root.memTotal : 0)
        if (root.gpuName !== "") root.gpuHist = add(root.gpuHist, Math.max(0, root.gpuUtil))
        root.loaded = true
    }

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
            // the daemon keeps two minutes of history: a full-screen Monitor draws it at once
            const h = daemon.snapshot.history
            if (h) {
                root.cpuHist = h.cpu
                root.memHist = h.mem
                root.gpuHist = h.gpu
            }
            root.loaded = true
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
            root.pushHist()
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
            text: root.loaded ? Math.round(root.cpu) + "%" : "—"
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
                text: root.loaded ? "load " + root.load1.toFixed(2) + "  ·  up " + root.uptime : "reading…"
                color: pal.faint
                font.pixelSize: 10
            }
        }
        Item { Layout.fillWidth: true }
    }

    Bar {
        label: "CPU"
        value: root.cpu / 100
        detail: root.loaded ? Math.round(root.cpu) + "%  ·  load " + root.load1.toFixed(2) : "—"
    }
    Bar {
        label: "Memory"
        value: root.memTotal > 0 ? root.memUsed / root.memTotal : 0
        detail: root.loaded ? Math.round(root.memUsed) + " / " + Math.round(root.memTotal) + " MiB" : "—"
    }
    Bar {
        label: "Swap"
        value: root.swapTotal > 0 ? root.swapUsed / root.swapTotal : 0
        detail: !root.loaded ? "—" : root.swapTotal > 0 ? Math.round(root.swapUsed) + " / " + Math.round(root.swapTotal) + " MiB"
                                   : "none"
    }
    Bar {
        visible: root.gpuName !== ""
        label: root.gpuName
        value: root.gpuUtil / 100
        detail: Math.round(root.gpuUtil) + "%" + (root.gpuTemp > 0 ? "  ·  " + root.gpuTemp + "°C" : "")
    }

    // ---- history: only when there is room (full screen or a tall cell)
    component Graph: ColumnLayout {
        id: gr
        property string label
        property var values: []
        property color tint: pal.accent
        spacing: 4
        Layout.fillWidth: true
        Layout.fillHeight: true
        Controls.Label {
            text: gr.label + "  ·  last 2 minutes"
            color: pal.dim; font.pixelSize: 9; font.letterSpacing: 0.7
            font.capitalization: Font.AllUppercase
        }
        Canvas {
            id: cv
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 60
            property var vals: gr.values
            onValsChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()
            onPaint: {
                const c = getContext("2d")
                c.reset()
                c.fillStyle = pal.sunken
                c.fillRect(0, 0, width, height)
                c.strokeStyle = Qt.rgba(pal.text.r, pal.text.g, pal.text.b, 0.08)
                for (let q = 1; q < 4; q++) {
                    c.beginPath(); c.moveTo(0, height * q / 4); c.lineTo(width, height * q / 4); c.stroke()
                }
                const v = gr.values
                if (v.length < 2) return
                const step = width / 119
                const x0 = width - (v.length - 1) * step
                c.beginPath()
                c.moveTo(x0, height)
                for (let i = 0; i < v.length; i++)
                    c.lineTo(x0 + i * step, height - height * Math.min(100, v[i]) / 100)
                c.lineTo(width, height)
                c.closePath()
                c.fillStyle = Qt.rgba(gr.tint.r, gr.tint.g, gr.tint.b, 0.25)
                c.fill()
                c.beginPath()
                for (let i = 0; i < v.length; i++) {
                    const x = x0 + i * step, y = height - height * Math.min(100, v[i]) / 100
                    if (i === 0) c.moveTo(x, y); else c.lineTo(x, y)
                }
                c.strokeStyle = gr.tint
                c.lineWidth = 1.5
                c.stroke()
            }
        }
    }

    ColumnLayout {
        visible: root.height > 420
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.topMargin: 8
        spacing: 12
        Graph { label: "CPU"; values: root.cpuHist; tint: pal.positive }
        Graph { label: "Memory"; values: root.memHist; tint: pal.accent }
        Graph { visible: root.gpuName !== ""; label: root.gpuName || "GPU"; values: root.gpuHist; tint: pal.neutral }
    }

    Item { Layout.fillHeight: true; visible: root.height <= 420 }

}
