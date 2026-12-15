// Indeterminate progress: a short vermilion-free ink bar that slides along a hairline track.
import QtQuick

Item {
    id: busy

    property bool running: visible

    implicitWidth: 96
    implicitHeight: Washi.s2
    Accessible.role: Accessible.ProgressBar
    Accessible.name: "Working"

    Rectangle {
        anchors.fill: parent
        color: Washi.raised
        radius: Washi.radius
        clip: true
        Rectangle {
            id: bar
            width: parent.width * 0.35
            height: parent.height
            radius: Washi.radius
            color: Washi.ai
            SequentialAnimation on x {
                running: busy.running && busy.visible
                loops: Animation.Infinite
                NumberAnimation { from: -bar.width; to: busy.width; duration: 1100; easing.type: Easing.InOutQuad }
            }
        }
    }
}
