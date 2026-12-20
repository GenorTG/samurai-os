// Run: QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests/gui/tst_wheel_gate.qml
import QtQuick
import QtTest
import "../../dashboard/plasmoid/contents/ui"

Item {
    id: win
    width: 400
    height: 400

    Flickable {
        id: desk
        anchors.fill: parent
        contentHeight: 3000
        Item {
            id: cells
            width: 400
            height: 3000
            ListView {                  // inner list: y 100..200
                id: list
                y: 100; width: 400; height: 100
                clip: true
                model: 20
                delegate: Item { width: 400; height: 20 }
            }
            MouseArea {                 // stands for a terminal / embedded app: y 250..350
                id: raw
                property bool wheelRaw: true
                property int turns: 0
                y: 250; width: 400; height: 100
                onWheel: turns++
            }
            Rectangle { y: 100; width: 400; height: 100; color: "transparent" }   // decoration on top
        }
    }
    WheelGate {
        id: gate
        anchors.fill: parent
        desktop: desk
        content: cells
        focusItem: cells            // the focused widget; unfocused cases null it
    }

    TestCase {
        name: "WheelGate"
        when: windowShown

        function init() {
            gate.focusItem = cells
            gate.owner = null
            gate.last = 0
            desk.contentY = 0
            list.contentY = 0
            raw.turns = 0
        }
        function turn(y, notches) { mouseWheel(win, 200, y, 0, 120 * notches) }
        function idle() { wait(gate.idleMs + 60) }

        function test_desktop_keeps_gesture_over_inner_areas() {
            turn(20, -1)
            tryCompare(desk, "contentY", 200)
            desk.contentY = 0
            turn(150, -1)               // now over the list
            tryCompare(desk, "contentY", 200)
            compare(list.contentY, 0)
            desk.contentY = 0
            turn(300, -1)               // now over the terminal
            tryCompare(desk, "contentY", 200)
            compare(raw.turns, 0)
        }
        function test_unfocused_wheel_always_scrolls_desktop() {
            gate.focusItem = null
            turn(150, -1)               // over the list
            tryCompare(desk, "contentY", 200)
            compare(list.contentY, 0)
            desk.contentY = 0
            idle()
            turn(300, -1)               // over the terminal
            tryCompare(desk, "contentY", 200)
            compare(raw.turns, 0)
        }
        function test_inner_list_when_gesture_starts_on_it_and_holds_at_end() {
            turn(150, -1)
            tryCompare(list, "contentY", 200)
            turn(150, -1)
            tryCompare(list, "contentY", 300)       // the end
            turn(150, -1)
            turn(20, -1)                            // pointer left the list, same gesture
            wait(150)
            compare(desk.contentY, 0)
        }
        function test_list_at_end_passes_a_new_gesture_to_desktop() {
            list.contentY = 300
            turn(150, -1)
            tryCompare(desk, "contentY", 200)
        }
        function test_new_gesture_after_idle() {
            turn(20, -1)
            tryCompare(desk, "contentY", 200)
            desk.contentY = 0
            idle()
            turn(150, -1)
            tryCompare(list, "contentY", 200)
            compare(desk.contentY, 0)
        }
        function test_raw_item_gets_its_own_gesture_only() {
            turn(300, -1)
            turn(300, -1)
            compare(raw.turns, 2)
            turn(20, -1)                // left the terminal mid-gesture: the desktop stays put
            wait(150)
            compare(desk.contentY, 0)
        }
        function test_touchpad_pixels_follow_at_once() {
            verify(gate.take(200, 20, -40, -480))
            compare(desk.contentY, 100)
        }
        // what Qt on Wayland sends for one mouse notch: 15 pixels and 120 units
        function test_wayland_wheel_notch_is_a_whole_step() {
            verify(gate.take(200, 20, -15, -120))
            tryCompare(desk, "contentY", 200)
        }
        function test_notches_add_up_during_glide() {
            turn(20, -1)
            turn(20, -1)
            tryCompare(desk, "contentY", 400)
        }
    }
}
