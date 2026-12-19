/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

A menu or submenu of an embedded app, placed by the xdg_positioner rules.
*/
import QtQuick
import "../code/popup-place.js" as Place

AppSurface {
    id: menu
    property var parentView: null
    property var popup: null
    property var xdg: null

    // Keyboard focus stays on the window: an app closes its menus the moment its window loses
    // it, so clicking "Settings ›" closed everything instead of opening the submenu.
    focusOnClick: false

    function side(edges, low, high) { return edges & low ? -1 : edges & high ? 1 : 0 }
    perSurface: parentView.perSurface
    perUnit: parentView.perUnit
    width: surface ? surface.destinationSize.width * perSurface : 0
    height: surface ? surface.destinationSize.height * perSurface : 0

    function place() {
        if (!popup || !bounds || perUnit <= 0) return null
        const parentGeo = popup.parentXdgSurface.windowGeometry
        const r = parentView.mapFromItem(bounds, 0, 0, bounds.width, bounds.height)
        return Place.place({
            anchorRect: popup.anchorRect, size: popup.positionerSize, offset: popup.offset,
            anchorX: side(popup.anchorEdges, Qt.LeftEdge, Qt.RightEdge),
            anchorY: side(popup.anchorEdges, Qt.TopEdge, Qt.BottomEdge),
            gravityX: side(popup.gravityEdges, Qt.LeftEdge, Qt.RightEdge),
            gravityY: side(popup.gravityEdges, Qt.TopEdge, Qt.BottomEdge),
            flipX: popup.flipConstraints & Qt.Horizontal, flipY: popup.flipConstraints & Qt.Vertical,
            resizeX: popup.resizeConstraints & Qt.Horizontal, resizeY: popup.resizeConstraints & Qt.Vertical
        }, Qt.rect(r.x / perUnit - parentGeo.x, r.y / perUnit - parentGeo.y, r.width / perUnit, r.height / perUnit))
    }
    // settled once, when the menu opens (a positioner never changes)
    property var spot: null

    // the surface includes the menu's shadow: put the window geometry, not the surface, at the spot
    x: spot && popup ? (popup.parentXdgSurface.windowGeometry.x + spot.x - xdg.windowGeometry.x) * perUnit : 0
    y: spot && popup ? (popup.parentXdgSurface.windowGeometry.y + spot.y - xdg.windowGeometry.y) * perUnit : 0

    // Qt's own integration moves "moveItem" to the unconstrained spot: give it something harmless
    Item { id: unused }
    Component.onCompleted: {
        spot = place()
        moveItem = unused
        shellSurface = xdg
        if (spot) popup.sendConfigure(Qt.rect(spot.x, spot.y, spot.width, spot.height))
    }
}
