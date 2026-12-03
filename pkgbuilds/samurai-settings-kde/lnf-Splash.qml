// Samurai OS splash between login and the desktop.
import QtQuick

Rectangle {
    id: root
    color: "#171c27"
    property int stage: 0

    Image {
        anchors.fill: parent
        source: "file:///usr/share/sddm/themes/samurai/background.png"
        fillMode: Image.PreserveAspectCrop
    }
    Image {
        id: logo
        anchors.centerIn: parent
        width: 320
        height: 183
        source: "file:///usr/share/sddm/themes/samurai/logo.png"
        fillMode: Image.PreserveAspectFit
    }
    Rectangle {
        anchors.top: logo.bottom
        anchors.topMargin: 36
        anchors.horizontalCenter: parent.horizontalCenter
        width: 220
        height: 3
        radius: 2
        color: "#242b3a"
        Rectangle {
            height: parent.height
            radius: 2
            color: "#f06a4f"
            width: parent.width * Math.min(root.stage, 6) / 6
            Behavior on width { NumberAnimation { duration: 250 } }
        }
    }
}
