/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Settings of the CPU speed cap button (right click > Settings). A window of its own: the panel is
too small for a popup. It only edits a draft; `saved` hands the result to the button, which stores it.
*/
import QtQuick
import QtQuick.Layouts
import "../code/cpucap-logic.js" as Logic

Window {
    id: win

    DesktopPalette { id: pal }

    property var reading: Logic.parseReading("")
    // the draft
    property bool autoOn: false
    property bool custom: false
    property int temp: 90
    property int delay: 30
    property var speeds: []
    property bool upOn: false
    property int upMinutes: 5
    property int newSpeed: 30   // tenths of a GHz

    signal saved(bool autoOn, bool custom, int temp, int delay, string steps, bool up, int upMinutes)

    readonly property var sensor: Logic.throttleLimit(reading, false, 0)
    readonly property int minTenths: reading.cpus.length ? Math.ceil(Math.min.apply(null, reading.cpus.map(c => c.low)) / 100000) : 8
    readonly property int maxTenths: reading.cpus.length ? Math.floor((Math.max.apply(null, reading.cpus.map(c => c.top)) - 1) / 100000) : 60

    function open(state) {
        autoOn = state.autoOn
        custom = state.custom
        temp = state.temp
        delay = state.delay
        upOn = state.up
        upMinutes = state.upMinutes
        speeds = Logic.parseSteps(state.steps).steps
        newSpeed = Math.max(minTenths, Math.min(maxTenths, 30))
        show()
        raise()
        requestActivate()
    }
    function addSpeed() {
        speeds = Logic.parseSteps(speeds.concat([(newSpeed / 10).toFixed(1)]).join(",")).steps
    }
    function removeSpeed(s) { speeds = speeds.filter(x => x !== s) }
    function defaults() {
        autoOn = false
        custom = false
        temp = 90
        delay = 30
        upOn = false
        upMinutes = 5
        speeds = Logic.parseSteps(Logic.DEFAULT_STEPS).steps
    }
    function save() {
        saved(autoOn, custom, temp, delay, speeds.join(", "), upOn, upMinutes)
        close()
    }

    title: "CPU speed cap settings"
    flags: Qt.Dialog
    color: pal.bg
    width: pal.gb(380)
    height: body.implicitHeight + pal.gb(32)
    minimumWidth: width
    minimumHeight: height

    component Btn: Rectangle {
        id: btn
        property string text
        property bool on: false
        signal clicked()
        implicitWidth: label.implicitWidth + pal.gb(18)
        implicitHeight: pal.gb(28)
        radius: pal.r(6)
        opacity: enabled ? 1 : 0.4
        color: on ? pal.accent : (area.containsMouse ? pal.surfaceHi : pal.surface)
        border.width: 1
        border.color: on ? pal.accent : pal.line
        Text {
            id: label
            anchors.centerIn: parent
            text: btn.text
            color: btn.on ? pal.textOnAccent : pal.text
            font.pixelSize: pal.fb(11)
        }
        MouseArea { id: area; anchors.fill: parent; hoverEnabled: true; onClicked: btn.clicked() }
    }
    component Note: Text {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        color: pal.text
        opacity: 0.7
        font.pixelSize: pal.fb(10)
    }
    component Head: Text {
        color: pal.text
        font.pixelSize: pal.fb(12)
        font.bold: true
        Layout.topMargin: pal.gb(6)
    }
    component Stepper: RowLayout {
        id: stepper
        property string shown
        signal less()
        signal more()
        spacing: pal.gb(6)
        Btn { text: "\u2212"; onClicked: stepper.less() }
        Text {
            text: stepper.shown
            color: pal.text
            font.pixelSize: pal.fb(12)
            horizontalAlignment: Text.AlignHCenter
            Layout.preferredWidth: pal.gb(70)
        }
        Btn { text: "+"; onClicked: stepper.more() }
    }

    Shortcut { sequence: "Escape"; onActivated: win.close() }

    ColumnLayout {
        id: body
        x: pal.gb(16)
        y: pal.gb(16)
        width: win.width - pal.gb(32)
        spacing: pal.gb(8)

        Btn {
            text: win.autoOn ? "Auto step down: on" : "Auto step down: off"
            on: win.autoOn
            onClicked: win.autoOn = !win.autoOn
        }

        Head { text: "Step down when the CPU reaches" }
        RowLayout {
            spacing: pal.gb(8)
            Btn { text: "Sensor limit (" + win.sensor.limit + "\u00b0C)"; on: !win.custom; onClicked: win.custom = false }
            Btn { text: "My temperature"; on: win.custom; onClicked: win.custom = true }
        }
        Stepper {
            visible: win.custom
            shown: win.temp + "\u00b0C"
            onLess: win.temp = Math.max(50, win.temp - 1)
            onMore: win.temp = Math.min(105, win.temp + 1)
        }
        Note {
            visible: win.custom && win.temp > win.sensor.limit
            text: "The CPU slows itself at " + win.sensor.limit + "\u00b0C, so a higher value may never be reached."
        }

        Head { text: "Wait between steps" }
        Stepper {
            shown: win.delay + " s"
            onLess: win.delay = Math.max(5, win.delay - 5)
            onMore: win.delay = Math.min(300, win.delay + 5)
        }

        Head { text: "Step back up" }
        Btn {
            text: win.upOn ? "Step up when cool: on" : "Step up when cool: off"
            on: win.upOn
            onClicked: win.upOn = !win.upOn
        }
        Stepper {
            visible: win.upOn
            shown: win.upMinutes + " min"
            onLess: win.upMinutes = Math.max(1, win.upMinutes - 1)
            onMore: win.upMinutes = Math.min(60, win.upMinutes + 1)
        }
        Note {
            visible: win.upOn
            text: "One step after this long without reaching the temperature, never above the speed you picked. Needs auto step down on."
        }

        Head { text: "Speeds" }
        Note { text: "Shown in the menu and used as the steps down. Click a speed to remove it." }
        Flow {
            Layout.fillWidth: true
            spacing: pal.gb(8)
            Repeater {
                model: win.speeds
                Btn {
                    required property string modelData
                    text: modelData + " GHz  \u00d7"
                    onClicked: win.removeSpeed(modelData)
                }
            }
        }
        RowLayout {
            spacing: pal.gb(8)
            Stepper {
                shown: (win.newSpeed / 10).toFixed(1) + " GHz"
                onLess: win.newSpeed = Math.max(win.minTenths, win.newSpeed - 1)
                onMore: win.newSpeed = Math.min(win.maxTenths, win.newSpeed + 1)
            }
            Btn { text: "Add speed"; onClicked: win.addSpeed() }
        }

        RowLayout {
            Layout.topMargin: pal.gb(12)
            spacing: pal.gb(8)
            Btn { text: "Defaults"; onClicked: win.defaults() }
            Item { Layout.fillWidth: true }
            Btn { text: "Cancel"; onClicked: win.close() }
            Btn { text: "Save"; on: true; enabled: win.speeds.length > 0; onClicked: win.save() }
        }
    }
}
