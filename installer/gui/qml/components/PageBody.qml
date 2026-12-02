// A scrollable page: children stack vertically in a centred, readable column.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ScrollView {
    id: view
    default property alias content: column.data
    clip: true
    contentWidth: availableWidth
    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

    ColumnLayout {
        id: column
        x: Math.max(0, (view.availableWidth - width) / 2)
        width: Math.min(view.availableWidth - Theme.s5, Theme.contentWidth)
        spacing: Theme.s2
    }
}
