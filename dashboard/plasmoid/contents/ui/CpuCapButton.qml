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
    property string stepList: Logic.DEFAULT_STEPS
    property bool customTemp: false   // step down at stepTemp instead of the sensor's limit
    property int stepTemp: 90
    property bool upOn: false         // step back up after upMinutes without a hit
    property int upMinutes: 5
    property string userCap: "uncap"  // the cap picked by hand: stepping up stops there
    property bool choosing: false
    property double lastHit: Date.now()

    readonly property var steps: Logic.usableSteps(Logic.parseSteps(stepList).steps, reading)
    readonly property string stepKey: steps.join(",")   // changes only when the speeds do, not on every reading
    readonly property var limit: Logic.throttleLimit(reading, customTemp, stepTemp)
    readonly property string badge: current === "uncap" ? "MAX" : (current === "" ? "?" : current)
    readonly property bool capped: current !== "uncap" && current !== ""
    readonly property string tempText: reading.temp === null ? "no CPU temperature sensor"
        : "CPU " + Math.round(reading.temp) + "\u00b0C, " + (customTemp ? "steps down at " : "limit ") + limit.limit + "\u00b0C"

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
        choosing = false
        lastChange = Date.now()
        pendingCap = key
        runner.connectSource("pkexec /usr/lib/samurai/cpucap-set " + key)
    }
    function choose(key) { lastAction = ""; enforceTries = 0; apply(key); choosing = true }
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
            + JSON.stringify(JSON.stringify({ auto: autoOn, delay: stepDelay, steps: stepList, cap: storedCap, custom: customTemp, temp: stepTemp,
                up: upOn, upMinutes: upMinutes, top: userCap })))
    }
    function autoStep() {
        if (!autoOn || applying || !reading.cpus.length)
            return
        const now = Date.now()
        if (reading.temp !== null && reading.temp >= limit.trigger)
            lastHit = now
        if (!Logic.isHit(reading, limit.trigger, now, lastChange, stepDelay)) {
            stepUp(now)
            return
        }
        const next = Logic.nextStepDown(reading, steps, storedCap)
        const seen = Qt.formatTime(new Date(now), "HH:mm") + ": " + Math.round(reading.temp) + "\u00b0C, "
        if (next === null) {
            lastAction = seen + "already at the lowest step"
        } else {
            lastAction = seen + "stepped down to " + next + " GHz"
            apply(next)
        }
    }

    // the quiet time counts from the last hit and from the last change, so it climbs one step per period
    function stepUp(now) {
        if (!upOn || reading.temp === null || now - Math.max(lastHit, lastChange) < upMinutes * 60000)
            return
        const next = Logic.nextStepUp(reading, steps, storedCap, userCap)
        if (next === null)
            return
        lastAction = Qt.formatTime(new Date(now), "HH:mm") + ": cool for " + upMinutes + " min, stepped up to "
            + (next === "uncap" ? "uncapped" : next + " GHz")
        apply(next)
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
                    cap.customTemp = c.custom === true
                    if (c.temp > 0) cap.stepTemp = c.temp
                    cap.upOn = c.up === true
                    if (c.upMinutes > 0) cap.upMinutes = c.upMinutes
                    cap.userCap = c.top || c.cap || "uncap"
                } catch (e) { /* no saved settings yet */ }
            } else if (source.indexOf("cpucap-set") > 0) {
                cap.applying = false
                if (data["exit code"] !== 0) {
                    cap.error = (data.stderr || "").trim() || "Could not set the limit"
                } else if (cap.pendingCap !== "") {
                    cap.storedCap = cap.pendingCap      // remembered, so the badge shows the choice, not the clock
                    if (cap.choosing) cap.userCap = cap.pendingCap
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
        onClicked: (event) => {
            const m = event.button === Qt.RightButton ? contextMenu : menu
            m.visualParent = cap
            m.openRelative()
        }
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
        PlasmaExtras.MenuItem { id: speedEnd; separator: true; visible: false }
    }

    // the speeds chosen in the settings, fastest first
    Instantiator {
        model: cap.stepKey ? cap.stepKey.split(",").reverse() : []
        delegate: PlasmaExtras.MenuItem {
            required property string modelData
            text: "Cap at " + modelData + " GHz"
            checkable: true
            checked: cap.current === modelData
            onClicked: { cap.choose(modelData); checked = Qt.binding(() => cap.current === modelData) }
        }
        onObjectAdded: (index, object) => menu.addMenuItem(object, speedEnd)
        onObjectRemoved: (index, object) => menu.removeMenuItem(object)
    }

    PlasmaExtras.Menu {
        id: contextMenu
        placement: PlasmaExtras.Menu.BottomPosedRightAlignedPopup
        PlasmaExtras.MenuItem {
            text: "Auto step down when hot"
            checkable: true
            checked: cap.autoOn
            onClicked: { checked = Qt.binding(() => cap.autoOn); cap.autoOn = !cap.autoOn; cap.lastChange = 0; cap.lastAction = ""; cap.saveConf() }
        }
        PlasmaExtras.MenuItem {
            text: "Settings\u2026"
            icon: "configure"
            onClicked: settings.open({ autoOn: cap.autoOn, custom: cap.customTemp, temp: cap.stepTemp, delay: cap.stepDelay, steps: cap.stepList,
                up: cap.upOn, upMinutes: cap.upMinutes })
        }
    }

    CpuCapSettings {
        id: settings
        reading: cap.reading
        onSaved: (autoOn, custom, temp, delay, steps, up, upMinutes) => {
            cap.upOn = up
            cap.upMinutes = upMinutes
            cap.lastHit = Date.now()
            cap.autoOn = autoOn
            cap.customTemp = custom
            cap.stepTemp = temp
            cap.stepDelay = delay
            cap.stepList = steps
            cap.lastChange = 0
            cap.lastAction = ""
            cap.saveConf()
        }
    }
}
