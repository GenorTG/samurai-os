// the window list every stub TasksModel shows; a test edits it with set()
pragma Singleton
import QtQuick
QtObject {
    property var windows: []   // {title, active, min}
    signal changed()
    function set(list) { windows = list; changed() }
}
