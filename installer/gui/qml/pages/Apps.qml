import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

ColumnLayout {
    id: page
    spacing: 8
    function activate() { search.forceActiveFocus() }
    function listKey(app) { return app.category === "browsers" ? "browsers" : "apps" }
    function isOn(app) { return installer.choices[listKey(app)].indexOf(app.id) >= 0 }

    // one place per choice: an app another page decides is not offered here. It only shows
    // when a loaded profile lists it anyway, so it can be seen and unticked.
    // a string: it only changes (and rebuilds the list, losing the scroll position) when one of
    // those listed ids changes, not on every tick
    readonly property string listed: window.facts.apps.filter(a => a.owner !== "" && isOn(a))
                                                      .map(a => a.id).join(" ")
    readonly property var catalog: {
        const extra = listed.split(" ")
        return window.facts.apps.filter(a => a.owner === "" || extra.indexOf(a.id) >= 0)
    }
    function isIncluded(app) {
        const desktop = installer.choices.desktop
        return app.included === "all" || (app.included === "desktop" && desktop !== "none")
               || (app.included === "kde" && desktop === "kde")
    }
    function conflicts(app) { return app.docker_conflict && installer.choices.docker !== "none" }
    function detail(app) {
        if (isIncluded(app))
            return "Already included"
        if (conflicts(app))
            return "Not available with Docker (chosen on Development)"
        if (app.owner !== "")
            return "Listed by your profile; normally chosen by " + app.owner
        return app.description !== "" ? app.packages + "  —  " + app.description : app.packages
    }
    readonly property var shown: {
        const needle = search.text.trim().toLowerCase()
        return catalog.filter(a => {
            if (onlySelected.checked && !isOn(a))
                return false
            return needle === "" || (a.name + " " + a.id + " " + a.category_name + " " + a.packages)
                       .toLowerCase().indexOf(needle) >= 0
        })
    }
    readonly property int selected: installer.choices.apps.length + installer.choices.browsers.length

    RowLayout {
        Layout.fillWidth: true
        Layout.rightMargin: 12
        TextField {
            id: search
            objectName: "appSearch"
            Layout.fillWidth: true
            placeholderText: "Search " + page.catalog.length + " applications…"
        }
        CheckBox { id: onlySelected; text: "Selected only" }
        Label { text: "Selected: " + page.selected }
    }
    Notice {
        Layout.rightMargin: 12
        visible: window.facts.catalogError !== ""
        kind: "danger"
        title: "The application list could not be read"
        text: window.facts.catalogError
    }
    PlainLabel {
        Layout.fillWidth: true
        visible: installer.offlineInstall
        text: "Offline install: everything except Firefox installs after the first boot."
        opacity: 0.75
    }
    PlainLabel {
        visible: installer.choices.desktop === "none"
        text: "Without a desktop, browsers are not installed."
        color: "#f67400"
    }
    PlainLabel {
        Layout.fillWidth: true
        text: "Chosen on their own pages, not here: Docker, Ollama and AI command-line tools "
              + "(Development); Steam, Heroic and GOverlay (Gaming)."
        opacity: 0.75
    }
    Frame {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.rightMargin: 12
        Layout.bottomMargin: 8
        padding: 1
        ListView {
            id: list
            objectName: "appList"
            anchors.fill: parent
            clip: true
            model: page.shown
            reuseItems: false
            ScrollBar.vertical: ScrollBar {}
            // keep the scroll position when a tick rebuilds the "selected only" view
            delegate: ColumnLayout {
                id: row
                required property var modelData
                required property int index
                width: list.width - 14
                spacing: 0
                PlainLabel {
                    visible: row.index === 0
                             || page.shown[row.index - 1].category !== row.modelData.category
                    text: row.modelData.category_name
                    font.bold: true
                    leftPadding: 10
                    topPadding: 10
                    bottomPadding: 4
                }
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    CheckBox {
                        text: row.modelData.name
                        Layout.preferredWidth: 280
                        enabled: !(row.modelData.category === "browsers"
                                   && installer.choices.desktop === "none")
                                 && !page.isIncluded(row.modelData)
                                 && !(page.conflicts(row.modelData) && !page.isOn(row.modelData))
                        checked: page.isIncluded(row.modelData) || page.isOn(row.modelData)
                        onClicked: {
                            installer.toggle(page.listKey(row.modelData), row.modelData.id, checked)
                            checked = Qt.binding(() => page.isIncluded(row.modelData)
                                                       || page.isOn(row.modelData))
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: page.detail(row.modelData)
                        elide: Text.ElideRight
                        opacity: 0.7
                    }
                }
            }
            Label {
                anchors.centerIn: parent
                visible: list.count === 0
                text: "Nothing matches."
            }
        }
    }
}
