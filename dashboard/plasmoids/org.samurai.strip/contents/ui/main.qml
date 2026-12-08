/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai status strip as an applet.

It lives in a Plasma panel rather than on the desktop surface, because a panel is a layer
above normal windows: a maximised window must not cover the clock and the metrics.
`samurai desktop enable` puts it in the top panel.
*/
import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as P5Support

PlasmoidItem {
    id: root

    Layout.fillWidth: true
    Layout.preferredWidth: 0
    Layout.minimumWidth: 0

    preferredRepresentation: fullRepresentation

    readonly property string scriptPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    fullRepresentation: StatusStrip {
        anchors.fill: parent

        // The strip can ask for a pane or for the stock desktop; both belong to the
        // desktop face, so they are run as commands rather than through a second model.
        onAddRequested: (type) => runner.connectSource(
            "sh " + JSON.stringify(root.scriptPath) + " pane " + JSON.stringify(type))   // quoted: "*" would glob
        // the clock had no handler: clicking it did nothing (laptop QA 2026-12-08)
        onClockRequested: runner.connectSource(
            "sh " + JSON.stringify(root.scriptPath) + " show clock")
        onEditToggled: runner.connectSource(
            "sh " + JSON.stringify(root.scriptPath) + " arrange")
        onDisableRequested: runner.connectSource("sh -c " + JSON.stringify(
            "setsid sh " + root.scriptPath + " desktop disable </dev/null >/dev/null 2>&1 &"))
    }
}
