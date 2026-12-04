/*
Clock pane: time, date, week number and the current month.

The month grid is built from the first weekday of the month so the columns line up with
what `cal` shows, and today is marked in the accent colour.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

ColumnLayout {
    id: root
    spacing: Kirigami.Units.smallSpacing

    property var now: new Date()
    property bool clock24: true
    property var monthStart: new Date(now.getFullYear(), now.getMonth(), 1)
    property int daysInMonth: new Date(now.getFullYear(), now.getMonth() + 1, 0).getDate()
    property int leading: (monthStart.getDay() + 6) % 7        // Monday-first

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: root.now = new Date()
    }

    Controls.Label {
        text: Qt.formatTime(root.now, root.clock24 ? "HH:mm" : "hh:mm AP")
        color: "#e9eaf0"
        font.pixelSize: 34
        font.bold: true
        Layout.alignment: Qt.AlignHCenter
    }
    Controls.Label {
        text: Qt.formatDate(root.now, "dddd d MMMM")
        color: "#98a0b8"
        font.pixelSize: 12
        Layout.alignment: Qt.AlignHCenter
    }
    Controls.Label {
        text: "week " + Qt.formatDate(root.now, "ww") + "  ·  " + root.now.getFullYear()
        color: "#6f778f"
        font.pixelSize: 10
        Layout.alignment: Qt.AlignHCenter
    }

    Item { Layout.preferredHeight: 1 }

    Grid {
        Layout.alignment: Qt.AlignHCenter
        Layout.fillHeight: true
        columns: 7
        columnSpacing: 0
        rowSpacing: 0

        Repeater {
            model: ["M", "T", "W", "T", "F", "S", "S"]
            delegate: Controls.Label {
                required property string modelData
                text: modelData
                color: "#6f778f"
                font.pixelSize: 9
                width: 22
                height: 16
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
        }

        Repeater {
            model: root.leading + root.daysInMonth
            delegate: Rectangle {
                required property int index
                readonly property int dayNumber: index - root.leading + 1
                readonly property bool isToday: dayNumber === root.now.getDate()
                width: 22
                height: 18
                radius: 5
                color: isToday ? "#d9453c" : "transparent"
                Controls.Label {
                    anchors.centerIn: parent
                    text: dayNumber > 0 ? dayNumber : ""
                    color: isToday ? "#ffffff" : "#c3c8d8"
                    font.pixelSize: 10
                    font.bold: isToday
                }
            }
        }
    }

    Item { Layout.fillHeight: true }
}
