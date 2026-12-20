// The real desktop surface: who gets the wheel, clicks, Esc, hover focus and the ring.
// Needs Plasma's QML modules (an Arch container with libplasma and plasma-workspace):
//   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests/gui/tst_widget_focus.qml
// Pictures of the ring land in /tmp/focus-*.png.
import QtQuick
import QtTest
import "../../dashboard/plasmoid/contents/ui"
import "../../dashboard/plasmoid/contents/ui/theme-cache.js" as Cache

Item {
    id: win
    width: 1366
    height: 768

    Dashboard { id: desk; anchors.fill: parent }

    Component {
        id: escApp                  // stands for a terminal / embedded app holding the keyboard
        Item { property bool escOwn: true; width: 10; height: 10 }
    }

    TestCase {
        name: "WidgetFocus"
        when: windowShown

        property var grid: null
        property var gate: null
        property var wf: null

        function find(item, test) {
            if (test(item)) return item
            for (let i = 0; i < item.children.length; i++) {
                const hit = find(item.children[i], test)
                if (hit) return hit
            }
            return null
        }
        function cell(i) { return find(desk, c => c.objectName === "cell-" + i) }
        function pane(i) { return cell(i).children[0] }
        function ring(i) { return find(pane(i), c => c.progress !== undefined && c.travelled !== undefined) }
        function inner(i) { return find(pane(i), c => c.contentY !== undefined && c.interactive === true) }
        function mid(i) { const c = cell(i); return c.mapToItem(win, c.width / 2, c.height / 2) }

        function initTestCase() {
            wait(2500)              // the desktop's own priming
            const panes = []
            for (let i = 0; i < 15; i++)
                panes.push({ type: "shortcuts", title: "W" + i, settings: { scroll: true, span: 1, rows: 2 } })
            desk.panes = panes
            wait(500)
            gate = find(desk, c => c.focusItem !== undefined && c.notch !== undefined)
            grid = gate.desktop
            wf = find(desk, c => c.escTaken !== undefined)
            verify(grid && gate && wf)
            verify(grid.contentHeight > grid.height + 200)
        }
        function init() {
            wf.clear()
            desk.editMode = false
            mouseMove(win, 2, 2)
            wait(450)
            grid.contentY = 0
            for (let i = 0; i < 3; i++) inner(i).contentY = 0
        }
        function wheel(p) { mouseWheel(win, p.x, p.y, 0, -120) }

        function test_1_unfocused_wheel_always_scrolls_the_desktop() {
            verify(inner(0).contentHeight > inner(0).height)
            const p = mid(0)
            wheel(p)
            tryVerify(() => grid.contentY > 100)
            compare(inner(0).contentY, 0)
        }
        function test_2_click_focuses_then_wheel_scrolls_inside() {
            const p = mid(0)
            mouseClick(win, p.x, p.y)
            compare(wf.index, 0)
            compare(ring(0).progress, 1)
            wheel(p)
            tryVerify(() => inner(0).contentY > 0)
            compare(grid.contentY, 0)
            // over another widget: the desktop
            wait(450)
            wheel(mid(1))
            tryVerify(() => grid.contentY > 100)
            compare(inner(1).contentY, 0)
        }
        function test_3_click_outside_and_escape_unfocus() {
            const p = mid(0)
            mouseClick(win, p.x, p.y)
            keyClick(Qt.Key_Escape)
            compare(wf.index, -1)
            compare(ring(0).progress, 0)
            mouseClick(win, p.x, p.y)
            compare(wf.index, 0)
            mouseClick(win, 4, 4)       // the margin
            compare(wf.index, -1)
        }
        function test_4_escape_stays_with_terminal_or_app() {
            const app = escApp.createObject(pane(0))
            const p = mid(0)
            mouseClick(win, p.x, p.y)
            app.forceActiveFocus()
            keyClick(Qt.Key_Escape)
            compare(wf.index, 0)
            mouseClick(win, 4, 4)
            compare(wf.index, -1)
            app.destroy()
            desk.forceActiveFocus()
        }
        function test_5_hover_fills_then_focuses_and_leaving_resets() {
            const pal = find(desk, c => c.hoverDelay !== undefined)
            pal.hoverFocus = true
            pal.hoverDelay = 1
            const p = mid(0)
            mouseMove(win, p.x, p.y)
            wait(400)
            verify(ring(0).progress > 0.2 && ring(0).progress < 0.8, ring(0).progress)
            mouseMove(win, 2, 2)
            compare(ring(0).progress, 0)
            wait(900)
            compare(wf.index, -1)
            mouseMove(win, p.x, p.y)
            tryCompare(wf, "index", 0, 2000)
            // Esc under a resting pointer: stays unfocused until the pointer leaves
            keyClick(Qt.Key_Escape)
            wait(1300)
            compare(wf.index, -1)
            compare(ring(0).progress, 0)
            pal.hoverFocus = false
            mouseMove(win, 2, 2)
            mouseMove(win, p.x, p.y)
            wait(1300)
            compare(wf.index, -1)
            pal.hoverFocus = true
            pal.hoverDelay = 3
        }
        function test_5b_no_filling_while_the_desktop_scrolls() {
            const pal = find(desk, c => c.hoverDelay !== undefined)
            pal.hoverFocus = true
            const p = mid(0)
            mouseMove(win, p.x, p.y)
            wheel(p)
            compare(ring(0).progress, 0)
            verify(gate.busy)
            tryCompare(gate, "busy", false)
        }
        function test_6_arranging_has_no_focus() {
            const p = mid(0)
            mouseClick(win, p.x, p.y)
            desk.editMode = true
            compare(wf.index, -1)
        }
        function test_7_pictures() {
            const p = mid(1)
            mouseMove(win, p.x, p.y)
            const r = ring(1)
            const pal = find(desk, c => c.hoverDelay !== undefined)
            pal.hoverDelay = 10
            wait(100)
            for (const light of [false, true]) {
                if (light) { Cache.publish({ bg: "#eff0f1", text: "#232629", faint: "#60666c", accent: "#d9533a" }); pal.hoverDelay = 10 }
                for (const v of [0, 0.2, 0.45, 0.7, 1]) {
                    mouseMove(win, 2, 2)
                    mouseMove(win, p.x, p.y)
                    wait(30)
                    // hold the animation at this point
                    pal.hoverFocus = false
                    r.progress = v
                    wait(80)
                    grabImage(win).save("/tmp/focus-" + (light ? "light-" : "dark-") + Math.round(v * 100) + ".png")
                    pal.hoverFocus = true
                }
            }
            mouseMove(win, 2, 2)
            const look = find(desk, c => c.cardHeight !== undefined && c.title === "Appearance")
            look.open()
            wait(300)
            grabImage(win).save("/tmp/focus-appearance.png")
            look.close()
            Cache.publish({ bg: "#171c27", text: "#ede4d3", corners: "rounded" })
            pal.hoverDelay = 10
            pal.hoverFocus = false
            mouseMove(win, p.x, p.y)
            r.progress = 0.45
            wait(100)
            grabImage(win).save("/tmp/focus-rounded.png")
        }
    }
}
