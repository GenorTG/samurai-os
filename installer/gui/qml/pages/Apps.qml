import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../components"

ColumnLayout {
    id: page
    spacing: Theme.s2
    function activate() { search.forceActiveFocus() }
    function listKey(app) { return app.category === "browsers" ? "browsers" : "apps" }
    function isOn(app) { return installer.choices[listKey(app)].indexOf(app.id) >= 0 }

    // one place per choice: an app another page decides is not offered here. It only shows
    // when a loaded profile lists it anyway, so it can be seen and unticked. A string, so the list
    // (and its scroll position) is rebuilt only when one of those listed ids changes.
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
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        spacing: Theme.s3
        TextField {
            id: search
            objectName: "appSearch"
            Layout.fillWidth: true
            placeholderText: "Search " + page.catalog.length + " applications…"
        }
        CheckBox { id: onlySelected; text: "Selected only" }
        Rectangle {
            implicitWidth: count.implicitWidth + 20
            implicitHeight: 26
            radius: 13
            color: page.selected > 0 ? Theme.alpha(Theme.accent, 0.25) : Theme.surface
            Label {
                id: count
                anchors.centerIn: parent
                text: page.selected + " selected"
                font.pointSize: Theme.fsCaption
            }
        }
    }
    Notice {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: window.facts.catalogError !== ""
        kind: "danger"
        title: "The application list could not be read"
        text: window.facts.catalogError
    }
    Notice {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: installer.offlineInstall
        text: "Offline install: of this list only Firefox and Ungoogled Chromium install now; the rest after the first boot."
    }
    Notice {
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        visible: installer.choices.desktop === "none"
        kind: "warning"
        text: "Without a desktop, browsers are not installed."
    }
    // the browser that opens links: only the browsers being installed
    RowLayout {
        Layout.fillWidth: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        spacing: Theme.s3
        visible: installer.choices.desktop !== "none" && installer.choices.browsers.length > 0
        Label { text: "Default browser (opens links)" }
        ComboBox {
            id: defaultBrowser
            objectName: "defaultBrowser"
            Layout.preferredWidth: 300
            readonly property var ids: installer.choices.browsers
            model: ids.map(id => { const a = page.catalog.find(x => x.id === id); return a ? a.name : id })
            currentIndex: ids.indexOf(installer.choices.default_browser)
            onActivated: at => installer.choices.default_browser = ids[at]
        }
    }
    PlainLabel {
        Layout.fillWidth: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        text: "Chosen on their own pages, not here: Docker, Ollama and AI command-line tools "
              + "(Development); Steam, Heroic and GOverlay (Gaming)."
        color: Theme.muted
        font.pointSize: Theme.fsCaption + 0.5
    }
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.maximumWidth: Theme.contentWidth
        Layout.alignment: Qt.AlignHCenter
        Layout.rightMargin: Theme.s3
        Layout.bottomMargin: Theme.s3
        radius: Theme.radius
        color: Theme.surface
        border.color: Theme.border
        clip: true
        ListView {
            id: list
            objectName: "appList"
            anchors.fill: parent
            anchors.margins: 1
            clip: true
            model: page.shown
            reuseItems: false
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            // category titles stick to the top while their apps scroll by
            section.property: "category_name"
            section.criteria: ViewSection.FullString
            section.labelPositioning: ViewSection.CurrentLabelAtStart | ViewSection.InlineLabels
            section.delegate: Rectangle {
                required property string section
                width: list.width
                height: 32
                color: Theme.mix(Theme.window, Theme.text, 0.08)
                PlainLabel {
                    anchors.verticalCenter: parent.verticalCenter
                    leftPadding: Theme.s4
                    text: parent.section
                    font.bold: true
                    font.pointSize: Theme.fsCaption
                    color: Theme.muted
                }
            }
            delegate: ItemDelegate {
                id: row
                required property var modelData
                width: list.width
                implicitHeight: 44
                hoverEnabled: true
                enabled: !(modelData.category === "browsers" && installer.choices.desktop === "none")
                         && !page.isIncluded(modelData)
                         && !(page.conflicts(modelData) && !page.isOn(modelData))
                readonly property bool on: page.isIncluded(modelData) || page.isOn(modelData)
                onClicked: installer.toggle(page.listKey(modelData), modelData.id, !page.isOn(modelData))
                background: Rectangle {
                    color: row.on ? Theme.alpha(Theme.accent, 0.10)
                           : row.hovered ? Theme.alpha(Theme.text, 0.06) : "transparent"
                    border.width: row.visualFocus ? 2 : 0
                    border.color: Theme.accent
                }
                contentItem: RowLayout {
                    spacing: Theme.s3
                    opacity: row.enabled ? 1 : 0.5
                    Rectangle {
                        Layout.leftMargin: Theme.s2
                        implicitWidth: 18
                        implicitHeight: 18
                        radius: 4
                        color: row.on ? Theme.accent : "transparent"
                        border.width: 2
                        border.color: row.on ? Theme.accent : Theme.faint
                        Label {
                            visible: row.on
                            anchors.centerIn: parent
                            text: "✓"
                            font.bold: true
                            font.pointSize: Theme.fsCaption - 1
                            color: Theme.window
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        PlainLabel {
                            Layout.fillWidth: true
                            text: row.modelData.name
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.bold: row.on
                        }
                        PlainLabel {
                            Layout.fillWidth: true
                            text: page.detail(row.modelData)
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            color: Theme.muted
                            font.pointSize: Theme.fsCaption
                        }
                    }
                }
            }
            Label {
                anchors.centerIn: parent
                visible: list.count === 0
                text: "Nothing matches “" + search.text + "”."
                color: Theme.muted
            }
        }
    }
}
