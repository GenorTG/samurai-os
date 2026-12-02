// A surface that groups related controls. Children stack vertically inside.
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: card
    default property alias content: column.data
    property int padding: Theme.s4
    property alias spacing: column.spacing

    Layout.fillWidth: true
    implicitHeight: column.implicitHeight + 2 * padding
    radius: Theme.radius
    color: Theme.surface
    border.color: Theme.border
    border.width: 1

    ColumnLayout {
        id: column
        anchors.fill: parent
        anchors.margins: card.padding
        spacing: Theme.s3
    }
}
