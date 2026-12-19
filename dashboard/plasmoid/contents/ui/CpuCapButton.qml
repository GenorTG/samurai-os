/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

CPU speed cap for the status strip: one click caps the clock, and "auto step down" lowers
the cap one step whenever the CPU sits at its thermal limit (the logic is the standalone
CPU Speed Cap widget's, cpucap-logic.js). It changes only scaling_max_freq, through the
polkit-guarded root helper /usr/lib/samurai/cpucap-set (no password from the desktop session).
*/
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support
import "../code/cpucap-logic.js" as Logic

Rectangle {
    id: cap

    DesktopPalette { id: pal }

    property string storedCap: "uncap" // the cap the user chose (saved in cpucap.json), "uncap" or e.g. "3.4"
    property string pendingCap: ""
    property int enforceTries: 0
    property double lastEnforce: 0
    readonly property string current: Logic.shownCap(reading, storedCap, enforceTries < 3)   // "uncap", "3.4", "" before the first read
    property string error: ""
    property string lastAction: ""
    property var reading: Logic.parseReading("")
    property bool applying: false
    property double lastChange: 0
    property bool autoOn: false
    property int stepDelay: 30
    property string stepList: "3.0, 3.2, 3.4, 3.6, 3.8"

    readonly property var steps: Logic.usableSteps(Logic.parseSteps(stepList).steps, reading)
    readonly property var limit: Logic.throttleLimit(reading, false, 90)
    readonly property string badge: current === "uncap" ? "MAX" : (current === "" ? "?" : current)
    readonly property bool capped: current !== "uncap" && current !== ""
    readonly property string tempText: reading.temp === null ? "no CPU temperature sensor"
        : "CPU " + Math.round(reading.temp) + "\u00b0C, limit " + limit.limit + "\u00b0C"

    readonly property string codeDir: decodeURIComponent(Qt.resolvedUrl("../code/").toString().replace(/^file:\/\//, ""))
    readonly property string readCommand: "sh " + JSON.stringify(codeDir + "cpucap-read.sh")
    readonly property string stateSh: "sh " + JSON.stringify(codeDir + "state.sh")
    readonly property string confPath: "~/.config/samurai/cpucap.json"

    // The button belongs to the samurai-cpucap package: no helper installed, no button.
    property bool installed: false
    visible: installed
    implicitWidth: installed ? row.implicitWidth + pal.gb(20) : 0
    implicitHeight: pal.gb(34)
    radius: pal.r(9)
    color: mouse.containsMouse ? pal.surfaceHi : "transparent"
    border.width: 1
    border.color: autoOn ? pal.accent : pal.line

    readonly property string detectCommand: "sh -c 'test -x /usr/lib/samurai/cpucap-set && echo yes || echo no'"
    function detect() { runner.connectSource(detectCommand) }
    function refresh() { runner.connectSource(readCommand) }
    function apply(key) {
        error = ""
        applying = true
        lastChange = Date.now()
        pendingCap = key
        runner.connectSource("pkexec /usr/lib/samurai/cpucap-set " + key)
    }
    function choose(key) { lastAction = ""; enforceTries = 0; apply(key) }
    // The cap is a setting, not a snapshot: when anything raises the CPU's limit above what the user
    // chose (a reboot, a power-profile or AC change, another tool) the app puts the chosen cap back.
    // Three tries, 10 s apart, then it stops and shows what is really in force.
    function enforce() {
        if (applying || storedCap === "uncap" || !reading.cpus.length)
            return
        if (Logic.ceiling(reading) <= Logic.toKhz(storedCap) + 10000) {
            enforceTries = 0
            return
        }
        const now = Date.now()
        if (enforceTries >= 3 || now - lastEnforce < 10000)
            return
        lastEnforce = now
        enforceTries++
        lastAction = "limit was raised to " + Logic.formatGhz(Logic.ceiling(reading)) + " GHz, set back to " + storedCap + " GHz"
        apply(storedCap)
    }
    function saveConf() {
        runner.connectSource(stateSh + " write " + confPath + " "
            + JSON.stringify(JSON.stringify({ auto: autoOn, delay: stepDelay, steps: stepList, cap: storedCap })))
    }
    function autoStep() {
        if (!autoOn || applying || !reading.cpus.length)
            return
        const now = Date.now()
        if (!Logic.isHit(reading, limit.trigger, now, lastChange, stepDelay))
            return
        const next = Logic.nextStepDown(reading, steps, storedCap)
        const seen = Qt.formatTime(new Date(now), "HH:mm") + ": " + Math.round(reading.temp) + "\u00b0C, "
        if (next === null) {
            lastAction = seen + "already at the lowest step"
        } else {
            lastAction = seen + "stepped down to " + next + " GHz"
            apply(next)
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            if (source === cap.detectCommand) {
                cap.installed = data.stdout.trim() === "yes"
                if (cap.installed) cap.refresh()      // first reading at once, not one timer interval later
            } else if (source === cap.readCommand) {
                if (data["exit code"] === 0) {
                    cap.reading = Logic.parseReading(data.stdout)
                    cap.enforce()
                    cap.autoStep()
                }
            } else if (source.indexOf(" read ") > 0) {
                try {
                    const c = JSON.parse(data.stdout)
                    cap.autoOn = c.auto === true
                    if (c.delay > 0) cap.stepDelay = c.delay
                    if (c.steps) cap.stepList = c.steps
                    if (c.cap) cap.storedCap = c.cap
                } catch (e) { /* no saved settings yet */ }
            } else if (source.indexOf("cpucap-set") > 0) {
                cap.applying = false
                if (data["exit code"] !== 0) {
                    cap.error = (data.stderr || "").trim() || "Could not set the limit"
                } else if (cap.pendingCap !== "") {
                    cap.storedCap = cap.pendingCap      // remembered, so the badge shows the choice, not the clock
                    cap.saveConf()
                }
                cap.pendingCap = ""
                cap.refresh()
            }
        }
    }
    Component.onCompleted: runner.connectSource(stateSh + " read " + confPath)

    Timer {
        interval: cap.autoOn ? 3000 : (cap.storedCap !== "uncap" ? 10000 : 30000)
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: { if (cap.installed) cap.refresh(); else cap.detect() }
    }

    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: 6
        Kirigami.Icon {
            implicitWidth: pal.gb(14)
            implicitHeight: pal.gb(14)
            source: "cpu"
            isMask: true
            color: cap.capped ? pal.accent : pal.text
        }
        Controls.Label {
            text: cap.badge + (cap.capped ? " GHz" : "")
            color: cap.capped ? pal.accent : pal.text
            font.pixelSize: pal.fb(11)
            font.bold: true
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        // right-click is ours too: left unaccepted it falls through to Plasma's "Configure Samurai strip"
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: { menu.visualParent = cap; menu.openRelative() }
    }

    // A panel is a 46 px window: a QtQuick popup would be clipped or flicker there. The native
    // Plasma tooltip is placed by the shell, clear of the pointer, and never blinks.
    PlasmaCore.ToolTipArea {
        anchors.fill: parent
        mainText: "CPU speed cap: " + (cap.current === "uncap" ? "uncapped" : cap.badge + " GHz") + (cap.autoOn ? ", auto step down on" : "")
        subText: cap.tempText + (cap.error ? "\n" + cap.error : (cap.lastAction ? "\n" + cap.lastAction : ""))
    }

    PlasmaExtras.Menu {
        id: menu
        placement: PlasmaExtras.Menu.BottomPosedRightAlignedPopup
        PlasmaExtras.MenuItem { text: cap.tempText; enabled: false }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem { text: "Uncapped"; checkable: true; checked: cap.current === "uncap"; onClicked: { cap.choose("uncap"); checked = Qt.binding(() => cap.current === "uncap") } }
        PlasmaExtras.MenuItem { text: "Cap at 3.8 GHz"; visible: cap.steps.indexOf("3.8") >= 0; checkable: true; checked: cap.current === "3.8"; onClicked: { cap.choose("3.8"); checked = Qt.binding(() => cap.current === "3.8") } }
        PlasmaExtras.MenuItem { text: "Cap at 3.6 GHz"; visible: cap.steps.indexOf("3.6") >= 0; checkable: true; checked: cap.current === "3.6"; onClicked: { cap.choose("3.6"); checked = Qt.binding(() => cap.current === "3.6") } }
        PlasmaExtras.MenuItem { text: "Cap at 3.4 GHz"; visible: cap.steps.indexOf("3.4") >= 0; checkable: true; checked: cap.current === "3.4"; onClicked: { cap.choose("3.4"); checked = Qt.binding(() => cap.current === "3.4") } }
        PlasmaExtras.MenuItem { text: "Cap at 3.2 GHz"; visible: cap.steps.indexOf("3.2") >= 0; checkable: true; checked: cap.current === "3.2"; onClicked: { cap.choose("3.2"); checked = Qt.binding(() => cap.current === "3.2") } }
        PlasmaExtras.MenuItem { text: "Cap at 3.0 GHz"; visible: cap.steps.indexOf("3.0") >= 0; checkable: true; checked: cap.current === "3.0"; onClicked: { cap.choose("3.0"); checked = Qt.binding(() => cap.current === "3.0") } }
        PlasmaExtras.MenuItem { separator: true }
        PlasmaExtras.MenuItem {
            text: "Auto step down when hot"
            checkable: true
            checked: cap.autoOn
            onClicked: { checked = Qt.binding(() => cap.autoOn); cap.autoOn = !cap.autoOn; cap.lastChange = 0; cap.lastAction = ""; cap.saveConf() }
        }
    }
}
