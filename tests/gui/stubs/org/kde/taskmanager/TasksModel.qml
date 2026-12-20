import QtQuick

ListModel {
    id: m
    enum Mode { GroupDisabled, SortManual, SortLastActivated }
    property bool filterByVirtualDesktop
    property bool filterByScreen
    property bool filterByActivity
    property bool filterNotMinimized
    property var virtualDesktop
    property int groupMode
    property int sortMode

    function index(row, column) { return row }
    function data(row, role) {
        const w = m.get(row)
        return role === 1 ? [w.display] : role === 2 ? w.IsMinimized : w.display
    }
    function sync() {
        const want = World.windows
        while (m.count > want.length) m.remove(m.count - 1)
        for (let i = 0; i < want.length; ++i) {
            const row = { display: want[i].title, IsActive: want[i].active === true,
                          IsMinimized: want[i].min === true, decoration: "" }
            if (i < m.count) m.set(i, row); else m.append(row)
        }
    }
    property var link: Connections { target: World; function onChanged() { m.sync() } }
    Component.onCompleted: sync()
}
