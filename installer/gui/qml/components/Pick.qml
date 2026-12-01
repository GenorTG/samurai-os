// A combo box bound to a choice: rows are [{id, name}]; a pick only reports, the
// choice decides what is shown.
import QtQuick
import QtQuick.Controls

ComboBox {
    id: pick
    property var rows: []
    property string chosen: ""
    signal picked(string id)

    function position() { return rows.findIndex(r => r.id === chosen) }

    model: rows
    textRole: "name"
    implicitContentWidthPolicy: ComboBox.WidestText
    currentIndex: position()
    onActivated: index => {
        const id = rows[index].id
        currentIndex = Qt.binding(() => pick.position())
        picked(id)
    }
}
