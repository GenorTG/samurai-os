/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

The Samurai desktop containment.

This package is registered as a Plasma *containment* (metadata.json carries
`X-Plasma-ContainmentType: Desktop`), which is what makes the dashboard the desktop
itself instead of a window on top of it: plasmashell asks us for the desktop surface,
so we are drawn full-bleed behind every normal window, with no frame, no taskbar entry
and no close button.

`samurai desktop enable` points the current desktop containment at this plugin;
`samurai desktop disable` puts the stock desktop back.
*/
import QtQuick
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as P5Support

ContainmentItem {
    id: root

    P5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => { }
    }

    // The surface is a plain child of the containment: a containment is the desktop
    // view itself, so it is sized by Plasma and its children fill it. (Supplying the
    // same item as `fullRepresentation` stops it being instantiated at all.)
    Dashboard {
        id: dashboard
        anchors.fill: parent

        onDisableRequested: runner.connectSource(
            "sh -c " + JSON.stringify("setsid samurai desktop disable >/dev/null 2>&1 &"))
    }
}
