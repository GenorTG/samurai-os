"""QObject the QML pages talk to. It holds the choices, asks the engine for validation and
the plan, and runs the root helper. No system changes happen in this process."""
from __future__ import annotations

import json
import pathlib
import time

from PySide6.QtCore import Property, QObject, QProcess, QTimer, Signal, Slot
from PySide6.QtQml import QQmlPropertyMap

from . import disks, engine, model, system
from .progress import PAUSED_LABEL, WAITING_LABEL, Progress

HELPER_COMMAND = ("sudo", "-n", "/usr/lib/samurai-installer/samurai-installer-helper")
EXIT_MARKER = "samurai-installer-helper: exit "
PREVIEW_MARKER = "SAMURAI-MIGRATE-PREVIEW "
RESCUE_TERMINAL = "/usr/lib/samurai-installer/rescue-terminal"
NETWORK_SETTINGS = ("kcmshell6", ("kcm_networkmanagement",))
POLL_ONLINE_MS, POLL_OFFLINE_MS = 5000, 2000
NETWORK_PROBLEMS = {
    "offline": "No network connection.",
    "limited": "Connected to a network, but the internet is not reachable.",
    "portal": "This network wants you to sign in first: open any web page, then check again.",
}
LOG_LINES_KEPT = 4000


class Backend(QObject):
    disksChanged = Signal()
    onlineChanged = Signal()
    checkingChanged = Signal()
    summaryChanged = Signal()
    progressChanged = Signal()
    logAppended = Signal(str)
    stateChanged = Signal()
    choicesReset = Signal()
    revisionChanged = Signal()   # any choice or secret changed: page checks re-run
    migrationChanged = Signal()

    def __init__(self, tools: engine.Tools, facts: dict | None = None,
                 helper: tuple[str, ...] = HELPER_COMMAND, parent: QObject | None = None):
        super().__init__(parent)
        self._tools = tools
        self._helper = helper
        self._facts = facts if facts is not None else gather_facts(tools)
        self._model = model.Choices()
        detected = self._facts.get("timezone", "UTC")
        if detected not in ("", "UTC"):        # a live system that knows better than the default
            self._model.timezone = detected
        self._choices = QQmlPropertyMap(self)
        self._publish()
        self._choices.valueChanged.connect(self._on_value)
        # secrets live only here, never in the property map or a file
        self._password = ["", ""]
        self._passphrase = ["", ""]
        self._summary: dict = {}
        self._plan_cache: tuple[str, dict] = ("", {})
        self._revision = 0
        self._progress = Progress()
        self._state = "idle"          # idle | running | done | failed
        self._log: list[str] = []
        self._buffer = b""
        self._exit_status: int | None = None
        self._process: QProcess | None = None
        self._checker: QProcess | None = None
        self._migration: dict = {}
        self._migration_state = ""     # "" | loading | ready | error
        self._migration_error = ""
        self._previewer: QProcess | None = None
        self.onlineChanged.connect(self._touch)
        self.disksChanged.connect(self._touch)
        self._last_output = time.monotonic()
        self._clock = QTimer(self)          # lets the page say "no output for N s"
        self._clock.setInterval(1000)
        self._clock.timeout.connect(self._tick)
        self._clock.start()
        self._refresh = QTimer(self)
        self._refresh.setInterval(POLL_ONLINE_MS if self.online else POLL_OFFLINE_MS)
        self._refresh.timeout.connect(self._poll_network)
        if facts is None:
            self._refresh.start()

    # ------------------------------------------------------------ choices
    def _publish(self) -> None:
        for key, value in self._model.as_dict().items():
            if key != "partitions":          # edited only through the disk slots
                self._choices.insert(key, value)

    def _set(self, key: str, value: object) -> None:
        """A choice changed from this side: keep the model and the pages in step."""
        setattr(self._model, key, value)
        if key != "partitions":
            self._choices.insert(key, value)

    def _on_value(self, key: str, value: object) -> None:
        if key not in model.field_names() or key == "partitions":
            return
        current = getattr(self._model, key)
        if hasattr(value, "toVariant"):          # a QJSValue array coming from QML
            value = value.toVariant()
        if isinstance(current, list):
            value = [str(v) for v in (value or [])]
        elif type(current) is int and isinstance(value, float) and value.is_integer():
            value = int(value)                # QML numbers are floating point
        elif not isinstance(value, type(current)):
            return
        setattr(self._model, key, value)
        self._touch()

    def _touch(self) -> None:
        self._revision += 1
        self.revisionChanged.emit()

    @Property(int, notify=revisionChanged)
    def revision(self) -> int:
        return self._revision

    @Property(QObject, constant=True)
    def choices(self) -> QQmlPropertyMap:
        return self._choices

    @Slot(str, str, bool)
    def toggle(self, key: str, item: str, on: bool) -> None:
        """Add or remove ``item`` in a list choice."""
        if key not in model.field_names() or not isinstance(getattr(self._model, key), list):
            return
        values = [v for v in getattr(self._model, key) if v != item]
        if on:
            values.append(item)
        setattr(self._model, key, values)
        if key == "browsers":
            chosen = self._model.effective_default_browser() or ""
            if chosen != self._model.default_browser:
                self._model.default_browser = chosen
                self._choices.insert("default_browser", chosen)
        if key == "kernels":
            ordered = self._model.ordered_kernels()
            if ordered and self._model.default_kernel not in ordered:
                self._model.default_kernel = ordered[0]
                self._choices.insert("default_kernel", ordered[0])
        self._choices.insert(key, values)
        self._touch()

    # ------------------------------------------------------------ facts
    @Property("QVariantMap", constant=True)
    def facts(self) -> dict:
        return {k: v for k, v in self._facts.items()
                if k not in ("disks", "network", "online", "probe", "probeError")}

    @Property("QVariantList", notify=disksChanged)
    def disks(self) -> list:
        return self._facts.get("disks", [])

    @Property(bool, notify=onlineChanged)
    def online(self) -> bool:
        return self.networkState == "online"

    @Property(str, notify=onlineChanged)
    def networkState(self) -> str:
        return self._facts.get("network", "offline")

    @Property("QVariantMap", constant=True)
    def options(self) -> dict:
        def rows(table: tuple) -> list:
            return [{"id": i, "name": n, "text": t} for i, n, t in table]
        return {"kernels": rows(model.KERNELS), "bootloaders": rows(model.BOOTLOADERS),
                "desktops": rows(model.DESKTOPS), "shells": rows(model.SHELLS),
                "gaming": rows(model.GAMING_ITEMS), "pythons": list(model.PYTHONS),
                "gamingGroups": [{"title": title, "ids": list(ids)}
                                 for title, ids in model.GAMING_GROUPS],
                "docker": rows(model.DOCKER_MODES), "conda": rows(model.CONDA),
                "firewalls": rows(model.FIREWALLS), "proxies": rows(model.PROXIES),
                "nvidia": rows(model.NVIDIA_MODES), "diskModes": rows(disks.MODES),
                "rootFilesystems": rows(disks.ROOT_FILESYSTEMS), "swaps": rows(disks.SWAPS),
                "actions": [{"id": i, "name": n} for i, n in disks.ACTIONS],
                "filesystems": list(disks.FILESYSTEMS), "mounts": list(disks.MOUNTS)}

    @Slot()
    def refreshDisks(self) -> None:
        if "live" not in self._facts:
            return
        self._facts["disks"] = [d.as_dict() for d in system.list_disks()]
        self._probe()
        usable = {d["path"] for d in self._facts["disks"] if not d["blocked"]}
        if self._model.disk and self._model.disk not in usable:
            self.selectDisk("")
        elif self._model.disk:
            now = self._facts["probe"].get(self._model.disk, {}).get("table", "")
            if now != self._model.table:      # edits were made against another state
                self.selectDisk(self._model.disk)
        self.disksChanged.emit()

    def _probe(self) -> None:
        try:
            self._facts["probe"] = engine.disk_probe(self._tools,
                                                     self._facts.get("inventory", ""))
            self._facts["probeError"] = ""
        except engine.EngineError as e:
            self._facts["probe"], self._facts["probeError"] = {}, str(e)
        self._plan_cache = ("", {})

    # ------------------------------------------------------------ disk layout
    @Slot(str)
    def selectDisk(self, path: str) -> None:
        """Choose the target disk. Edits belong to one state of one disk, so they reset."""
        if "probe" not in self._facts:
            self._probe()
        self._set("disk", path)
        self._set("table", self._facts["probe"].get(path, {}).get("table", ""))
        self._set("partitions", [])
        for key, value in (("shrink", ""), ("shrink_to_gib", 0), ("start_mib", 0),
                           ("size_gib", 0), ("esp", "new")):
            self._set(key, value)
        self._touch()

    @Property("QVariantMap", notify=revisionChanged)
    def disk(self) -> dict:
        """The probed state of the chosen disk."""
        return self._facts.get("probe", {}).get(self._model.disk, {})

    @Property("QVariantList", notify=revisionChanged)
    def allPartitions(self) -> list:
        """Rows of the manual editor: every partition of every usable disk, the target
        disk first, with what the user chose for it."""
        probe = self._facts.get("probe", {})
        entries = {e.get("partuuid"): e for e in self._model.partitions}
        rows = []
        for path in sorted(probe, key=lambda p: p != self._model.disk):
            info = probe[path]
            if info["blocked"] and path != self._model.disk:
                continue
            for part in info["partitions"]:
                entry = entries.get(part["partuuid"], {})
                rows.append({
                    "partuuid": part["partuuid"], "text": part["description"],
                    "onTarget": path == self._model.disk, "fstype": part["fstype"],
                    "sizeGib": entry.get("size_mib", part["size"] // 1024 ** 2) // 1024,
                    "action": entry.get("action", ""), "mount": entry.get("mount", ""),
                    "filesystem": entry.get("filesystem", ""),
                    "encrypt": entry.get("encrypt", False)})
        return rows

    @Property("QVariantList", notify=revisionChanged)
    def newPartitions(self) -> list:
        return [{"index": index, "sizeGib": e.get("size_mib", 0) // 1024,
                 "filesystem": e["filesystem"], "mount": e.get("mount", ""),
                 "encrypt": e.get("encrypt", False)}
                for index, e in enumerate(self._model.partitions) if e["action"] == "create"]

    def _entries(self, entries: list[dict]) -> None:
        self._set("partitions", entries)
        self._touch()

    @Slot(str, str)
    def setPartitionAction(self, partuuid: str, action: str) -> None:
        part = next((p for info in self._facts.get("probe", {}).values()
                     for p in info["partitions"] if p["partuuid"] == partuuid), None)
        if part is None or action not in [a for a, _ in disks.ACTIONS]:
            return
        self._entries(disks.with_action(
            self._model.partitions, partuuid, action, part["size"] // 1024 ** 2,
            self._model.filesystem, self._model.encryption))

    @Slot(str, str, "QVariant")
    def setPartitionField(self, partuuid: str, field: str, value: object) -> None:
        self._entries([disks.with_field(e, field, value, self._model.filesystem,
                                        self._model.encryption)
                       if e.get("partuuid") == partuuid else e for e in self._model.partitions])

    @Slot(int, str, str)
    def addPartition(self, size_gib: int, filesystem: str, mount: str) -> None:
        self._entries([*self._model.partitions, disks.new_entry(
            size_gib, filesystem, mount, 0, self._model.filesystem, self._model.encryption)])

    @Slot(int, str, "QVariant")
    def setNewField(self, index: int, field: str, value: object) -> None:
        entries = list(self._model.partitions)
        if 0 <= index < len(entries):
            entries[index] = disks.with_field(entries[index], field, value,
                                              self._model.filesystem, self._model.encryption)
            self._entries(entries)

    @Slot(int)
    def removeEntry(self, index: int) -> None:
        self._entries([e for i, e in enumerate(self._model.partitions) if i != index])

    @Slot()
    def resetPartitions(self) -> None:
        self._entries([])

    def _disk_plan(self) -> dict:
        """The planner's answer for the present choices (asked again only when they
        change: pages ask on every key press)."""
        if not self._model.disk:
            return {}
        text = model.to_toml(self._model)
        key = text.split("[user]")[0]          # [system], [disk] and [boot]
        if key != self._plan_cache[0]:
            try:
                result = engine.disk_preview(self._tools, text,
                                             self._facts.get("inventory", ""),
                                             self._facts.get("memory", 0))
            except engine.EngineError as e:
                result = {"error": str(e), "incomplete": ""}
            self._plan_cache = (key, result)
        return self._plan_cache[1]

    @Property("QVariantMap", notify=revisionChanged)
    def plan(self) -> dict:
        return self._disk_plan()

    @Property(str, notify=revisionChanged)
    def confirmText(self) -> str:
        """What the user agrees to on the summary page."""
        if self._model.layout == "erase" or not self._model.disk:
            return f"Erase all data on {self._model.disk or 'the disk'}"
        lost = len(self._disk_plan().get("destroys", []))
        if lost:
            return (f"Delete or format {lost} partition{'s' if lost > 1 else ''} "
                    "as listed above")
        return f"Change {self._model.disk} as listed above"

    def _poll_network(self) -> None:
        state = system.network_state()      # nmcli: milliseconds
        if state != self.networkState:
            self._facts["network"] = state
            self._refresh.setInterval(POLL_ONLINE_MS if state == "online" else POLL_OFFLINE_MS)
            self.onlineChanged.emit()

    @Property(bool, notify=checkingChanged)
    def checkingNetwork(self) -> bool:
        return self._checker is not None

    @Slot()
    def checkNetwork(self) -> None:
        """Ask the connectivity server now instead of waiting for NetworkManager's
        next periodic check (the "Check again" button)."""
        if "live" not in self._facts or self._checker is not None:
            return
        checker = QProcess(self)
        checker.finished.connect(self._checked)
        checker.errorOccurred.connect(self._checked)
        self._checker = checker
        self.checkingChanged.emit()
        checker.start(system.CONNECTIVITY_CHECK[0], system.CONNECTIVITY_CHECK[1:])

    def _checked(self, *_args: object) -> None:
        if self._checker is None:
            return
        self._checker = None
        self.checkingChanged.emit()
        self._poll_network()

    @Slot()
    def openNetworkSettings(self) -> None:
        QProcess.startDetached(NETWORK_SETTINGS[0], list(NETWORK_SETTINGS[1]))

    @Property(bool, notify=revisionChanged)
    def offlineInstall(self) -> bool:
        """True when this install resolves from the medium (offline ISO, KDE or no desktop)."""
        return self._facts.get("flavor") == "offline" and self._model.desktop in ("kde", "none")

    @Slot(result=str)
    def networkRequirement(self) -> str:
        """Why the install cannot proceed without internet ("" when it can)."""
        if self.online:
            return ""
        problem = NETWORK_PROBLEMS.get(self.networkState, NETWORK_PROBLEMS["offline"])
        if self._facts.get("flavor") != "offline":
            return f"{problem} The online edition needs internet to install."
        if self._model.desktop not in ("kde", "none"):
            return f"{problem} This desktop is downloaded during the install."
        return ""

    @Property(str, notify=revisionChanged)
    def networkProblem(self) -> str:
        return self.networkRequirement()

    @Slot(str, result=bool)
    def hasGraphicalLayout(self, keymap: str) -> bool:
        return "live" not in self._facts or system.xkb_for(keymap) is not None

    @Slot(str)
    def applyKeyboard(self, keymap: str) -> None:
        """Switch the live session to the chosen layout, so passwords typed here match
        what the new system will understand at its first boot."""
        layout = system.xkb_for(keymap)
        if layout is None or "live" not in self._facts:
            return
        xkb, variant = layout
        # --notify: KWin watches kxkbrc through KConfig and reloads on the notification
        base = ["kwriteconfig6", "--notify", "--file", "kxkbrc", "--group", "Layout", "--key"]
        system.run([*base, "LayoutList", xkb])
        system.run([*base, "VariantList", variant])
        system.run([*base, "Use", "--type", "bool", "true"])

    # ------------------------------------------------------------ secrets
    @Slot(str, str)
    def setPassword(self, password: str, repeat: str) -> None:
        self._password = [password, repeat]
        self._touch()

    @Slot(str, str)
    def setPassphrase(self, passphrase: str, repeat: str) -> None:
        self._passphrase = [passphrase, repeat]
        self._touch()

    # ------------------------------------------------------------ page checks
    @Slot(str, result=str)
    def pageError(self, page: str) -> str:
        """Why the wizard may not leave ``page`` ("" = it may). Cheap: runs on every edit."""
        c = self._model
        if page == "welcome":
            if not self._facts.get("uefi", True):
                return "This computer booted in legacy BIOS mode. Samurai OS needs UEFI."
            memory = self._facts.get("memory", 0)
            if memory and memory < system.MIN_MEMORY_MIB:
                return "At least 4 GiB of memory is needed."
            # the online edition cannot install anything without internet: stop at the
            # first page. (The offline edition depends on the desktop chosen later;
            # the banner and the Install button cover that.)
            if self._facts.get("flavor") != "offline":
                return self.networkRequirement()
        if page == "region":
            for value, known in ((c.timezone, "timezones"), (c.locale, "locales"),
                                 (c.keyboard, "keymaps")):
                if value not in self._facts.get(known, []):
                    return f"Pick a value from the list ({known[:-1]}: “{value}”)."
        if page == "disk":
            if not c.disk:
                return "Choose the disk to install on."
            plan = self._disk_plan()
            problem = plan.get("error") or plan.get("incomplete")
            if problem:
                return problem[:1].upper() + problem[1:]
            if c.encryption:
                return model.secret_error(self._passphrase[0], self._passphrase[1], "Passphrase",
                                          model.MIN_PASSPHRASE)
        if page == "user":
            return (model.username_error(c.username) or model.hostname_error(c.hostname)
                    or model.secret_error(self._password[0], self._password[1], "Password",
                                          model.MIN_PASSWORD))
        if page == "kernels":
            return model.kernel_error(c)
        return ""

    # ------------------------------------------------------------ summary and profile
    @Property("QVariantMap", notify=summaryChanged)
    def summary(self) -> dict:
        return self._summary

    @Slot()
    def buildSummary(self) -> None:
        c = self._model
        text = model.to_toml(c)
        gpus = self._facts.get("gpus", [])
        nvidia = c.nvidia == "yes" or (c.nvidia == "auto" and any(g["nvidia"] for g in gpus)
                                       and not any(g.get("legacy") for g in gpus))
        amd = any("[1002]" in g["vendor"] for g in self._facts.get("gpus", []))
        result: dict = {"error": "", "groups": [], "deferred": [], "count": 0,
                        "apps": list(c.apps), "notes": []}
        if "live" in self._facts:
            self._probe()        # a disk changed since the review shows up as an error here
        disk = next((d for d in self._facts.get("disks", []) if d["path"] == c.disk), None)
        result["disk"] = disk or {}
        result["plan"] = self._disk_plan()
        self._touch()
        try:
            result["error"] = engine.validate(self._tools, text)
            if not result["error"]:
                cuda_gpu = any(g.get("cuda") for g in gpus)
                planned = engine.plan(self._tools, text, self.offlineInstall, nvidia, amd,
                                      cuda_gpu)
                groups: dict[str, list[str]] = {}
                for package in planned["packages"]:
                    groups.setdefault(package["group"], []).append(package["name"])
                result["groups"] = [{"name": k, "packages": ", ".join(v)} for k, v in groups.items()]
                result["count"] = len(planned["packages"])
                deferred = [{"id": d["id"], "command": d["command"], "reason": d["reason"]}
                            for d in planned["deferred"]]
                result["apps"], result["notes"] = planned["apps"], planned["notes"]
                if self.offlineInstall and planned["apps"]:
                    deferred.append({"id": ", ".join(planned["apps"]),
                                     "command": "samurai apps install " + " ".join(planned["apps"]),
                                     "reason": "not on the offline medium"})
                result["deferred"] = deferred
        except engine.EngineError as e:
            result["error"] = str(e)
        self._summary = result
        self.summaryChanged.emit()

    @Property(str, constant=True)
    def defaultProfilePath(self) -> str:
        return str(pathlib.Path.home() / "install-profile.toml")

    @Slot(str, result=str)
    def saveProfile(self, path: str) -> str:
        """Save without the password hash. Returns a message for the page."""
        target = pathlib.Path(path).expanduser()
        if not target.is_absolute() or target.suffix != ".toml":
            return "Give a full path ending in .toml."
        try:
            engine.write_private(target, model.to_toml(self._model))
        except OSError as e:
            return f"Could not save: {e.strerror}"
        return f"Saved to {target} (without your password)."

    @Slot(str, result=str)
    def loadProfile(self, path: str) -> str:
        source = pathlib.Path(path.removeprefix("file://")).expanduser()
        try:
            if source.stat().st_size > 256 * 1024:
                return "That file is too large to be a profile."
            text = source.read_text(encoding="utf-8")
            reason = engine.validate(self._tools, text)
            if reason:
                return f"Not a usable profile: {reason}"
            loaded = model.from_toml(text, self._model)
            # drop what the profile's own sections already install (the planner decides)
            loaded.apps = engine.plan(self._tools, model.to_toml(loaded), False, False,
                                      False)["apps"]
            model.absorb_owned_apps(loaded, self._facts.get("apps", []))
            self._model = loaded
        except (OSError, ValueError, TypeError, engine.EngineError) as e:
            return f"Could not load: {e}"
        self._model.disk = ""     # the target disk is always confirmed on this machine
        self._model.partitions, self._model.table = [], ""
        self._plan_cache = ("", {})
        self._publish()
        self._password, self._passphrase = ["", ""], ["", ""]
        self.choicesReset.emit()
        self._touch()
        return f"Loaded {source.name}. Choose the disk and set your passwords."

    # ------------------------------------------------------------ install
    @Property(str, notify=stateChanged)
    def state(self) -> str:
        return self._state

    @Property(int, notify=progressChanged)
    def percent(self) -> int:
        return self._progress.percent

    @Property(str, notify=progressChanged)
    def stage(self) -> str:
        if self._progress.paused:
            return PAUSED_LABEL
        return WAITING_LABEL if self._progress.waiting else self._progress.label

    @Property(bool, notify=progressChanged)
    def waitingForNetwork(self) -> bool:
        return self._state == "running" and self._progress.waiting

    @Property(str, notify=progressChanged)
    def failure(self) -> str:
        return self._progress.error

    @Property(str, notify=progressChanged)
    def pauseReason(self) -> str:
        return self._progress.paused if self._state == "running" else ""

    @Slot()
    def retryDownload(self) -> None:
        self._answer("retry")

    @Slot()
    def stopInstall(self) -> None:
        """Only while paused: nothing is being written, so stopping is safe."""
        self._answer("abort")

    def _answer(self, word: str) -> None:
        if self._process is None or self._state != "running" or not self._progress.paused:
            return
        self._progress.paused = ""
        self._process.write(f"{word}\n".encode())
        self.progressChanged.emit()

    @Slot(result=str)
    def logText(self) -> str:
        return "\n".join(self._log)

    # ------------------------------------------------------------ migration (SAMURAI-MIG stick)
    @Property(bool, constant=True)
    def migrationAvailable(self) -> bool:
        return bool(self._facts.get("migration"))

    @Property("QVariantMap", notify=migrationChanged)
    def migration(self) -> dict:
        return self._migration

    @Property(str, notify=migrationChanged)
    def migrationState(self) -> str:
        return self._migration_state

    @Property(str, notify=migrationChanged)
    def migrationError(self) -> str:
        return self._migration_error

    @Slot()
    def loadMigration(self) -> None:
        """Ask the engine for the migration summary. It reads the stick and the old system
        read-only and runs the disk check; nothing is written."""
        if self._migration_state == "loading" or self._state == "running":
            return
        self._migration_state, self._migration_error = "loading", ""
        self.migrationChanged.emit()
        process = QProcess(self)
        process.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)
        process.finished.connect(lambda code, _s: self._previewed(process, code))
        process.errorOccurred.connect(
            lambda e: e == QProcess.ProcessError.FailedToStart and self._previewed(process, -1))
        self._previewer = process
        process.start(self._helper[0], list(self._helper[1:]))
        process.write(json.dumps({"migrate": "preview"}).encode() + b"\n")
        process.closeWriteChannel()

    def _previewed(self, process: QProcess, code: int) -> None:
        if self._previewer is not process:
            return
        self._previewer = None
        text = bytes(process.readAll().data()).decode("utf-8", "replace")
        found = None
        for line in text.splitlines():
            if line.startswith(PREVIEW_MARKER):
                try:
                    found = json.loads(line.removeprefix(PREVIEW_MARKER))
                except ValueError:
                    found = None
        if code == 0 and isinstance(found, dict):
            self._migration, self._migration_state = found, "ready"
        else:
            reasons = [l.removeprefix("FATAL: ") for l in text.splitlines()
                       if l.startswith(("FATAL", "ERROR", "error:"))]
            why = [l.removeprefix("VALIDATION ERROR: ") for l in text.splitlines()
                   if l.startswith("VALIDATION ERROR")]
            self._migration_state = "error"
            self._migration_error = (reasons[-1] if reasons else
                                     f"The migration summary could not be read (exit {code}).")
            if why:
                # the validator's own reason, not only "profile validation failed"
                self._migration_error += ": " + why[-1]
        process.deleteLater()
        self.migrationChanged.emit()

    @Slot(str, result=str)
    def migrationNameError(self, typed: str) -> str:
        host = str(self._migration.get("host", ""))
        if not host:
            return "The summary is not loaded."
        return "" if typed == host else f"Type {host} exactly to continue."

    @Slot(str)
    @Slot(str, bool)
    def startMigration(self, typed: str, remove_old_swap: bool = False) -> None:
        if self._state in ("running", "done") or self._migration_state != "ready":
            return
        if problem := self.migrationNameError(typed):
            self._fail(problem)
            return
        request = {"migrate": "run", "host": typed}
        if remove_old_swap:
            request["remove_old_swap"] = True
        self._launch(json.dumps(request).encode())

    @Slot()
    def startInstall(self) -> None:
        if self._state in ("running", "done"):
            return
        if "live" in self._facts:      # the network may have dropped since the last poll
            system.run(system.CONNECTIVITY_CHECK)
            self._poll_network()
        for page in ("welcome", "region", "disk", "user", "kernels"):
            problem = self.pageError(page)
            if problem:
                self._fail(problem)
                return
        if problem := self.networkRequirement():
            self._fail(problem)
            return
        try:
            password_hash = engine.hash_password(self._tools, self._password[0])
        except engine.EngineError as e:
            self._fail(str(e))
            return
        request = json.dumps({
            "profile": model.to_toml(self._model, password_hash),
            "passphrase": self._passphrase[0] if self._model.encryption else "",
        }).encode()
        self._launch(request)

    def _launch(self, request: bytes) -> None:
        """Start the root helper with one request line; its output drives the progress."""
        self._progress, self._log, self._buffer, self._exit_status = Progress(), [], b"", None
        process = QProcess(self)
        process.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)
        process.readyReadStandardOutput.connect(self._read)
        process.finished.connect(self._finished)
        process.errorOccurred.connect(self._error)
        self._process = process
        self._last_output = time.monotonic()
        self._set_state("running")
        self.progressChanged.emit()
        process.start(self._helper[0], list(self._helper[1:]))
        # the channel stays open: later lines answer a paused download
        process.write(request + b"\n")

    def _set_state(self, state: str) -> None:
        self._state = state
        self.stateChanged.emit()

    def _fail(self, message: str) -> None:
        self._progress.error = message
        self._append(f"FATAL: {message}")
        self.progressChanged.emit()
        self._set_state("failed")

    def _append(self, line: str) -> None:
        self._log.append(line)
        del self._log[:-LOG_LINES_KEPT]
        self.logAppended.emit(line)

    @Property(str, notify=progressChanged)
    def detail(self) -> str:
        return self._progress.detail

    @Property(str, notify=progressChanged)
    def counters(self) -> str:
        return self._progress.counters

    @Property(int, notify=progressChanged)
    def idleSeconds(self) -> int:
        """Seconds since the installer last printed anything (0 unless it is running)."""
        if self._state != "running":
            return 0
        return int(time.monotonic() - self._last_output)

    def _tick(self) -> None:
        if self._state == "running":
            self.progressChanged.emit()

    def _read(self) -> None:
        assert self._process is not None
        *lines, self._buffer = (self._buffer +
                                bytes(self._process.readAllStandardOutput().data())).split(b"\n")
        changed = False
        for raw in lines:
            line = raw.decode("utf-8", "replace").rstrip("\r")
            if line.startswith(EXIT_MARKER):
                status = line.removeprefix(EXIT_MARKER).strip()
                self._exit_status = int(status) if status.isdigit() else 1
                continue
            matched = self._progress.feed(line)
            changed = matched or changed
            if line.strip():
                self._last_output = time.monotonic()
                if not matched:
                    changed = self._progress.note(line) or changed
            self._append(line)
        if changed:
            self.progressChanged.emit()

    def _error(self, error: QProcess.ProcessError) -> None:
        if error == QProcess.ProcessError.FailedToStart:
            self._fail("Could not start the installer helper.")

    def _finished(self, code: int, _status: QProcess.ExitStatus) -> None:
        self._read()
        success = code == 0 and self._exit_status == 0
        if success:
            self._progress.percent, self._progress.label = 100, "Installation complete"
            self._password, self._passphrase = ["", ""], ["", ""]
        elif not self._progress.error:
            self._progress.error = f"The installer stopped (exit {self._exit_status or code})."
        self.progressChanged.emit()
        self._set_state("done" if success else "failed")

    @Slot(result=str)
    def saveLog(self) -> str:
        target = pathlib.Path.home() / "Desktop" / "samurai-install.log"
        try:
            target.parent.mkdir(exist_ok=True)
            engine.write_private(target, self.logText() + "\n")
        except OSError as e:
            return f"Could not save the log: {e.strerror}"
        return f"Log saved to {target}"

    @Slot()
    def openTerminal(self) -> None:
        QProcess.startDetached("konsole", ["-e", RESCUE_TERMINAL])

    @Slot()
    def reboot(self) -> None:
        QProcess.startDetached("systemctl", ["reboot"])


def gather_facts(tools: engine.Tools) -> dict:
    try:
        apps, catalog_error = engine.catalog(tools), ""
    except engine.EngineError as e:
        apps, catalog_error = [], str(e)
    try:
        probe, probe_error = engine.disk_probe(tools), ""
    except engine.EngineError as e:
        probe, probe_error = {}, str(e)
    return {
        "live": True,
        "flavor": system.iso_flavor(),
        "uefi": system.uefi(),
        "memory": system.memory_mib(),
        "network": system.network_state(),
        "disks": [d.as_dict() for d in system.list_disks()],
        "probe": probe,
        "probeError": probe_error,
        "gpus": system.list_gpus(),
        "migration": system.migration_stick(),
        "timezones": system.timezones(),
        "timezone": system.current_timezone(),
        "locales": system.locales(),
        "keymaps": system.keymaps(),
        "apps": apps,
        "catalogError": catalog_error,
        "offlineBrowsers": ["firefox"],
    }
