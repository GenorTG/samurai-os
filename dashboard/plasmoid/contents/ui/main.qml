/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai desktop containment.

This package is registered as a Plasma *containment* (metadata.json carries
`X-Plasma-ContainmentType: Desktop`), which is what makes the dashboard the desktop
itself instead of a window on top of it: plasmashell asks us for the desktop surface,
so we are drawn full-bleed behind every normal window, with no frame, no taskbar entry
and no close button.

The surface is inset by the part of the screen the panels take. A containment is given
the whole screen, so without this the top bar and the taskbar would sit *on* the panes
instead of above and below them.

`samurai desktop enable` points the current desktop containment at this plugin;
`samurai desktop disable` puts the stock desktop back.
*/
import QtQuick
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as P5Support

ContainmentItem {
    id: root

    // Both rectangles come from Plasma: the screen, and what is left of it once panels
    // have taken their strips. Their difference is exactly the room the bars need.
    readonly property var screenRect: (typeof root.screenGeometry !== "undefined") ? root.screenGeometry : null
    readonly property var usableRect: (typeof root.availableScreenRect !== "undefined") ? root.availableScreenRect : null

    readonly property int topInset: (root.screenRect && root.usableRect)
                                    ? Math.max(0, Math.round(root.usableRect.y - root.screenRect.y)) : 0
    readonly property int bottomInset: (root.screenRect && root.usableRect)
                                       ? Math.max(0, Math.round((root.screenRect.y + root.screenRect.height)
                                                                - (root.usableRect.y + root.usableRect.height))) : 0
    readonly property int leftInset: (root.screenRect && root.usableRect)
                                     ? Math.max(0, Math.round(root.usableRect.x - root.screenRect.x)) : 0
    readonly property int rightInset: (root.screenRect && root.usableRect)
                                      ? Math.max(0, Math.round((root.screenRect.x + root.screenRect.width)
                                                               - (root.usableRect.x + root.usableRect.width))) : 0

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => disconnectSource(source)  // one-shot: a source left connected never runs the same command again
    }

    Dashboard {
        id: dashboard
        // the shared helper, so "leave the desktop" works even when `samurai` is not on
        // plasmashell's PATH
        readonly property string actionsPath: Qt.resolvedUrl("../code/actions.sh").toString().replace(/^file:\/\//, "")

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.leftInset
        anchors.rightMargin: root.rightInset
        anchors.topMargin: root.topInset
        anchors.bottomMargin: root.bottomInset

        onDisableRequested: runner.connectSource("sh -c " + JSON.stringify(
            "setsid sh " + dashboard.actionsPath + " desktop disable </dev/null >/dev/null 2>&1 &"))
    }
}
