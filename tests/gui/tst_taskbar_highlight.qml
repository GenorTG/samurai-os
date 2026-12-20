// One highlight on the taskbar (app entry, widget button or Desktop), driven by the real desktop.
// Run through tests/gui/taskbar_highlight.sh.
import QtQuick
import QtTest
import org.kde.taskmanager as TaskManager
import org.kde.kwindowsystem
import "../../dashboard/plasmoid/contents/ui"

Item {
    id: win
    width: 1366
    height: 768

    Dashboard { id: desk; width: parent.width; height: 700 }
    Loader {
        id: applet
        source: "file:///tmp/samurai-taskbar-qa/ui/main.qml"
    }
    Rectangle { y: 708; width: parent.width; height: 60; color: "#141820" }   // the panel
    Loader {
        id: bar
        y: 710
        width: parent.width
        height: 46
        sourceComponent: applet.item ? applet.item.fullRepresentation : null
    }

    TestCase {
        name: "TaskbarHighlight"
        when: windowShown

        function all(item, test, into) {
            if (test(item)) into.push(item)
            for (let i = 0; i < item.children.length; i++) all(item.children[i], test, into)
            return into
        }
        // everything on the bar drawn as lit
        function lit() {
            const names = []
            for (const c of all(bar.item, c => c.activeWindow === true || c.lit === true, []))
                names.push(c.activeWindow === true ? "app" : c.modelData ? c.modelData.title : "Desktop")
            return names.join(",")
        }
        function expect(what, picture) {
            tryVerify(() => lit() === what, 6000, "lit: '" + lit() + "', expected '" + what + "'")
            wait(200)
            grabImage(win).save("/tmp/bar-" + picture + ".png")   // the bar is the bottom 46 px
        }
        function windows(list) { TaskManager.World.set(list) }
        readonly property var firefox: ({ title: "Firefox", active: true, min: false })
        readonly property var parked: ({ title: "Firefox", active: false, min: true })

        function test_transitions() {
            wait(2500)                      // the desktop's own priming
            expect("Desktop", "1-desktop")
            windows([firefox])
            expect("app", "2-firefox")
            windows([parked])
            desk.showPane("shortcuts")      // Messaging button, strip and start menu all end here
            expect("Messaging", "3-messaging")
            desk.zoomOut()                  // Esc and the header arrow
            expect("Desktop", "4-closed")
            desk.showPane("clock")
            expect("Console", "5-console")
            windows([firefox])              // an app comes to the front over the open widget
            expect("app", "6-app-over-widget")
            KWindowSystem.showingDesktop = true   // Meta+D, KWin may still call Firefox active
            expect("Console", "7-metad-widget")
            desk.zoomOut()
            expect("Desktop", "8-metad-desktop")
            KWindowSystem.showingDesktop = false
            expect("app", "9-back-to-app")
            windows([{ title: "Firefox", active: false, min: false }])
            expect("", "10-window-up-unfocused")
        }

        // after a shell restart the new taskbar reads what is open
        function test_z_restart() {
            windows([])
            desk.showPane("clock")
            expect("Console", "11-before-restart")
            applet.active = false
            applet.active = true
            expect("Console", "12-after-restart")
        }
    }
}
