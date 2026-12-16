// Migration prep wizard (docs/MIGRATION.md, "Decided flow"), one step at a time: a client of
// `samurai migrate scan | answers | prep fetch | prep disks | prep usb`. No migration logic here:
// every default comes from the scan (`default_on`, packages' `default_keep` and `service`).
// Used by the toolbox ("Move to Samurai") and by the standalone Samurai Migrate app.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.samurai.backend

Kirigami.ScrollablePage {
    id: page

    readonly property var win: applicationWindow()
    readonly property string dir: Backend.migrateDir()
    readonly property string answersPath: dir + "/answers.toml"

    readonly property var steps: ["This system", "What comes along", "Packages",
        "Desktop and encryption", "Left behind", "Save the answers", "Samurai OS image", "USB stick", "Done"]
    property int step: 0
    // tests/screenshots: jump here once the first scan has answered
    property int startStep: 0
    // screenshots (--open-entries): items start opened on their entries
    property bool openEntries: false

    property var inventory: null
    property bool scanning: false
    property bool scannedAsRoot: false
    property string errorText: ""
    // item id -> checked, for items whose state differs from the scan's default
    property var picked: ({})
    // entry key (`<item-id>:<path or unit>`) -> kept, where it differs from the conflict check
    property var entryPicked: ({})
    // package name -> kept, where it differs from the default
    property var pkgPicked: ({})
    property string pkgFilter: ""
    property string desktop: "samurai"
    property bool encrypt: false
    property bool backupConfirmed: false
    property string answersSaved: ""
    property string loadNote: ""
    property string isoPath: ""
    property var disks: []
    property int diskIndex: -1
    property string written: ""

    readonly property var choosable: inventory
        ? inventory.items.filter(i => i.how !== "info") : []
    readonly property var packages: inventory ? inventory.packages : []

    function isOn(item) {
        return picked[item.id] !== undefined ? picked[item.id] : item.default_on
    }
    function setOn(item, on) {
        const p = Object.assign({}, picked)
        if (on === item.default_on) {
            delete p[item.id]
        } else {
            p[item.id] = on
        }
        picked = p
        answersSaved = ""
    }
    // ---- entries inside an item: unit names for enabled units, paths for everything else
    function hasParts(item) {
        return (item.parts || []).length > 0
    }
    function entriesOf(item) {
        if (hasParts(item)) return item.parts.map(p => p.entry)
        return item.id === "services.system-enabled" ? item.detail : item.paths
    }
    function partOf(item, entry) {
        return (item.parts || []).find(p => p.entry === entry)
    }
    // a path entry is left out when an entry above it in the same item is (its folder, its library)
    function ancestorOff(item, entry) {
        if (!hasParts(item) || entry.charAt(0) !== "/") return false
        return item.parts.some(p => p.entry !== entry && p.entry.charAt(0) === "/"
            && entry.startsWith(p.entry + "/") && !ownOn(item, p.entry))
    }
    function entryEffective(item, entry) {
        return ownOn(item, entry) && !ancestorOff(item, entry)
    }
    function entryKey(item, entry) {
        return item.id + ":" + entry
    }
    function flagOf(item, entry) {
        return (item.flags || []).find(f => f.entry === entry)
    }
    // base and conflict entries start unticked (the old root keeps them anyway)
    function entryDefault(item, entry) {
        const f = flagOf(item, entry)
        return !f || f.level === "review"
    }
    function ownOn(item, entry) {
        const k = entryKey(item, entry)
        return entryPicked[k] !== undefined ? entryPicked[k] : entryDefault(item, entry)
    }
    function entryOn(item, entry) {
        return ownOn(item, entry)
    }
    function setEntry(item, entry, on) {
        const p = Object.assign({}, entryPicked)
        const k = entryKey(item, entry)
        if (on === entryDefault(item, entry)) {
            delete p[k]
        } else {
            p[k] = on
        }
        entryPicked = p
        answersSaved = ""
    }
    function keptEntries(item) {
        return entriesOf(item).filter(e => entryEffective(item, e)).length
    }
    // an item opens into per-entry ticks when it has several entries or any flag
    function expandable(item) {
        return item.how !== "info" && item.id !== "packages.explicit"
            && item.id !== "packages.flatpak"
            && (entriesOf(item).length > 1 || (item.flags || []).length > 0 || hasParts(item))
    }
    // items that open into parts still show the detail lines that are not just their parts again
    function detailBesidesParts(item) {
        return ["apps.comfyui", "apps.steam", "services.cron", "services.libvirt"]
            .some(p => item.id.startsWith(p))
            ? item.detail : []
    }
    function areaOf(item, entry) {
        const f = flagOf(item, entry)
        if (f) return f.area
        const p = partOf(item, entry)
        return p ? p.group : "other"
    }
    function partLabel(item, entry) {
        const p = partOf(item, entry)
        return p ? p.label : entry
    }
    function areasOf(item) {
        const seen = []
        for (const e of entriesOf(item)) {
            const a = areaOf(item, e)
            if (!seen.includes(a)) seen.push(a)
        }
        // flagged areas first (parts keep their scan order), the unflagged rest last
        const flagged = seen.filter(a => (item.flags || []).some(f => f.area === a))
        const rest = seen.filter(a => !flagged.includes(a) && a !== "other")
        return flagged.concat(rest, seen.includes("other") ? ["other"] : [])
    }
    readonly property var levelText: ({
        "conflict": "conflict", "base": "Samurai sets this up", "review": "review" })
    function levelColor(level) {
        return level === "conflict" ? Washi.danger
             : level === "base" ? Washi.warn
             : Washi.ai
    }
    // every flag of the scan, with its item: the conflict check summary
    readonly property var allFlags: {
        const out = []
        if (!inventory) return out
        for (const i of inventory.items) {
            for (const f of (i.flags || [])) {
                out.push({ item: i, flag: f })
            }
        }
        return out
    }
    // the summary: one row per area, the areas with conflicts first
    readonly property var areaSummary: {
        const by = {}
        for (const x of allFlags) {
            const a = by[x.flag.area] || (by[x.flag.area] = { area: x.flag.area, conflict: 0, base: 0, review: 0, names: [] })
            a[x.flag.level] += 1
            const name = x.flag.entry.split("/").pop()
            if (!a.names.includes(name)) a.names.push(name)
        }
        return Object.values(by).sort((p, q) => (q.conflict - p.conflict) || (q.base - p.base)
                                                  || p.area.localeCompare(q.area))
    }
    function flagCount(level) {
        return allFlags.filter(x => x.flag.level === level).length
    }
    function itemOn(id) {
        const item = choosable.find(i => i.id === id)
        return item === undefined || isOn(item)
    }
    // what `samurai migrate answers` does with a package when nobody touches it: the scan's
    // default, and a skipped service takes its packages along
    function pkgDefault(p) {
        return p.default_keep && !(p.service && !itemOn(p.service))
    }
    function pkgOn(p) {
        return pkgPicked[p.name] !== undefined ? pkgPicked[p.name] : pkgDefault(p)
    }
    function setPkg(p, on) {
        const m = Object.assign({}, pkgPicked)
        m[p.name] = on
        pkgPicked = m
        answersSaved = ""
    }
    function resetPkgs() {
        pkgPicked = {}
        answersSaved = ""
    }
    // unticked items and what the scan could not carry (info items of the left-behind scan)
    readonly property var notComing: inventory ? inventory.items.filter(i =>
        (i.how !== "info" && !isOn(i))
        || (i.how === "info" && (i.id === "leftover.unreadable" || i.id === "leftover.nested"))) : []
    readonly property var pkgsLeft: packages.filter(p => !pkgOn(p))
    readonly property int aurCount: packages.filter(p => p.map === "aur" && pkgOn(p)).length
    readonly property int keptCount: {
        let n = 0
        for (const p of packages) {
            n += pkgOn(p) ? 1 : 0
        }
        return n
    }

    // started as administrator (sudo/pkexec) the app has one scan: the full one
    readonly property bool appIsRoot: win.runningAsRoot === true
    property bool scanAsRoot: false

    // a scan is a task: its progress (stderr) streams into the log shown on the first step,
    // its JSON report (stdout) is captured and handed to scanned()
    function scan(asRoot) {
        scanning = true
        scanAsRoot = asRoot
        errorText = ""
        const step = asRoot
            ? { title: "Scan this system as administrator", verb: "migrate-scan", args: [], capture: true }
            : { title: "Scan this system as " + (inventory ? inventory.host : "you"),
                cli: ["migrate", "scan", "--json"], capture: true }
        if (!Backend.start("migrate-scan", [step])) {
            scanning = false
            errorText = "Another task is still running."
        }
    }
    function scanned(code, out) {
        scanning = false
        const data = code === 0 ? win.parse(out) : null
        errorText = data ? ""
            : code === 126 ? "The administrator password was not given: nothing was scanned."
            : "The scan failed (exit code " + code + "): see the log below."
        if (!data) {
            return
        }
        inventory = data
        scannedAsRoot = scanAsRoot
        picked = {}
        entryPicked = {}
        pkgPicked = {}
        answersSaved = ""
        if (startStep > 0) {
            step = startStep
            startStep = 0
            if (step === 7) {
                reloadDisks()
            }
        }
    }

    // ---------------------------------------------------------------- presentation helpers
    readonly property var categoryOrder: ["apps", "services", "identity", "system config",
        "packages", "left behind"]
    readonly property var categoryTitle: ({
        "apps": "Apps and their data",
        "services": "Services, containers and VMs",
        "identity": "Identity: users, keys, logins, Tailscale",
        "system config": "System configuration",
        "packages": "Installed software",
        "left behind": "Files outside your home that no package owns (/opt, /usr/local, /var/lib, /etc)"
    })
    // info items that are only notes, not something that moves
    readonly property var noteIds: ["services.timers", "services.listening", "apps.default-apps",
        "leftover.unreadable", "leftover.nested"]
    function howText(item) {
        switch (item.how) {
        case "copy": return "copied into the new system"
        case "keep-in-place": return "stays where it is, nothing copied"
        default: return page.noteIds.includes(item.id) ? "for your information"
                                                       : "comes along with your home folder"
        }
    }
    function categoriesOf(items) {
        const seen = []
        for (const c of categoryOrder.concat(items.map(i => i.category))) {
            if (!seen.includes(c) && items.some(i => i.category === c)) {
                seen.push(c)
            }
        }
        return seen
    }
    // what the item list shows: every choosable item and the informational ones that move with
    // the home (chat apps, CLI tools); pure notes are shown too, unticked-looking
    readonly property var listed: inventory ? inventory.items.filter(i =>
        i.how !== "info" || !(i.id === "leftover.unreadable" || i.id === "leftover.nested")) : []
    readonly property var pkgGroups: [
        { map: "keep", title: "Official Arch repositories", how: "installed again from Samurai's mirrors" },
        { map: "chaotic", title: "Chaotic-AUR", how: "installed again, prebuilt" },
        { map: "aur", title: "AUR", how: "rebuilt with yay after the first boot" },
        { map: "replace", title: "Replaced by a Samurai package", how: "Tick = you get the Samurai package after the arrow in place of the old one. Untick = the old package is dropped and nothing replaces it" },
        { map: "drop", title: "Left out by default", how: "distro tools Samurai replaces; tick to keep" },
        { map: "unmapped", title: "Unknown repository", how: "not found in any repository Samurai uses" }
    ]
    readonly property var flatpaks: {
        const f = inventory ? inventory.items.find(i => i.id === "packages.flatpak") : undefined
        return f ? f.detail.map(l => l.split("\t")[0]) : []
    }

    /// Loads the answers saved earlier into the wizard, on top of the current scan: what the file
    /// selects, leaves out and keeps, the desktop and the encryption choice.
    function loadAnswers() {
        loadNote = ""
        Backend.query(["migrate", "answers", "--show", answersPath], (code, out, err) => {
            const a = code === 0 ? win.parse(out) : null
            if (!a || !inventory) {
                loadNote = "No saved answers found at " + answersPath
                return
            }
            const sel = a.selected || []
            const omit = a.omit || []
            const pk = {}
            for (const n of (a.keep || [])) pk[n] = true
            for (const n of (a.drop || [])) pk[n] = false
            const p = {}
            for (const i of choosable) {
                if (sel.includes(i.id) !== i.default_on) p[i.id] = sel.includes(i.id)
            }
            picked = p
            const ep = {}
            for (const i of choosable.filter(i => sel.includes(i.id))) {
                for (const e of entriesOf(i)) {
                    const on = !omit.includes(entryKey(i, e))
                    if (on !== entryDefault(i, e)) ep[entryKey(i, e)] = on
                }
            }
            entryPicked = ep
            pkgPicked = pk
            desktop = a.desktop === "your-kde" ? "your-kde" : "samurai"
            encrypt = a.encryption === "reencrypt-in-place"
            backupConfirmed = false
            answersSaved = ""
            loadNote = "Loaded your saved answers (" + sel.length + " items). Check the steps, then save again."
        })
    }

    /// `samurai migrate answers` arguments for the current choices.
    function answersArgs() {
        const skip = choosable.filter(i => i.default_on && !isOn(i)).map(i => i.id)
        // `answers` runs as the user and scans again: after a scan as administrator every chosen
        // item is named, or what only root can read (service state under /var/lib, network
        // secrets) silently drops out of the stick's answers (VM run 15)
        const add = choosable.filter(i => isOn(i) && (!i.default_on || scannedAsRoot)).map(i => i.id)
        const drop = packages.filter(p => pkgDefault(p) && !pkgOn(p)).map(p => p.name)
        const keep = packages.filter(p => !pkgDefault(p) && pkgOn(p)).map(p => p.name)
        let a = ["migrate", "answers", "--out", answersPath, "--desktop", desktop]
        if (skip.length > 0) {
            a.push("--skip", skip.join(","))
        }
        if (add.length > 0) {
            a.push("--add", add.join(","))
        }
        if (drop.length > 0) {
            a.push("--drop-pkg", drop.join(","))
        }
        if (keep.length > 0) {
            a.push("--keep-pkg", keep.join(","))
        }
        // entries: every left-out entry is named (a scan as user may not see a root-only one,
        // and its default would then be "kept"); entries kept against the check are named too.
        // One flag per key: paths may hold commas.
        for (const i of choosable.filter(i => isOn(i))) {
            for (const e of entriesOf(i)) {
                const on = entryOn(i, e)
                if (!on) {
                    a.push("--omit", entryKey(i, e))
                } else if (!entryDefault(i, e)) {
                    a.push("--keep-entry", entryKey(i, e))
                }
            }
        }
        a.push("--encryption", encrypt ? "reencrypt-in-place" : "none")
        if (encrypt && backupConfirmed) {
            a.push("--backup-confirmed")
        }
        return a
    }

    function reloadDisks() {
        Backend.query(["migrate", "prep", "disks", "--json"], (code, out, err) => {
            const data = win.parse(out)
            disks = data ? data.disks : []
            const ok = disks.findIndex(d => !d.refused)
            diskIndex = disks.length === 0 ? -1 : (ok >= 0 ? ok : 0)
        })
    }

    readonly property bool canNext: {
        switch (step) {
        case 0: return inventory !== null && !scanning
        case 3: return !encrypt || backupConfirmed
        case 5: return answersSaved !== ""
        case 6: return isoPath.endsWith(".iso")
        default: return step < 7
        }
    }

    title: "Move to Samurai OS"
    // the wizard's Back / Next sit in a bar at the bottom: Next is the one filled button
    footer: Rectangle {
        visible: page.step < 8
        implicitHeight: visible ? navRow.implicitHeight + Washi.s4 * 2 : 0
        color: Washi.bg
        Rectangle {
            width: parent.width
            height: Washi.hairline
            color: Washi.line
        }
        RowLayout {
            id: navRow
            anchors.fill: parent
            anchors.margins: Washi.s4
            spacing: Washi.s2
            Item { Layout.fillWidth: true }
            WButton {
                objectName: "back"
                text: "Back"
                visible: page.step > 0 && page.step < 8
                enabled: !Backend.busy
                onClicked: page.step--
            }
            WButton {
                objectName: "next"
                kind: page.step === 0 && page.inventory === null ? "secondary" : "primary"
                text: "Next"
                visible: page.step < 7
                enabled: page.canNext && !Backend.busy
                onClicked: {
                    page.step++
                    if (page.step === 7) {
                        page.reloadDisks()
                    }
                }
            }
        }
    }
    // Washi: the page paints its own paper, and Kirigami / Controls children follow the tokens
    background: Rectangle {
        color: Washi.bg
    }
    Kirigami.Theme.inherit: false
    Kirigami.Theme.textColor: Washi.ink
    Kirigami.Theme.backgroundColor: Washi.bg
    Kirigami.Theme.highlightColor: Washi.ai
    Kirigami.Theme.highlightedTextColor: Washi.indigoInk
    Kirigami.Theme.disabledTextColor: Washi.faint
    Kirigami.Theme.linkColor: Washi.ai
    palette.window: Washi.bg
    palette.windowText: Washi.ink
    palette.base: Washi.field
    palette.text: Washi.ink
    palette.button: Washi.surface
    palette.buttonText: Washi.ink
    palette.highlight: Washi.indigo
    palette.highlightedText: Washi.indigoInk
    palette.mid: Washi.line
    // no scan until the user asks for one; tests that open on a later step scan right away
    Component.onCompleted: if (startStep > 0) scan(appIsRoot)

    Connections {
        target: Backend
        function onFinished(tag, exitCode, output) {
            if (tag === "migrate-scan") {
                page.scanned(exitCode, output)
            } else if (tag === "migrate-answers" && exitCode === 0) {
                page.answersSaved = page.answersPath
            } else if (tag === "migrate-fetch" && exitCode === 0) {
                const m = /verified: (\S+\.iso)/.exec(output)
                if (m) {
                    page.isoPath = m[1]
                }
            } else if (tag === "migrate-usb") {
                if (exitCode === 0) {
                    page.step = 8
                } else {
                    page.reloadDisks()
                }
            }
        }
    }

    // one item of the scan, with everything the scan knows about it
    component ItemBlock: WFrame {
        id: block
        required property var item
        property bool all: false
        property bool open: page.openEntries
        readonly property bool choosable: item.how !== "info"
        readonly property bool split: page.expandable(item)
        readonly property int total: page.entriesOf(item).length
        readonly property var lines: item.detail.concat(
            item.paths.filter(p => !item.detail.some(d => d.includes(p))).map(p => "folder: " + p))
        Layout.fillWidth: true
        ColumnLayout {
            anchors.fill: parent
            spacing: 2
            RowLayout {
                Layout.fillWidth: true
                WCheck {
                    objectName: "item:" + block.item.id
                    visible: block.choosable
                    checked: block.choosable && page.isOn(block.item)
                    onToggled: page.setOn(block.item, checked)
                }
                Rectangle {   // no tick for items that are only shown: a small square mark
                    visible: !block.choosable
                    Layout.preferredWidth: Washi.s2
                    Layout.preferredHeight: Washi.s2
                    Layout.leftMargin: Washi.s2
                    Layout.rightMargin: Washi.s2
                    color: page.noteIds.includes(block.item.id) ? Washi.ai : Washi.good
                }
                Plain {
                    Layout.fillWidth: true
                    font.weight: Font.DemiBold
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                    text: block.item.label
                        + (block.item.bytes ? "  ·  " + page.win.humanBytes(block.item.bytes) : "")
                }
            }
            Plain {
                Layout.fillWidth: true
                Layout.leftMargin: Washi.s6
                wrapMode: Text.Wrap
                color: Washi.muted
                text: page.howText(block.item) + (block.item.secret ? "  ·  holds logins or keys" : "")
                    + (block.split && block.choosable
                       ? "  ·  " + page.keptEntries(block.item) + " of " + block.total + " kept" : "")
            }
            Plain {
                visible: block.choosable && block.split && block.item.how === "keep-in-place"
                Layout.fillWidth: true
                Layout.leftMargin: Washi.s6
                wrapMode: Text.Wrap
                color: Washi.muted
                text: "The files stay where they are, whatever you tick. A part you untick is "
                    + "left out of the plan: not registered, its service not carried, named in the final report."
            }
            Plain {
                visible: block.item.id === "home.base-overrides"
                Layout.fillWidth: true
                Layout.leftMargin: Washi.s6
                wrapMode: Text.Wrap
                font.weight: Font.DemiBold
                text: "Advice only, nothing to tick: your home subvolume is kept whole, so these stay. "
                    + "Rename the folder or file after the move if sound or the session misbehaves."
            }
            // info items with flags (home overrides): advice only, nothing is moved
            Repeater {
                model: block.choosable ? [] : (block.item.flags || [])
                EntryNote {
                    required property var modelData
                    flag: modelData
                    Layout.leftMargin: Washi.s6
                }
            }
            WButton {
                objectName: "entries:" + block.item.id
                visible: block.split && block.choosable
                Layout.leftMargin: Washi.s6
                flat: true
                icon.name: block.open ? "go-down" : "go-next"
                text: (block.open ? "Hide the " : "Choose from the ") + block.total + " entries"
                    + ((block.item.flags || []).length
                       ? "  ·  " + block.item.flags.length + " flagged" : "")
                Accessible.name: text
                onClicked: block.open = !block.open
            }
            // per-entry ticks, grouped by area, each group with its own tick
            Repeater {
                model: block.split && block.open && block.choosable ? page.areasOf(block.item) : []
                WFrame {
                    id: areaBox
                    required property string modelData
                    readonly property var entries: page.entriesOf(block.item)
                        .filter(e => page.areaOf(block.item, e) === areaBox.modelData)
                    readonly property int on: entries.filter(e => page.entryEffective(block.item, e)).length
                    Layout.fillWidth: true
                    Layout.leftMargin: Washi.s6
                    Layout.topMargin: Washi.s2
                    ColumnLayout {
                        anchors.fill: parent
                        spacing: Washi.s2
                        WCheck {
                            objectName: "area:" + block.item.id + ":" + areaBox.modelData
                            font.weight: Font.DemiBold
                            text: areaBox.modelData + "  (" + areaBox.on + " of "
                                + areaBox.entries.length + " kept)"
                            tristate: true
                            checkState: areaBox.on === 0 ? Qt.Unchecked
                                : areaBox.on === areaBox.entries.length ? Qt.Checked
                                : Qt.PartiallyChecked
                            nextCheckState: () => areaBox.on === areaBox.entries.length
                                ? Qt.Unchecked : Qt.Checked
                            onClicked: {
                                const want = areaBox.on !== areaBox.entries.length
                                for (const e of areaBox.entries) {
                                    page.setEntry(block.item, e, want)
                                }
                            }
                        }
                        Repeater {
                            model: areaBox.entries
                            Rectangle {
                                id: entryRow
                                required property string modelData
                                readonly property var flag: page.flagOf(block.item, modelData)
                                readonly property var part: page.partOf(block.item, modelData)
                                Layout.fillWidth: true
                                Layout.leftMargin: Washi.s4
                                implicitHeight: entryCol.implicitHeight + Washi.s4
                                radius: Washi.radius
                                color: Qt.alpha(Washi.ink, 0.05)
                                ColumnLayout {
                                    id: entryCol
                                    anchors.fill: parent
                                    anchors.margins: Washi.s2
                                    spacing: 0
                                    RowLayout {
                                        Layout.fillWidth: true
                                        WCheck {
                                            objectName: "entry:" + page.entryKey(block.item, entryRow.modelData)
                                            Accessible.name: page.partLabel(block.item, entryRow.modelData)
                                            enabled: !page.ancestorOff(block.item, entryRow.modelData)
                                            checked: page.entryEffective(block.item, entryRow.modelData)
                                            onToggled: page.setEntry(block.item, entryRow.modelData, checked)
                                        }
                                        Plain {
                                            Layout.fillWidth: true
                                            wrapMode: Text.WrapAnywhere
                                            font.family: entryRow.part ? "" : "monospace"
                                            font.pixelSize: Washi.textSmall
                                            text: page.partLabel(block.item, entryRow.modelData)
                                                + (entryRow.part && entryRow.part.bytes
                                                   ? "  ·  " + page.win.humanBytes(entryRow.part.bytes) : "")
                                        }
                                        LevelBadge {
                                            visible: entryRow.flag !== undefined
                                            level: entryRow.flag ? entryRow.flag.level : ""
                                        }
                                    }
                                    Plain {
                                        visible: text !== ""
                                        Layout.fillWidth: true
                                        Layout.leftMargin: Washi.s6
                                        wrapMode: Text.Wrap
                                        color: Washi.muted
                                        text: entryRow.flag ? entryRow.flag.reason
                                            : (entryRow.part ? entryRow.part.note : "")
                                    }
                                    Plain {
                                        visible: page.ancestorOff(block.item, entryRow.modelData)
                                        Layout.fillWidth: true
                                        Layout.leftMargin: Washi.s6
                                        wrapMode: Text.Wrap
                                        color: Washi.muted
                                        text: "left out together with the folder it is in"
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Repeater {
                model: block.split ? page.detailBesidesParts(block.item)
                    : (block.all ? block.lines : block.lines.slice(0, 6))
                Plain {
                    required property string modelData
                    Layout.fillWidth: true
                    Layout.leftMargin: Washi.s6
                    wrapMode: Text.Wrap
                    font.family: Washi.monoFamily
                    font.pixelSize: Washi.textSmall
                    text: "• " + modelData
                }
            }
            WButton {
                visible: !block.split && block.lines.length > 6
                Layout.leftMargin: Washi.s6
                flat: true
                text: block.all ? "Show less" : "Show all " + block.lines.length
                onClicked: block.all = !block.all
            }
        }
    }

    // own badge: the migrate app's QML module ships no components/Badge.qml
    component LevelBadge: Rectangle {
        id: lb
        property string level
        property string text: page.levelText[level] || level
        implicitWidth: lbText.implicitWidth + Washi.s3 * 2
        implicitHeight: lbText.implicitHeight + Washi.s1 * 2
        radius: Washi.radius
        color: Qt.alpha(page.levelColor(level), 0.14)
        border.width: Washi.hairline
        border.color: Qt.alpha(page.levelColor(level), 0.7)
        WLabel {
            id: lbText
            anchors.centerIn: parent
            text: lb.text
            textFormat: Text.PlainText
            color: page.levelColor(lb.level)
            font.pixelSize: Washi.textCaption
            font.weight: Font.DemiBold
            font.letterSpacing: 0.6
        }
    }
    // one flagged entry, read-only (summary card, home overrides)
    component EntryNote: RowLayout {
        property var flag
        property string itemId: ""
        Layout.fillWidth: true
        LevelBadge {
            level: parent.flag.level
            Layout.alignment: Qt.AlignTop
        }
        Plain {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: parent.flag.area + " · " + parent.flag.entry
                + (parent.itemId ? "  (" + parent.itemId + ")" : "") + "\n" + parent.flag.reason
        }
    }

    PageBody {
        loading: false
        errorText: page.errorText

        // ------------------------------------------------------------ where we are
        RowLayout {
            Layout.fillWidth: true
            spacing: Washi.s2
            Repeater {
                model: page.steps
                Rectangle {
                    required property string modelData
                    required property int index
                    Layout.fillWidth: true
                    implicitHeight: Washi.s1
                    // done: ink; the current step: the one vermilion brush stroke; to come: hairline
                    color: index === page.step ? Washi.brush : index < page.step ? Washi.ink : Washi.line
                }
            }
        }
        WHeading {
            objectName: "stepHeading"
            level: 2
            text: (page.step + 1) + " / " + page.steps.length + " · " + page.steps[page.step]
        }

        // ------------------------------------------------------------ 1. scan
        Card {
            objectName: "migrateScan"
            heading: "This system"
            visible: page.step === 0

            Plain {
                text: "Samurai Migrate prepares a USB stick. Nothing on this computer changes "
                    + "until you start the stick and confirm the move in the installer. The old "
                    + "system stays one boot entry away (\"Old system\") and `samurai migrate "
                    + "rollback` brings it back."
                color: Washi.muted
            }
            Plain {
                visible: page.inventory !== null
                font.weight: Font.DemiBold
                text: page.inventory ? page.inventory.distro + " on " + page.inventory.host
                    + " · " + page.inventory.root_fs + " · " + page.inventory.bootloader
                    + " · " + page.inventory.packages.length + " packages" : ""
            }
            Plain {
                visible: page.inventory === null && !page.scanning
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: "First the app looks at this computer: installed software, your services, "
                    + "apps and their data, logins and keys, disks. It only reads, and you can "
                    + "watch what it finds below. It takes a minute or two (folder sizes).\n\n"
                    + (page.appIsRoot
                       ? "The app runs as administrator, so the scan sees everything."
                       : "Scan as administrator (recommended) to also see Tailscale, Docker, "
                         + "service data under /var/lib and saved Wi-Fi/VPN passwords. "
                         + "\"Scan as you\" needs no password but misses those.")
            }
            Plain {
                visible: page.inventory !== null && !page.scanning
                text: page.scannedAsRoot ? "Scanned as administrator: everything was visible."
                    : "Scanned as you: Tailscale, Docker, /var/lib service data and network "
                      + "secrets were not visible. Scan as administrator to include them."
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                color: Washi.muted
            }
            Plain {
                visible: page.inventory !== null && !page.scanning
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: {
                    if (!page.inventory) return ""
                    const cats = page.categoriesOf(page.listed)
                    return "Found: " + cats.map(c => page.listed.filter(i => i.category === c).length
                        + " × " + c).join(" · ") + " · " + page.packages.length + " packages"
                        + (page.flatpaks.length ? " + " + page.flatpaks.length + " Flatpaks" : "")
                        + ". Next shows every item."
                }
            }
            Repeater {
                model: page.inventory ? page.inventory.warnings : []
                WNotice {
                    required property string modelData
                    Layout.fillWidth: true
                    visible: true
                    kind: "warning"
                    text: modelData
                }
            }
            RowLayout {
                spacing: Washi.s4
                WButton {
                    objectName: "scanRoot"
                    kind: page.inventory === null ? "primary" : "secondary"
                    text: page.appIsRoot
                        ? (page.inventory ? "Scan again" : "Start the scan")
                        : (page.inventory && page.scannedAsRoot ? "Scan again as administrator"
                                                                 : "Scan as administrator (recommended)")
                    icon.name: page.appIsRoot ? "system-search" : "dialog-password"
                    enabled: !page.scanning && !Backend.busy
                    onClicked: page.scan(true)
                }
                WButton {
                    objectName: "scanUser"
                    visible: !page.appIsRoot
                    text: page.inventory && !page.scannedAsRoot ? "Scan again as you" : "Scan as you"
                    icon.name: "system-search"
                    enabled: !page.scanning && !Backend.busy
                    onClicked: page.scan(false)
                }
                WButton {
                    objectName: "loadAnswers"
                    text: "Load saved answers"
                    icon.name: "document-open"
                    visible: page.inventory !== null
                    enabled: !page.scanning && !Backend.busy
                    onClicked: page.loadAnswers()
                }
                WBusy {
                    visible: page.scanning
                    running: visible
                    implicitHeight: Kirigami.Units.iconSizes.medium
                }
            }
            Plain {
                visible: page.loadNote !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: page.loadNote
                color: Washi.muted
            }
            // live progress: what the scan is looking at and what it found
            WFrame {
                visible: page.scanning || (Backend.log.count > 0 && page.step === 0)
                Layout.fillWidth: true
                Layout.preferredHeight: 260
                ListView {
                    id: scanLog
                    anchors.fill: parent
                    clip: true
                    model: Backend.log
                    boundsBehavior: Flickable.StopAtBounds
                    QQC2.ScrollBar.vertical: QQC2.ScrollBar {}
                    onCountChanged: Qt.callLater(scanLog.positionViewAtEnd)
                    delegate: WLabel {
                        required property string line
                        width: scanLog.width - Washi.s4
                        text: line
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.family: Washi.monoFamily
                        font.pixelSize: Washi.textSmall
                        font.weight: line.startsWith("»") ? Font.DemiBold : Font.Normal
                    }
                }
            }
        }

        // ------------------------------------------------------------ 2. items
        Card {
            heading: "What comes along"
            visible: page.step === 1

            Plain {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: "Everything the scan found, grouped. Ticked items move to Samurai. Your "
                    + "home folder is kept as it is, so everything inside it (chat logins, "
                    + "games, ComfyUI, tools in ~/.local) is at the same path afterwards. Big "
                    + "data (Steam libraries, ComfyUI models, Docker, VM disks) is never copied."
                color: Washi.muted
            }
            // conflict check: what would collide with what Samurai sets up itself
            WFrame {
                objectName: "conflictCheck"
                visible: page.allFlags.length > 0
                Layout.fillWidth: true
                Layout.topMargin: Washi.s4
                property bool all: page.openEntries
                id: conflictBox
                readonly property var order: ({ "conflict": 0, "base": 1, "review": 2 })
                readonly property var sorted: page.allFlags.slice().sort((p, q) =>
                    (order[p.flag.level] - order[q.flag.level]) || p.flag.area.localeCompare(q.flag.area))
                ColumnLayout {
                    anchors.fill: parent
                    spacing: Washi.s2
                    WHeading {
                        level: 4
                        text: "Conflict check"
                    }
                    Plain {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: page.flagCount("conflict") + " conflict · "
                            + page.flagCount("base") + " set up by Samurai · "
                            + page.flagCount("review") + " to review. Conflicts and what Samurai sets "
                            + "up itself (sound, login screen, network, boot, power, firewall) are "
                            + "left out by default; they stay on the old system, one boot entry "
                            + "away. Open an item below to tick single entries back in."
                        color: Washi.muted
                    }
                    // one row per area: counts by level and the names involved
                    Repeater {
                        model: page.areaSummary
                        Rectangle {
                            id: areaRow
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: areaLine.implicitHeight + Washi.s4
                            radius: Washi.radius
                            color: Qt.alpha(Washi.ink, 0.05)
                            RowLayout {
                                id: areaLine
                                anchors.fill: parent
                                anchors.margins: Washi.s2
                                WLabel {
                                    text: areaRow.modelData.area
                                    font.weight: Font.DemiBold
                                    Layout.preferredWidth: 80
                                }
                                Repeater {
                                    model: ["conflict", "base", "review"].filter(l => areaRow.modelData[l] > 0)
                                    LevelBadge {
                                        required property string modelData
                                        level: modelData
                                        text: areaRow.modelData[modelData] + " " + page.levelText[modelData]
                                    }
                                }
                                Plain {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    color: Washi.muted
                                    text: areaRow.modelData.names.join(", ")
                                }
                            }
                        }
                    }
                    WButton {
                        objectName: "conflictEntries"
                        flat: true
                        icon.name: conflictBox.all ? "go-down" : "go-next"
                        text: (conflictBox.all ? "Hide" : "Show") + " every flagged entry and why ("
                            + conflictBox.sorted.length + ")"
                        onClicked: conflictBox.all = !conflictBox.all
                    }
                    Repeater {
                        model: conflictBox.all ? conflictBox.sorted : []
                        EntryNote {
                            required property var modelData
                            flag: modelData.flag
                            itemId: modelData.item.id
                        }
                    }
                }
            }
            Repeater {
                model: page.step === 1 ? page.categoriesOf(page.listed) : []
                ColumnLayout {
                    id: group
                    required property string modelData
                    Layout.fillWidth: true
                    Layout.topMargin: Washi.s4
                    spacing: Washi.s2
                    WHeading {
                        level: 4
                        text: (page.categoryTitle[group.modelData] || group.modelData)
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                    }
                    Repeater {
                        model: page.listed.filter(i => i.category === group.modelData)
                        ItemBlock {
                            required property var modelData
                            item: modelData
                        }
                    }
                }
            }
        }

        // ------------------------------------------------------------ 3. packages
        Card {
            heading: "Packages"
            visible: page.step === 2

            Plain {
                text: page.keptCount + " of " + page.packages.length + " packages are installed "
                    + "again. Unticked ones are left out: distro tools Samurai replaces, a second "
                    + "boot loader or kernel, and the packages of services you skipped."
                wrapMode: Text.Wrap
                color: Washi.muted
            }
            RowLayout {
                Layout.fillWidth: true
                WField {
                    objectName: "pkgFilter"
                    Layout.fillWidth: true
                    placeholderText: "Filter packages"
                    onTextChanged: page.pkgFilter = text.trim()
                }
                WButton {
                    text: "Defaults"
                    icon.name: "edit-undo"
                    onClicked: page.resetPkgs()
                }
            }
            Repeater {
                model: page.step === 2 ? page.pkgGroups.filter(g => page.packages.some(p => p.map === g.map)) : []
                ColumnLayout {
                    id: pgroup
                    required property var modelData
                    readonly property var members: page.packages.filter(p => p.map === pgroup.modelData.map
                        && (page.pkgFilter === "" || p.name.includes(page.pkgFilter)))
                    readonly property int total: page.packages.filter(p => p.map === pgroup.modelData.map).length
                    property bool open: true
                    Layout.fillWidth: true
                    Layout.topMargin: Washi.s4
                    visible: members.length > 0
                    RowLayout {
                        Layout.fillWidth: true
                        WHeading {
                            level: 4
                            Layout.fillWidth: true
                            wrapMode: Text.Wrap
                            text: pgroup.modelData.title + " — " + pgroup.total + " packages, "
                                + pgroup.members.filter(p => page.pkgOn(p)).length + " kept"
                        }
                        WButton {
                            flat: true
                            text: pgroup.open ? "Hide" : "Show all"
                            onClicked: pgroup.open = !pgroup.open
                        }
                    }
                    Plain {
                        text: pgroup.modelData.how
                        color: Washi.muted
                    }
                    Flow {
                        visible: pgroup.open
                        Layout.fillWidth: true
                        spacing: Washi.s2
                        Repeater {
                            model: pgroup.open ? pgroup.members : []
                            WCheck {
                                id: pbox
                                required property var modelData
                                objectName: "pkg:" + modelData.name
                                // plain text: names come from the scan
                                text: modelData.name
                                    + (modelData.with ? " → " + modelData.with : "")
                                    + (modelData.service && !page.itemOn(modelData.service)
                                       ? " (" + modelData.service + " skipped)" : "")
                                checked: page.pkgOn(modelData)
                                onToggled: page.setPkg(modelData, checked)
                                QQC2.ToolTip.visible: hovered && !!modelData.why
                                QQC2.ToolTip.text: modelData.why || ""
                            }
                        }
                    }
                }
            }
            ColumnLayout {
                visible: page.flatpaks.length > 0
                Layout.fillWidth: true
                Layout.topMargin: Washi.s4
                WHeading {
                    level: 4
                    text: "Flatpak apps — " + page.flatpaks.length + " (installed again; their data in ~/.var stays)"
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                }
                Plain {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: page.flatpaks.join(", ")
                }
            }
        }

        // ------------------------------------------------------------ 4. desktop + encryption
        Card {
            heading: "Desktop at login"
            visible: page.step === 3

            Plain {
                text: "Both sessions are installed and can be picked at login. \"Your KDE\" keeps "
                    + "your current Plasma settings, panels and widgets."
                color: Washi.muted
            }
            WRadio {
                objectName: "desktopSamurai"
                text: "Samurai desktop"
                checked: page.desktop === "samurai"
                onToggled: if (checked) { page.desktop = "samurai"; page.answersSaved = "" }
            }
            WRadio {
                objectName: "desktopYourKde"
                text: "Your KDE"
                checked: page.desktop === "your-kde"
                onToggled: if (checked) { page.desktop = "your-kde"; page.answersSaved = "" }
            }
        }
        Card {
            heading: "Encryption"
            visible: page.step === 3

            WRadio {
                text: "Keep the disk unencrypted"
                checked: !page.encrypt
                onToggled: if (checked) { page.encrypt = false; page.answersSaved = "" }
            }
            WRadio {
                text: "Encrypt the whole partition in place (rewrites every used block)"
                checked: page.encrypt
                onToggled: if (checked) { page.encrypt = true; page.answersSaved = "" }
            }
            WCheck {
                visible: page.encrypt
                text: "I have a backup of everything I cannot replace"
                checked: page.backupConfirmed
                onToggled: { page.backupConfirmed = checked; page.answersSaved = "" }
            }
        }

        // ------------------------------------------------------------ 5. nothing silently lost
        Card {
            objectName: "leftBehind"
            heading: "What will NOT come over"
            visible: page.step === 4

            Plain {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: page.notComing.length === 0 && page.pkgsLeft.length === 0
                    ? "Everything the scan found comes along."
                    : "Nothing below is deleted: it stays in the old system's subvolume "
                      + "(\"Old system\" boot entry) until you remove it. Go back to change it."
                color: Washi.muted
            }
            Repeater {
                model: page.step === 4 ? page.notComing : []
                ItemBlock {
                    required property var modelData
                    item: modelData
                }
            }
            Plain {
                visible: page.pkgsLeft.length > 0
                font.weight: Font.DemiBold
                text: page.pkgsLeft.length + " packages not installed again"
            }
            Plain {
                visible: page.pkgsLeft.length > 0
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: page.pkgsLeft.map(p => p.name + (p.why ? " (" + p.why + ")"
                    : p.map === "unmapped" ? " (unknown repository " + p.repo + ")" : "")).join(", ")
            }
            Plain {
                visible: page.aurCount > 0
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Washi.muted
                text: page.aurCount + " kept packages come from the AUR: they are rebuilt with yay "
                    + "after the first boot."
            }
        }

        // ------------------------------------------------------------ 6. save
        Card {
            heading: "Save the answers"
            visible: page.step === 5

            Plain {
                text: "Items: " + page.choosable.filter(i => page.isOn(i)).length + " of "
                    + page.choosable.length + " · packages kept: " + page.keptCount + " of "
                    + page.packages.length + " · desktop: "
                    + (page.desktop === "your-kde" ? "Your KDE" : "Samurai")
                    + " · encryption: " + (page.encrypt ? "in place" : "none")
                wrapMode: Text.Wrap
            }
            RowLayout {
                WButton {
                    objectName: "saveAnswers"
                    kind: page.answersSaved === "" ? "primary" : "secondary"
                    text: "Save answers"
                    icon.name: "document-save"
                    enabled: !Backend.busy && (!page.encrypt || page.backupConfirmed)
                    onClicked: page.win.run("migrate-answers", [{
                        title: "Write " + page.answersPath, cli: page.answersArgs()
                    }])
                }
                Plain {
                    objectName: "answersState"
                    Layout.fillWidth: true
                    text: page.answersSaved !== "" ? "Saved: " + page.answersSaved
                                                   : "Not saved yet"
                    color: Washi.muted
                }
            }
        }

        // ------------------------------------------------------------ 6. ISO
        Card {
            heading: "Samurai OS image"
            visible: page.step === 6

            Plain {
                text: "Downloads the newest release from GitHub into " + page.dir + " (an "
                    + "interrupted download continues). Its signature and checksum are checked "
                    + "before it is kept."
                wrapMode: Text.Wrap
                color: Washi.muted
            }
            RowLayout {
                WButton {
                    objectName: "download"
                    kind: page.isoPath === "" ? "primary" : "secondary"
                    text: "Download and verify"
                    icon.name: "download"
                    enabled: !Backend.busy
                    onClicked: page.win.run("migrate-fetch", [{
                        title: "Download Samurai OS", capture: true,
                        cli: ["migrate", "prep", "fetch", "--dir", page.dir]
                    }])
                }
                WField {
                    objectName: "isoPath"
                    Accessible.name: "Path of a verified image"
                    Layout.fillWidth: true
                    placeholderText: "or the path of a verified .iso"
                    text: page.isoPath
                    onTextEdited: page.isoPath = text.trim()
                }
            }
            Plain {
                visible: page.isoPath.endsWith(".iso")
                text: "Image: " + page.isoPath
            }
        }

        // ------------------------------------------------------------ 7. stick
        Card {
            heading: "USB stick"
            visible: page.step === 7

            Plain {
                text: "Pick the stick. Everything on it is erased. Disks inside the computer "
                    + "are never offered."
                color: Washi.muted
            }
            Repeater {
                model: page.step === 7 ? page.disks : []
                // one block per disk, separated, so the choice is unmistakable
                WFrame {
                    id: diskCard
                    required property var modelData
                    required property int index
                    objectName: "disk:" + modelData.path
                    Layout.fillWidth: true
                    enabled: !modelData.refused
                    RowLayout {
                        anchors.fill: parent
                        spacing: Washi.s3
                        WRadio {
                            checked: page.diskIndex === diskCard.index
                            onToggled: if (checked) page.diskIndex = diskCard.index
                        }
                        Badge {
                            text: "USB"
                            kind: "info"
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            Plain {
                                font.weight: Font.DemiBold
                                text: diskCard.modelData.path + "  ·  "
                                    + page.win.humanBytes(diskCard.modelData.size)
                            }
                            Plain {
                                text: (diskCard.modelData.model || "unknown model")
                                    + (diskCard.modelData.tran ? "  ·  " + diskCard.modelData.tran : "")
                            }
                            Plain {
                                visible: !!diskCard.modelData.refused
                                color: Washi.danger
                                text: "Not usable: " + diskCard.modelData.refused
                            }
                        }
                    }
                    TapHandler {
                        onTapped: if (!diskCard.modelData.refused) page.diskIndex = diskCard.index
                    }
                }
            }
            Plain {
                visible: page.disks.length === 0
                text: "No USB stick found. Plug one in (at least 4 GB) and press Refresh."
            }
            RowLayout {
                WButton {
                    text: "Refresh"
                    icon.name: "view-refresh"
                    onClicked: page.reloadDisks()
                }
                WButton {
                    objectName: "writeStick"
                    kind: "primary"
                    readonly property var target: page.disks[page.diskIndex]
                    text: "Write the stick…"
                    icon.name: "drive-removable-media"
                    enabled: !Backend.busy && page.answersSaved !== "" && page.isoPath !== ""
                             && target !== undefined && !target.refused
                    onClicked: page.win.confirmRun("migrate-usb", {
                        title: "Erase " + target.path + "?",
                        message: "Everything on " + (target.model || target.path) + " ("
                            + page.win.humanBytes(target.size) + ") is lost. It receives the "
                            + "Samurai OS image and a SAMURAI-MIG partition with your answers.",
                        details: page.isoPath + "\n" + page.answersSaved,
                        confirmText: "Erase and write",
                        destructive: true,
                        steps: [{ title: "Write the migration stick", verb: "migrate-usb",
                                  args: [page.isoPath, page.answersSaved, target.path] }]
                    })
                    onTargetChanged: if (target) page.written = target.path
                }
            }
        }

        // ------------------------------------------------------------ 8. done
        Card {
            objectName: "done"
            heading: "The stick is ready"
            visible: page.step === 8

            Plain {
                wrapMode: Text.Wrap
                text: "1. Leave the stick in and restart the computer.\n"
                    + "2. Open the firmware boot menu (often F12, F11, F8 or Esc right after power "
                    + "on) and pick the USB stick (" + page.written + ").\n"
                    + "3. The Samurai OS live desktop starts and the installer opens in migration "
                    + "mode with your answers. It shows what is kept, renamed and formatted.\n"
                    + "4. Nothing changes until you type this computer's name ("
                    + (page.inventory ? page.inventory.host : "") + ") there. Cancel leaves the "
                    + "disks untouched."
            }
        }
    }
}
