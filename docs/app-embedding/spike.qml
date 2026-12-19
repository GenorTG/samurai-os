// Spike: can the real desktop apps run as tabs inside one Qt item, via a nested compositor?
// Run on a Wayland session:  QT_QPA_PLATFORM=wayland qml6 spike.qml
// then start an app into it:  WAYLAND_DISPLAY=samurai-embed <app>
import QtQuick
import QtQuick.Window
import QtWayland.Compositor
import QtWayland.Compositor.XdgShell

WaylandCompositor {
    id: comp
    socketName: "samurai-embed"

    property ListModel surfaces: ListModel {}

    WaylandOutput {
        sizeFollowsWindow: true
        window: Window {
            id: win
            visible: true
            width: 1100
            height: 760
            color: "#1b1e20"
            title: "Embed spike"
            property int current: 0

            Row {
                id: tabs
                spacing: 8
                padding: 8
                height: 48   // whole physical pixels at 1.25x
                Repeater {
                    model: comp.surfaces
                    delegate: Rectangle {
                        required property int index
                        required property var toplevel
                        width: label.implicitWidth + 24
                        height: 30
                        color: win.current === index ? "#3daee9" : "#31363b"
                        Text {
                            id: label
                            anchors.centerIn: parent
                            color: "white"
                            text: parent.toplevel.title || parent.toplevel.appId
                        }
                        TapHandler { onTapped: win.current = parent.index }
                    }
                }
            }
            Item {
                id: area
                anchors { top: tabs.bottom; left: parent.left; right: parent.right; bottom: parent.bottom }
                Repeater {
                    model: comp.surfaces
                    // apps get the area in physical pixels and draw at the screen's scale
                    // themselves; the item is shrunk back, so one buffer pixel is one screen pixel
                    delegate: ShellSurfaceItem {
                        id: view
                        required property int index
                        required property var toplevel
                        required property var xdg
                        // Screen.devicePixelRatio is rounded up to 2 here: take the real scale from the launcher
                        readonly property real dpr: Number(Qt.application.arguments[Qt.application.arguments.length - 1]) || 1
                        width: Math.round(area.width * dpr)
                        height: Math.round(area.height * dpr)
                        transformOrigin: Item.TopLeft
                        scale: 1 / dpr
                        shellSurface: xdg
                        visible: win.current === index
                        autoCreatePopupItems: true
                        onSurfaceDestroyed: comp.surfaces.remove(index)
                        onWidthChanged: resize()
                        onHeightChanged: resize()
                        Component.onCompleted: { resize(); report.start() }
                        function resize() {
                            if (width > 0 && height > 0)
                                toplevel.sendMaximized(Qt.size(width, height))
                        }
                        Timer {
                            id: report
                            interval: 6000
                            onTriggered: console.warn("sizes dpr", view.dpr, "asked", view.width, view.height,
                                                      "buffer", view.surface.bufferSize, "scale", view.surface.bufferScale)
                        }
                    }
                }
            }
        }
    }

    XdgDecorationManagerV1 { preferredMode: XdgToplevel.ServerSideDecoration }

    XdgShell {
        onToplevelCreated: (toplevel, xdgSurface) => {
            comp.surfaces.append({ toplevel: toplevel, xdg: xdgSurface })
            console.warn("toplevel", toplevel.appId, toplevel.title)
        }
    }
}
