/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One terminal tab.

The terminal itself lives in NativeTerminal.qml and needs the qmltermwidget package. It is
loaded through a Loader on purpose: a missing optional module then costs this pane only,
with a readable message, instead of taking the whole desktop containment down with an
import error.
*/
import QtQuick
import QtQuick.Controls

Item {
    id: root

    DesktopPalette { id: pal }

    property string session: ""
    property string command: "fish"
    property bool active: false
    property int fontPx: 12
    property string scheme: "BreezeModified"
    signal exited()

    Loader {
        id: loader
        anchors.fill: parent
        source: "NativeTerminal.qml"
        onLoaded: {
            item.session = Qt.binding(() => root.session)
            item.command = Qt.binding(() => root.command)
            item.active = Qt.binding(() => root.active)
            item.fontPx = Qt.binding(() => root.fontPx)
            item.scheme = Qt.binding(() => root.scheme)
            item.exited.connect(root.exited)
        }
    }

    Rectangle {
        anchors.fill: parent
        visible: loader.status === Loader.Error
        color: pal.sunken
        radius: 6
        border.width: 1
        border.color: pal.negative

        Label {
            anchors.centerIn: parent
            width: parent.width - 24
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            color: pal.negative
            font.pixelSize: pal.fw(10)
            text: "The console needs the qmltermwidget package (pacman -S qmltermwidget)."
        }
    }
}
