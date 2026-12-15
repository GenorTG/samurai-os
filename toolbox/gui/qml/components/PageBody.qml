// The column every page puts its content in, with the shared loading and error states on top.
import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: body

    property bool loading: false
    property string errorText: ""

    spacing: Washi.s4

    WNotice {
        Layout.fillWidth: true
        kind: "error"
        text: applicationWindow().escapeHtml(body.errorText)
        visible: body.errorText !== ""
    }

    WBusy {
        Layout.alignment: Qt.AlignHCenter
        visible: body.loading
    }
}
