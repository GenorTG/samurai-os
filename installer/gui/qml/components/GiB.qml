// A size in whole GiB bound to a choice.
import QtQuick
import QtQuick.Controls

SpinBox {
    id: spin
    property int amount: 0
    signal edited(int gib)

    from: 0
    to: 1000000
    editable: true
    value: amount
    onValueModified: {
        const gib = value
        value = Qt.binding(() => spin.amount)
        edited(gib)
    }
}
