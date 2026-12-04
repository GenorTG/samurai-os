/*
Dev harness: run the real dashboard surface in an ordinary window, so a change can be
looked at without installing the containment and restarting plasmashell.

    qml standalone/main.qml

It loads the same Dashboard.qml the containment uses, from the package directory.
*/
import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import org.kde.kirigami as Kirigami

import "../plasmoid/contents/ui"

ApplicationWindow {
    id: window
    width: 1366
    height: 768
    visible: true
    title: "Samurai desktop — dev harness"

    Dashboard {
        id: dashboard
        anchors.fill: parent
        onDisableRequested: console.log("disable requested (harness: nothing to do)")
    }
}
