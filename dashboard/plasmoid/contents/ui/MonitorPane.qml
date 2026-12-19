/*
Monitor pane: CPU, memory, GPU, network, disk and battery as tiles; per-core load, sensors and the
busiest processes when the cell has room; history graphs when it has more. It never scrolls: what
does not fit is simply not shown (the tiers below), so nothing is ever hidden behind a scrollbar.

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
    spacing: 10
    clip: true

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
    property real daemonMhz: 0
    property int daemonTemp: -1
    readonly property real cpuMhz: daemonMhz > 0 ? daemonMhz
        : (cores.length > 0 ? cores.reduce((a, c) => a + c.f, 0) / cores.length : 0)
    readonly property int cpuTemp: daemonTemp > 0 ? daemonTemp
        : ((temps.find(t => t.l === "CPU") || { c: -1 }).c)
    property string uptime: ""
    property int interval: 2000
    // the details the daemon does not carry (monitor-extra.sh)
    property var cores: []            // [{p: percent, f: MHz}]
    property real cachedMib: 0
    property var disks: []            // [{m, used, size}]
    property var procs: []            // [{n, cpu, mib}]
    property var temps: []            // [{l, c}]
    property var fans: []             // [rpm]
    property real gpuVramUsed: 0
    property real gpuVramTotal: 0
    property real gpuWatts: -1
    property real gpuClock: 0
    property string gpuPstate: ""
    property int batPct: -1
    property string batState: ""
    property real batWatts: 0
    property int taskCount: 0
    property real rxRate: 0
    property real txRate: 0
    property var netPrev: null
    readonly property string extraPath: Qt.resolvedUrl("../code/monitor-extra.sh").toString().replace(/^file:\/\//, "")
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
        awake: root.visible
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
            root.daemonMhz = m.cpu_freq_mhz || 0
            root.daemonTemp = m.cpu_temp === null || m.cpu_temp === undefined ? -1 : m.cpu_temp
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
        connectedSources: root.visible && daemon.settled && !daemon.live ? ["sh " + JSON.stringify(root.helperPath)] : []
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

    // ---- the extra sampler
    function parseExtra(text) {
        const cores = [], disks = [], procs = [], temps = [], fans = []
        let rx = 0, tx = 0
        for (const raw of text.split("\n")) {
            const p = raw.trim().split(/\s+/)
            switch (p[0]) {
            case "core":  cores.push({ p: parseInt(p[2]) || 0, f: parseInt(p[3]) || 0 }); break
            case "mem2":  root.cachedMib = parseFloat(p[1]) || 0; break
            case "disk":  disks.push({ m: p[1], used: parseFloat(p[2]) || 0, size: parseFloat(p[3]) || 1 }); break
            case "net":   if (!/^(docker|br-|veth|virbr)/.test(p[1])) { rx += parseFloat(p[2]) || 0; tx += parseFloat(p[3]) || 0 } break
            case "proc":  procs.push({ n: (p[1] || "").replace(/_/g, " "), cpu: parseFloat(p[2]) || 0, mib: parseInt(p[3]) || 0 }); break
            case "temp":  temps.push({ l: p[1], c: parseInt(p[2]) }); break
            case "fan":   fans.push(parseInt(p[2]) || 0); break
            case "gpu2":  root.gpuVramUsed = parseFloat(p[1]) || 0; root.gpuVramTotal = parseFloat(p[2]) || 0
                          root.gpuWatts = parseFloat(p[3]); root.gpuClock = parseFloat(p[4]) || 0; root.gpuPstate = p[6] || ""; break
            case "bat":   root.batPct = parseInt(p[1]); root.batState = (p[2] || "").replace(/_/g, " "); root.batWatts = parseFloat(p[3]) || 0; break
            case "tasks": root.taskCount = parseInt(p[2]) || 0; break
            }
        }
        root.cores = cores; root.disks = disks; root.procs = procs; root.temps = temps; root.fans = fans
        const now = Date.now()
        if (root.netPrev && now > root.netPrev.t) {
            const dt = (now - root.netPrev.t) / 1000
            root.rxRate = Math.max(0, (rx - root.netPrev.rx) / dt)
            root.txRate = Math.max(0, (tx - root.netPrev.tx) / dt)
        }
        root.netPrev = { t: now, rx: rx, tx: tx }
    }
    P5Support.DataSource {
        id: extra
        engine: "executable"
        interval: 3000
        connectedSources: root.visible ? ["sh " + JSON.stringify(root.extraPath)] : []
        onNewData: (source, data) => root.parseExtra(data["stdout"] || "")
    }

    function rate(b) {
        return b >= 1048576 ? (b / 1048576).toFixed(1) + " MB/s" : Math.round(b / 1024) + " kB/s"
    }
    function gib(mib) { return (mib / 1024).toFixed(mib >= 10240 ? 0 : 1) }
    function heat(v, hot) { return v >= hot ? pal.negative : (v >= hot * 0.8 ? pal.neutral : pal.positive) }

    // ---- summary tiles
    component Tile: Rectangle {
        id: tile
        property string label: ""
        property string value: "—"
        property string sub: ""
        property real fraction: -1       // 0..1, -1 = no bar
        property color tint: pal.positive
        Layout.fillWidth: true
        Layout.preferredHeight: pal.gw(82)
        Layout.minimumWidth: pal.gw(140)
        radius: pal.r(10)
        color: pal.sunken
        border.width: 0

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 2
            Controls.Label {
                text: tile.label
                color: pal.dim
                font.pixelSize: pal.fw(9)
                font.letterSpacing: 0.8
                font.capitalization: Font.AllUppercase
            }
            Controls.Label {
                text: tile.value
                color: pal.text
                font.pixelSize: pal.fw(22)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
            Controls.Label {
                text: tile.sub
                color: pal.faint
                font.pixelSize: pal.fw(10)
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
            Item { Layout.fillHeight: true }
            Rectangle {
                visible: tile.fraction >= 0
                Layout.fillWidth: true
                Layout.preferredHeight: 4
                radius: pal.r(2)
                color: pal.line
                Rectangle {
                    width: parent.width * Math.max(0, Math.min(1, tile.fraction))
                    height: parent.height
                    radius: pal.r(2)
                    color: tile.tint
                    Behavior on width { NumberAnimation { duration: 250; easing.type: Easing.OutCubic } }
                }
            }
        }
    }

    readonly property int tileCount: 4 + (root.gpuName !== "" ? 1 : 0) + (root.batPct >= 0 ? 1 : 0)
    readonly property int tileCols: Math.max(1, Math.min(root.tileCount, Math.floor((root.width + 8) / pal.gw(144))))
    readonly property int tileRows: Math.ceil(root.tileCount / root.tileCols)
    readonly property int tilesH: root.tileRows * pal.gw(82) + (root.tileRows - 1) * 8
    readonly property int coresNeed: root.tilesH + 10 + pal.gw(78)
    readonly property int listsNeed: root.coresNeed + 10 + pal.gw(128)
    readonly property int graphsNeed: root.listsNeed + 10 + pal.gw(120)

    GridLayout {
        Layout.fillWidth: true
        columns: root.tileCols
        columnSpacing: 8
        rowSpacing: 8

        Tile {
            label: "Processor"
            value: root.loaded ? Math.round(root.cpu) + "%" : "—"
            sub: root.loaded ? "load " + root.load1.toFixed(2) + "  ·  " + (root.cpuMhz > 0 ? (root.cpuMhz / 1000).toFixed(1) + " GHz" : root.taskCount + " tasks")
                               + (root.cpuTemp > 0 ? "  ·  " + root.cpuTemp + "°C" : "") : "reading…"
            fraction: root.cpu / 100
            tint: root.heat(root.cpu, 100)
        }
        Tile {
            label: "Memory"
            value: root.loaded ? root.gib(root.memUsed) + " GiB" : "—"
            sub: root.loaded ? "of " + root.gib(root.memTotal) + "  ·  cache " + root.gib(root.cachedMib)
                               + (root.swapTotal > 0 ? "  ·  swap " + root.gib(root.swapUsed) : "") : ""
            fraction: root.memTotal > 0 ? root.memUsed / root.memTotal : 0
            tint: root.heat(100 * root.memUsed / Math.max(1, root.memTotal), 100)
        }
        Tile {
            visible: root.gpuName !== ""
            label: root.gpuName || "GPU"
            value: Math.round(Math.max(0, root.gpuUtil)) + "%"
            sub: (root.gpuVramTotal > 0 ? root.gib(root.gpuVramUsed) + "/" + root.gib(root.gpuVramTotal) + " GiB" : "")
                 + (root.gpuWatts >= 0 ? "  ·  " + Math.round(root.gpuWatts) + " W" : "")
                 + (root.gpuTemp > 0 ? "  ·  " + root.gpuTemp + "°C" : "")
            fraction: Math.max(0, root.gpuUtil) / 100
            tint: root.heat(Math.max(0, root.gpuUtil), 100)
        }
        Tile {
            label: "Network"
            value: "↓ " + root.rate(root.rxRate)
            sub: "↑ " + root.rate(root.txRate)
            tint: pal.accent
        }
        Tile {
            label: root.disks.length > 0 ? "Disk " + root.disks[0].m : "Disk"
            value: root.disks.length > 0 ? Math.round(100 * root.disks[0].used / root.disks[0].size) + "%" : "—"
            sub: root.disks.length > 0 ? root.gib(root.disks[0].used / 1048576) + " of " + root.gib(root.disks[0].size / 1048576) + " GiB" : ""
            fraction: root.disks.length > 0 ? root.disks[0].used / root.disks[0].size : -1
            tint: root.heat(root.disks.length > 0 ? 100 * root.disks[0].used / root.disks[0].size : 0, 100)
        }
        Tile {
            visible: root.batPct >= 0
            label: "Battery"
            value: root.batPct + "%"
            sub: root.batState + (root.batWatts > 0 ? "  ·  " + root.batWatts + " W" : "") + "  ·  up " + root.uptime
            fraction: root.batPct / 100
            tint: root.batPct <= 15 ? pal.negative : (root.batPct <= 30 ? pal.neutral : pal.positive)
        }
    }

    // ---- every thread's load (what a single CPU figure hides)
    ColumnLayout {
        visible: root.height >= root.coresNeed && root.cores.length > 0
        Layout.fillWidth: true
        spacing: 4
        Controls.Label {
            text: "Threads  ·  " + root.cores.length
            color: pal.dim; font.pixelSize: pal.fw(9); font.letterSpacing: 0.8
            font.capitalization: Font.AllUppercase
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: pal.gw(56)
            spacing: 3
            Repeater {
                model: root.cores
                delegate: Rectangle {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: pal.r(3)
                    color: pal.sunken
                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: Math.max(2, parent.height * modelData.p / 100)
                        radius: pal.r(3)
                        color: root.heat(modelData.p, 100)
                        Behavior on height { NumberAnimation { duration: 250 } }
                    }
                    Tip { shown: coreHover.hovered; text: modelData.p + "%  ·  " + modelData.f + " MHz" }
                    HoverHandler { id: coreHover }
                }
            }
        }
    }

    // ---- busiest processes and sensors
    RowLayout {
        visible: root.height >= root.listsNeed
        Layout.fillWidth: true
        Layout.preferredHeight: pal.gw(128)
        spacing: 14

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            spacing: 3
            Controls.Label {
                text: "Busiest processes"
                color: pal.dim; font.pixelSize: pal.fw(9); font.letterSpacing: 0.8
                font.capitalization: Font.AllUppercase
            }
            Repeater {
                model: root.procs
                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    Controls.Label { text: modelData.n; color: pal.text; font.pixelSize: pal.fw(11); elide: Text.ElideRight; Layout.fillWidth: true }
                    Controls.Label { text: modelData.cpu.toFixed(0) + "%"; color: pal.dim; font.pixelSize: pal.fw(11); Layout.preferredWidth: pal.gw(38); horizontalAlignment: Text.AlignRight }
                    Controls.Label { text: root.gib(modelData.mib) + " GiB"; color: pal.faint; font.pixelSize: pal.fw(11); Layout.preferredWidth: pal.gw(62); horizontalAlignment: Text.AlignRight }
                }
            }
            Item { Layout.fillHeight: true }
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            spacing: 3
            Controls.Label {
                text: "Sensors"
                color: pal.dim; font.pixelSize: pal.fw(9); font.letterSpacing: 0.8
                font.capitalization: Font.AllUppercase
            }
            Repeater {
                model: root.temps
                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    Controls.Label { text: modelData.l; color: pal.text; font.pixelSize: pal.fw(11); Layout.fillWidth: true }
                    Controls.Label { text: modelData.c + "°C"; color: root.heat(modelData.c, 90); font.pixelSize: pal.fw(11); font.bold: true }
                }
            }
            Repeater {
                model: root.fans
                delegate: RowLayout {
                    required property var modelData
                    required property int index
                    visible: modelData > 0
                    Layout.fillWidth: true
                    Controls.Label { text: "Fan " + (index + 1); color: pal.text; font.pixelSize: pal.fw(11); Layout.fillWidth: true }
                    Controls.Label { text: modelData + " rpm"; color: pal.dim; font.pixelSize: pal.fw(11) }
                }
            }
            Item { Layout.fillHeight: true }
        }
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
            color: pal.dim; font.pixelSize: pal.fw(9); font.letterSpacing: 0.7
            font.capitalization: Font.AllUppercase
        }
        Canvas {
            id: cv
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: pal.gw(60)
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
        visible: root.height >= root.graphsNeed
        Layout.fillWidth: true
        Layout.fillHeight: true
        spacing: 10
        Graph { label: "CPU"; values: root.cpuHist; tint: pal.positive }
        Graph { label: "Memory"; values: root.memHist; tint: pal.accent }
        Graph { visible: root.gpuName !== ""; label: root.gpuName || "GPU"; values: root.gpuHist; tint: pal.neutral }
    }

    Item { Layout.fillHeight: true; visible: root.height < root.graphsNeed }

}
