/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One per applet root. Sleeps in the kernel (inotifywait) until the colour scheme (kdeglobals) or the
Samurai look (samurai/ui.json) is rewritten, then reads the theme once and publishes it to every
palette (theme-cache.js). Nothing runs while nothing changes.
*/
import QtQuick
import org.kde.plasma.plasma5support as P5Support
import "theme-cache.js" as Cache
import "../code/tag.js" as Tag

Item {
    id: tw
    visible: false
    readonly property string themeSh: Qt.resolvedUrl("../code/theme.sh").toString().replace(/^file:\/\//, "")
    property double armedAt: 0

    function arm() {
        armedAt = Date.now()
        watch.connectSource("sh -c 'c=${XDG_CONFIG_HOME:-$HOME/.config}; mkdir -p \"$c/samurai\"; "
            + "inotifywait -qq -e close_write -e moved_to --include \".*/(kdeglobals|ui\\.json)$\" \"$c\" \"$c/samurai\"' #" + Tag.next())
    }
    P5Support.DataSource {
        id: watch
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            if (data["exit code"] !== undefined && data["exit code"] !== 0) { retry.start(); return }
            tw.arm()
            reread.restart()
        }
    }
    // a scheme change writes several times in a row: read once, after it settles
    Timer { id: reread; interval: 250; onTriggered: read.connectSource("sh " + JSON.stringify(tw.themeSh) + " colors #" + Tag.next()) }
    P5Support.DataSource {
        id: read
        engine: "executable"
        onNewData: (source, data) => { disconnectSource(source); Cache.publish(Cache.parse(data["stdout"] || "")) }
    }
    Timer { id: retry; interval: 5000; onTriggered: tw.arm() }
    Component.onCompleted: tw.arm()
}
