/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

One surface of an embedded app, with its menus (AppPopup.qml) as children. Qt's own popup
items (autoCreatePopupItems) ignore the menu's shadow margin and never move a menu that
does not fit, so submenus landed outside the widget.
*/
import QtQuick
import QtWayland.Compositor

// A plain WaylandQuickItem, never a ShellSurfaceItem: Qt's shell integration answers an app's
// set_maximized / set_fullscreen with the view's output and crashes the whole desktop when the
// view has none, as every hidden one does (Thunderbird, "Move it here", 2026-12-20). The pane
// answers those requests itself (MessagingPane.qml).
WaylandQuickItem {
    id: view
    property var shellSurface: null
    surface: shellSurface && shellSurface.surface ? shellSurface.surface : null
    property bool wheelRaw: true    // the app scrolls itself (WheelGate.qml)
    property bool escOwn: true      // Esc is for the app (WidgetFocus.qml)
    property var popups: null       // AppCompositor.popups
    property Item bounds: null      // menus stay inside this item

    // Qt sends frame callbacks to every surface with a view on the screen's output, shown or not:
    // an animating app on a hidden tab drew at 60 fps and had the desktop repaint for it. A hidden
    // view leaves the output, so its app waits; shown again it gets the next frame and goes on.
    property var display: null
    function follow(item) {
        if (item.surface !== undefined && item.output !== undefined) {
            if (item.output) view.display = item.output
            item.output = view.visible ? view.display : null
        }
        for (let i = 0; i < item.children.length; i++) view.follow(item.children[i])
    }
    onVisibleChanged: view.follow(view)
    onSurfaceChanged: view.follow(view)
    Component.onCompleted: view.follow(view)

    // Menus are drawn at the window's ratios. An app's window geometry and positioners need not
    // be in surface coordinates (Electron at a fractional scale sends a viewport half its
    // buffer), and a window that refuses the requested size is stretched into the widget.
    property real perSurface: surface && surface.destinationSize.width > 0 ? width / surface.destinationSize.width : 1
    property real perUnit: shellSurface && shellSurface.windowGeometry.width > 0 ? width / shellSurface.windowGeometry.width : 1

    Repeater {
        model: view.popups
        delegate: Loader {
            id: slot
            required property var popup
            required property var xdg
            Component.onCompleted: if (popup && popup.parentXdgSurface === view.shellSurface)
                setSource("AppPopup.qml", { popups: view.popups, bounds: view.bounds, parentView: view,
                                            popup: popup, xdg: xdg })
        }
    }
}
