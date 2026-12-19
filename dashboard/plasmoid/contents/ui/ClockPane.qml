/*
Clock pane: time, date, ISO week number and the current month.

Everything scales from the space the pane is given. The old version used fixed 22x18
cells under a 42 px clock, so in a normal-height row the last week of the month was cut
off, and the week line printed a literal "week ww" (Qt.formatDate has no week token).

The grid always has six week rows, so the pane does not change height between months,
and days of the neighbouring months are shown dimmed like every desktop calendar.
Wheel or the arrows change month; clicking the title returns to today.
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Item {
    id: root

    DesktopPalette { id: pal }

    property var now: new Date()
    property bool clock24: true
    property int monthOffset: 0

    readonly property var shown: new Date(now.getFullYear(), now.getMonth() + monthOffset, 1)
    readonly property int leading: (shown.getDay() + 6) % 7          // Monday-first
    readonly property date gridStart: new Date(shown.getFullYear(), shown.getMonth(), 1 - leading)

    // ISO-8601 week: the week containing the year's first Thursday is week 1.
    function isoWeek(d) {
        const t = new Date(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()))
        const day = t.getUTCDay() || 7
        t.setUTCDate(t.getUTCDate() + 4 - day)
        const yearStart = new Date(Date.UTC(t.getUTCFullYear(), 0, 1))
        return Math.ceil(((t - yearStart) / 86400000 + 1) / 7)
    }

    Timer {
        interval: 1000
        running: root.visible
        repeat: true
        onTriggered: root.now = new Date()
    }

    // ---- sizing. A wide, short pane (the usual grid row) puts the clock beside the
    // month; a tall one stacks them. Either way the cell size comes from what is left,
    // so the six week rows always fit.
    readonly property bool wide: width > height * 1.5
    readonly property real clockSize: wide ? Math.max(pal.gw(22), Math.min(pal.gw(64), height * 0.34, width * 0.11))
                                           : Math.max(pal.gw(18), Math.min(pal.gw(48), height * 0.18, width / 5))
    readonly property real gridW: wide ? width * 0.55 : width
    readonly property real gridH: wide ? height : height - header.height - 6
    readonly property real cell: Math.max(pal.gw(12), Math.min(pal.gw(40), (gridW - 8) / 8, (gridH - 4) / 7.7))

    ColumnLayout {
        id: header
        x: root.wide ? (root.width - root.gridW - width) / 2 : (root.width - width) / 2
        y: root.wide ? (root.height - height) / 2 : 0
        spacing: 0

        Controls.Label {
            text: Qt.formatTime(root.now, root.clock24 ? "HH:mm" : "h:mm AP")
            color: pal.text
            font.pixelSize: root.clockSize
            font.bold: true
            Layout.alignment: Qt.AlignHCenter
        }
        Controls.Label {
            text: Qt.formatDate(root.now, "dddd, d MMMM yyyy") + "  ·  week " + root.isoWeek(root.now)
            color: pal.dim
            font.pixelSize: Math.max(pal.fw(9), Math.min(pal.fw(12), root.clockSize * 0.3))
            elide: Text.ElideRight
            Layout.maximumWidth: root.wide ? root.width - root.gridW - 8 : root.width
            wrapMode: root.wide ? Text.WordWrap : Text.NoWrap
            horizontalAlignment: Text.AlignHCenter
            Layout.alignment: Qt.AlignHCenter
        }
    }

    Column {
        id: month
        property bool wheelRaw: true    // the wheel changes month (WheelGate.qml)
        x: root.wide ? root.width - root.gridW + (root.gridW - width) / 2 : (root.width - width) / 2
        y: root.wide ? (root.height - height) / 2 : header.height + 6
        spacing: 0

        // month title with navigation
        Item {
            width: root.cell * 8
            height: root.cell * 0.9
            Controls.Label {
                anchors.centerIn: parent
                text: Qt.formatDate(root.shown, "MMMM yyyy")
                color: root.monthOffset === 0 ? pal.text : pal.accent
                font.pixelSize: Math.max(pal.fw(9), root.cell * 0.42)
                font.bold: true
                MouseArea {
                    anchors.fill: parent
                    anchors.margins: -4
                    onClicked: root.monthOffset = 0
                }
            }
            Repeater {
                model: [{ t: "‹", d: -1, left: true }, { t: "›", d: 1, left: false }]
                delegate: Rectangle {
                    required property var modelData
                    anchors.verticalCenter: parent.verticalCenter
                    x: modelData.left ? 0 : parent.width - width
                    width: root.cell
                    height: root.cell * 0.8
                    radius: pal.r(5)
                    color: navMouse.containsMouse ? pal.surfaceHi : "transparent"
                    Controls.Label {
                        anchors.centerIn: parent
                        text: modelData.t
                        color: pal.dim
                        font.pixelSize: Math.max(11, root.cell * 0.6)
                    }
                    MouseArea {
                        id: navMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: root.monthOffset += modelData.d
                    }
                }
            }
        }

        Grid {
            columns: 8
            Repeater {
                model: ["wk", "M", "T", "W", "T", "F", "S", "S"]
                delegate: Controls.Label {
                    required property string modelData
                    required property int index
                    width: root.cell
                    height: root.cell * 0.8
                    text: modelData
                    color: index >= 6 ? pal.accent : pal.faint
                    font.pixelSize: Math.max(pal.fw(8), root.cell * 0.34)
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
            }
            Repeater {
                model: 6 * 8
                delegate: Rectangle {
                    required property int index
                    readonly property int row: Math.floor(index / 8)
                    readonly property int col: index % 8
                    readonly property var day: new Date(root.gridStart.getFullYear(), root.gridStart.getMonth(),
                                                        root.gridStart.getDate() + row * 7 + Math.max(0, col - 1))
                    readonly property bool inMonth: day.getMonth() === root.shown.getMonth()
                    readonly property bool isToday: col > 0 && day.toDateString() === root.now.toDateString()
                    width: root.cell
                    height: root.cell
                    radius: root.cell / 4
                    color: isToday ? pal.accent : "transparent"
                    Controls.Label {
                        anchors.centerIn: parent
                        text: parent.col === 0 ? root.isoWeek(parent.day) : parent.day.getDate()
                        color: parent.isToday ? pal.textOnAccent
                             : parent.col === 0 ? pal.faint
                             : parent.inMonth ? pal.text : pal.faint
                        opacity: parent.col > 0 && !parent.inMonth ? 0.55 : 1
                        font.pixelSize: Math.max(pal.fw(8), root.cell * (parent.col === 0 ? 0.32 : 0.4))
                        font.bold: parent.isToday
                    }
                }
            }
        }
    }

    // the wheel changes month only over the month itself; elsewhere it scrolls the
    // desktop (over the whole widget it trapped desktop scrolling, QA 2026-12-06)
    WheelHandler {
        target: null
        parent: month
        onWheel: (event) => root.monthOffset += event.angleDelta.y > 0 ? -1 : 1
    }
}
