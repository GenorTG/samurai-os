/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A flat, square button for the start menu. The desktop style's ToolButton draws its own rounded
Breeze frame and vanished when given a custom background, so this one is built from the bare
AbstractButton: colours come from the palette the menu sets (button, buttonText, highlight).
*/
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Controls.AbstractButton {
    id: b
    hoverEnabled: true
    implicitHeight: 32
    implicitWidth: row.implicitWidth + 16
    readonly property bool lit: b.checked || b.highlighted

    background: Rectangle {
        radius: 0
        color: b.lit ? Qt.rgba(b.palette.highlight.r, b.palette.highlight.g, b.palette.highlight.b, 0.22)
             : b.hovered ? b.palette.button : "transparent"
        border.width: b.lit ? 1 : 0
        border.color: b.palette.highlight
    }
    contentItem: RowLayout {
        id: row
        spacing: 8
        Kirigami.Icon {
            visible: b.icon.name !== ""
            source: b.icon.name
            Layout.preferredWidth: b.icon.width > 0 ? b.icon.width : 16
            Layout.preferredHeight: b.icon.height > 0 ? b.icon.height : 16
            Layout.alignment: Qt.AlignVCenter
        }
        Text {
            visible: b.display !== Controls.AbstractButton.IconOnly && b.text !== ""
            text: b.text
            font: b.font
            color: b.palette.buttonText
            elide: Text.ElideRight
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
        }
    }
}
