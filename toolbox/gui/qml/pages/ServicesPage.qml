// systemd units: system (helper verbs, administrator password for changes) and your own user
// units (the CLI as you). Search, failed filter, start/stop/restart/enable/disable.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    property bool userScope: false
    property bool failedOnly: false
    property string search: ""
    property var units: []
    property bool loading: false
    property string errorText: ""

    readonly property var win: applicationWindow()
    readonly property int shown: 120
    readonly property var matches: units.filter(u =>
        (!failedOnly || u.active === "failed")
        && (search === "" || u.unit.toLowerCase().includes(search.toLowerCase())
            || u.description.toLowerCase().includes(search.toLowerCase())))
    readonly property var failedCount: units.filter(u => u.active === "failed").length

    function reload() {
        loading = true
        const done = (code, out, err) => {
            loading = false
            const data = win.parse(out)
            errorText = data ? "" : "Could not list the units: " + err
            units = data ? data.units : []
        }
        if (userScope) {
            Backend.query(["services", "list", "--user", "--json"], done)
        } else {
            win.readSystem("services-list", ["services", "list", "--json"], done)
        }
    }
    function step(verb, unit) {
        // system units go through the helper; user units run as you
        return userScope ? { title: verb + " " + unit, cli: ["services", verb, unit, "--user"] }
                         : { title: verb + " " + unit, verb: "service-" + verb, args: [unit] }
    }
    function control(verb, unit, confirmFirst) {
        const steps = [step(verb, unit)]
        if (!confirmFirst) {
            win.run("services", steps)
            return
        }
        const text = {
            stop: "The service stops now and stays stopped until it is started again or you restart the computer.",
            restart: "The service is stopped and started again; programs using it may be interrupted.",
            disable: "The service stops now and no longer starts at boot."
        }
        win.confirmRun("services", {
            title: verb.charAt(0).toUpperCase() + verb.slice(1) + " " + unit,
            message: text[verb] || "",
            confirmText: verb.charAt(0).toUpperCase() + verb.slice(1),
            destructive: verb !== "restart",
            steps: steps
        })
    }

    title: "Services & startup"
    actions: Kirigami.Action {
        text: "Refresh"
        icon.name: "view-refresh"
        enabled: !page.loading
        onTriggered: page.reload()
    }
    onUserScopeChanged: reload()
    Component.onCompleted: reload()

    Connections {
        target: Backend
        function onFinished(tag, exitCode, output) {
            page.reload()
        }
    }

    PageBody {
        loading: page.loading
        errorText: page.errorText

        RowLayout {
            Layout.fillWidth: true
            spacing: Washi.s3
            WButton {
                text: "System"
                kind: page.userScope ? "secondary" : "primary"
                onClicked: page.userScope = false
            }
            WButton {
                text: "Your account"
                kind: page.userScope ? "primary" : "secondary"
                onClicked: page.userScope = true
            }
            WField {
                Layout.fillWidth: true
                placeholderText: "Search by name or description"
                onTextChanged: page.search = text
            }
            WCheck {
                text: "Failed only (" + page.failedCount + ")"
                checked: page.failedOnly
                onToggled: page.failedOnly = checked
            }
        }

        WNotice {
            visible: !page.userScope
            kind: "info"
            text: "Changing system services asks for the administrator password. Services the session depends on (dbus, logind, the display manager) cannot be stopped from here."
        }

        Repeater {
            model: page.matches.slice(0, page.shown)

            Card {
                id: card
                required property var modelData
                readonly property bool running: modelData.active === "active"
                readonly property bool locked: modelData.protected === true

                RowLayout {
                    spacing: Washi.s3
                    Badge {
                        text: card.modelData.active + (card.modelData.sub && card.modelData.sub !== card.modelData.active ? " · " + card.modelData.sub : "")
                        kind: card.modelData.active === "failed" ? "negative" : card.running ? "positive" : "neutral"
                        Layout.alignment: Qt.AlignTop
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Plain {
                            text: card.modelData.unit
                            font.weight: Font.DemiBold
                            wrapMode: Text.WrapAnywhere
                        }
                        Plain {
                            text: card.modelData.description + (card.modelData.description !== "" ? " · " : "") + card.modelData.enabled
                            opacity: 0.7
                        }
                    }
                    WButton {
                        text: card.running ? "Stop…" : "Start"
                        enabled: !Backend.busy && !(card.running && card.locked)
                        onClicked: card.running ? page.control("stop", card.modelData.unit, true)
                                                : page.control("start", card.modelData.unit, false)
                    }
                    WButton {
                        text: "Restart…"
                        enabled: !Backend.busy && card.running && !card.locked
                        onClicked: page.control("restart", card.modelData.unit, true)
                    }
                    WButton {
                        readonly property bool on: card.modelData.enabled === "enabled" || card.modelData.enabled === "enabled-runtime"
                        text: on ? "Disable…" : "Enable"
                        visible: ["enabled", "enabled-runtime", "disabled"].includes(card.modelData.enabled)
                        enabled: !Backend.busy && !(on && card.locked)
                        onClicked: on ? page.control("disable", card.modelData.unit, true)
                                      : page.control("enable", card.modelData.unit, false)
                    }
                }
            }
        }

        WLabel {
            visible: page.matches.length > page.shown
            text: (page.matches.length - page.shown) + " more: narrow the search to see them."
            opacity: 0.7
        }
        WLabel {
            visible: !page.loading && page.matches.length === 0
            text: "No unit matches."
            opacity: 0.7
        }
    }
}
