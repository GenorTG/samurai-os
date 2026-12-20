// The console's scale comes from its window, and terminals survive being built and torn down
// while the window renders (findings 147, 151). sh tests/gui/terminal_scale.sh
import QtQuick
import QtQuick.Window
import QtTest

Item {
    width: 800; height: 600

    Component {
        id: maker
        Loader {
            width: 700; height: 500
            Component.onCompleted: setSource(Qt.resolvedUrl("ui/NativeTerminal.qml"),
                                             { session: "stress", active: true })
        }
    }

    TestCase {
        name: "TerminalScale"
        when: windowShown

        function test_1_scale_is_the_windows() {
            const l = createTemporaryObject(maker, parent)
            tryCompare(l, "status", Loader.Ready)
            tryCompare(l.item, "dpr", l.item.Window.window.devicePixelRatio)
            console.log("dpr", l.item.dpr)
        }

        function test_2_create_destroy() {
            for (let i = 0; i < 1500; i++) {
                const l = maker.createObject(parent)
                if (i % 3 === 1) wait(1)          // let the measure / first frame start
                else if (i % 3 === 2) wait(20)
                l.destroy()
            }
            wait(500)
        }
    }
}
