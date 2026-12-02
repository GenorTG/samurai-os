// What the planner says a disk layout does: the same facts on the disk and summary pages.
import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: view
    property var plan: ({})
    function bullets(list) { return (list ?? []).map(row => "•  " + row).join("\n") }

    Layout.fillWidth: true
    spacing: 8
    Notice {
        visible: (view.plan.error ?? "") !== ""
        kind: "danger"
        title: "This layout is not possible"
        text: view.plan.error ?? ""
    }
    Notice {
        visible: (view.plan.incomplete ?? "") !== ""
        kind: "warning"
        title: "Not finished"
        text: view.plan.incomplete ?? ""
    }
    Notice {
        visible: (view.plan.destroys ?? []).length > 0
        kind: "danger"
        title: "Data that will be permanently lost"
        text: view.bullets(view.plan.destroys)
    }
    Notice {
        visible: (view.plan.changes ?? []).length > 0
        title: (view.plan.destroys ?? []).length > 0 ? "Other changes"
               : "Changes (no existing partition is deleted or formatted)"
        text: view.bullets(view.plan.changes)
    }
    Notice {
        visible: (view.plan.keeps ?? []).length > 0
        kind: "ok"
        title: "Not touched"
        text: view.bullets(view.plan.keeps)
    }
    Notice {
        visible: (view.plan.warnings ?? []).length > 0
        kind: "warning"
        title: "Read before you continue"
        text: view.bullets(view.plan.warnings)
    }
    Notice {
        visible: (view.plan.disabled ?? []).length > 0
        kind: "warning"
        title: "Switched off by these choices"
        text: view.bullets(view.plan.disabled)
    }
}
