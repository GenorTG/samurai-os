// A searchable single-choice list (time zones, locales, keyboard layouts).
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: picker
    property string label: ""
    property var values: []
    property string value: ""
    signal picked(string value)

    readonly property var shown: {
        const needle = search.text.trim().toLowerCase().replace(/ /g, "_")
        if (needle === "")
            return values
        // exact name first, then names that start with it, then the rest ("pl" before
        // "apple-…")
        const exact = [], prefix = [], other = []
        for (const v of values) {
            const low = v.toLowerCase()
            const at = low.indexOf(needle)
            if (at < 0)
                continue
            if (low === needle)
                exact.push(v)
            else if (at === 0 || low[at - 1] === "/")
                prefix.push(v)
            else
                other.push(v)
        }
        return exact.concat(prefix, other)
    }
    function reveal() {
        const at = shown.indexOf(value)
        if (at >= 0)
            list.positionViewAtIndex(at, ListView.Center)
    }
    function focusSearch() { search.forceActiveFocus() }

    spacing: Theme.s2
    // a new search shows its best matches; without one the selection is centred
    onShownChanged: Qt.callLater(search.text === "" ? reveal : list.positionViewAtBeginning)

    PlainLabel { text: picker.label; font.bold: true }
    TextField {
        id: search
        Layout.fillWidth: true
        placeholderText: "Search…"
        // Enter takes the first match
        onAccepted: if (picker.shown.length > 0) picker.picked(picker.shown[0])
    }
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: Theme.radius
        color: Theme.surface
        border.color: Theme.border
        clip: true
        ListView {
            id: list
            anchors.fill: parent
            anchors.margins: 1
            clip: true
            model: picker.shown
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            Label {
                anchors.centerIn: parent
                visible: list.count === 0
                text: "Nothing matches."
                color: Theme.muted
            }
            delegate: ItemDelegate {
                id: item
                required property string modelData
                width: list.width
                implicitHeight: 32
                text: modelData
                hoverEnabled: true
                highlighted: modelData === picker.value
                onClicked: picker.picked(modelData)
                background: Rectangle {
                    color: item.highlighted ? Theme.alpha(Theme.accent, 0.28)
                           : item.hovered ? Theme.alpha(Theme.text, 0.07) : "transparent"
                    border.width: item.visualFocus ? 2 : 0
                    border.color: Theme.accent
                }
                contentItem: Label {
                    text: item.text
                    elide: Text.ElideRight
                    font.bold: item.highlighted
                    verticalAlignment: Text.AlignVCenter
                }
            }
            Component.onCompleted: Qt.callLater(picker.reveal)
        }
    }
    PlainLabel { text: "Selected: " + picker.value; color: Theme.muted; font.pointSize: Theme.fsCaption + 0.5 }
}
