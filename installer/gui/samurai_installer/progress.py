"""Install progress from the engine's own log lines.

Each stage is recognised by a message samurai-install or samurai-postinstall prints
(tests/unit/test_gui_progress.py fails when a marker disappears from those scripts)."""
from __future__ import annotations

import re
from dataclasses import dataclass


@dataclass(frozen=True)
class Stage:
    marker: str       # substring of a log line
    label: str
    percent: int      # progress once this stage has started


STAGES: tuple[Stage, ...] = (
    Stage("samurai-install starting", "Checking the profile and the disk", 1),
    Stage("partitioning ", "Partitioning the disk", 3),
    Stage("creating file systems", "Creating the file systems", 6),
    Stage("installing base system", "Installing the base system", 9),
    Stage("fstab written", "Writing the file system table", 38),
    Stage("running samurai-postinstall", "Configuring the new system", 40),
    Stage("identity: ", "Setting language, time zone and name", 42),
    Stage("repos: enabling [samurai]", "Setting up package repositories", 45),
    Stage("packages: ", "Installing the desktop and your software", 50),
    Stage(": downloading the official release", "Downloading software from its publishers", 70),
    Stage("desktop: ", "Setting up the desktop", 80),
    Stage("mkinitcpio for ", "Building the boot images", 84),
    Stage("kernel cmdline: ", "Installing the bootloader", 90),
    Stage("snapshots: snapper root config", "Setting up snapshots", 94),
    Stage("samurai-postinstall complete", "Finishing the configuration", 96),
    Stage("snapshots: creating install-complete", "Taking the first snapshot", 97),
    Stage("install complete; unmounting", "Unmounting the new system", 99),
)
FAILURE_MARKERS = ("FATAL: ",)
# samurai-fetch's lines while the network is gone (installer/samurai-fetch)
OFFLINE_MARKER = "samurai-fetch: waiting for network"
ONLINE_MARKERS = ("samurai-fetch: network is back", "samurai-fetch: giving up")
WAITING_LABEL = "Waiting for the network (check the cable or Wi-Fi)"
# a download that will not go through: the engine waits for the user's answer
PAUSE_MARKER = "samurai-fetch: paused: "
RESUME_MARKERS = ("samurai-fetch: continuing", "samurai-fetch: aborting")
PAUSED_LABEL = "Paused: the download failed"

# pacman prints these whether or not it has a terminal (checked against pacman 7 output)
UNITS = {"B": 1, "KiB": 1024, "MiB": 1024 ** 2, "GiB": 1024 ** 3, "TiB": 1024 ** 4}
SIZE = r"([\d.,]+)\s(B|KiB|MiB|GiB|TiB)"
TOTAL_DOWNLOAD = re.compile(r"Total Download Size:\s+" + SIZE)
PACKAGES_HEADER = re.compile(r"^Packages \((\d+)\)")
# a finished download: "name-1.0-1-x86_64.pkg.tar.zst  9.1 MiB  25.0 MiB/s 00:00 [####] 100%"
DOWNLOADED = re.compile(r"^\s*(\S+\.pkg\.tar\.\S+)\s+" + SIZE + r"\s+[\d.,]+\s\S+/s\s+[\d:]+")
DOWNLOADING = re.compile(r"^downloading (\S+?)\.\.\.$")
INSTALLING = re.compile(r"^\((\d+)/(\d+)\) (installing|upgrading|reinstalling|checking|loading|retrieving)\s*(.*?)\.*$")
STAMP = re.compile(r"^\d{4}-\d\d-\d\dT\S+\s")
DOWNLOAD_SHARE = 0.5      # of a stage's span, when a stage downloads before it installs


def _bytes(number: str, unit: str) -> float:
    try:
        return float(number.replace(",", ".")) * UNITS[unit]
    except ValueError:
        return 0.0


def human(size: float) -> str:
    for unit in ("B", "KiB", "MiB", "GiB"):
        if size < 1024 or unit == "GiB":
            return f"{size:.0f} {unit}" if unit in ("B", "KiB") else f"{size:.1f} {unit}"
        size /= 1024
    return ""


@dataclass
class Progress:
    percent: int = 0
    label: str = "Starting"
    error: str = ""
    detail: str = ""          # what is happening right now, in words
    counters: str = ""        # "Downloaded 34 of 412 packages · 410 MiB of 1.9 GiB"
    waiting: bool = False      # a download waits for the network to return
    paused: str = ""           # why the engine waits for "retry" or "stop" ("" = it does not)
    _index: int = -1
    _total_bytes: float = 0.0
    _done_bytes: float = 0.0
    _files: int = 0
    _packages: int = 0
    _step: int = 0
    _steps: int = 0

    def _enter_stage(self, index: int) -> None:
        stage = STAGES[index]
        self._index, self.percent, self.label = index, stage.percent, stage.label
        self.detail = self.counters = ""
        self._total_bytes = self._done_bytes = 0.0
        self._files = self._packages = self._step = self._steps = 0

    def _interpolate(self) -> None:
        """Move the bar inside the current stage from what pacman reports."""
        if self._index < 0:
            return
        start = STAGES[self._index].percent
        end = STAGES[self._index + 1].percent if self._index + 1 < len(STAGES) else 100
        downloading = self._total_bytes > 0
        got = min(1.0, self._done_bytes / self._total_bytes) if downloading else 0.0
        installed = self._step / self._steps if self._steps else 0.0
        fraction = DOWNLOAD_SHARE * got + (1 - DOWNLOAD_SHARE) * installed if downloading else installed
        self.percent = max(self.percent, start + int((end - start) * 0.95 * fraction))

    def _pacman(self, line: str) -> bool:
        """Download and install progress from pacman's own lines; True when it changed."""
        text = line.strip()
        if match := TOTAL_DOWNLOAD.search(text):
            self._total_bytes = _bytes(*match.groups())
            self.detail = "Downloading packages"
        elif match := PACKAGES_HEADER.match(text):
            self._packages = int(match.group(1))
        elif match := DOWNLOADED.match(line):
            self._files += 1
            self._done_bytes += _bytes(*match.groups()[1:3])
            self.detail = f"Downloaded {match.group(1).rsplit('-', 3)[0]}"
        elif match := DOWNLOADING.match(text):
            self.detail = f"Downloading {match.group(1).rsplit('-', 3)[0]}"
        elif match := INSTALLING.match(text):
            self._step, self._steps = int(match.group(1)), int(match.group(2))
            self.detail = f"{match.group(3).capitalize()} {match.group(4)}".strip()
            if self._steps and match.group(3) == "installing":
                self.counters = f"Installed {self._step} of {self._steps} packages"
        else:
            return False
        if self._total_bytes and self._step == 0:
            wanted = self._packages or self._files
            self.counters = (f"Downloaded {self._files} of {wanted} packages  ·  " if wanted else "Downloaded  ")
            self.counters += f"{human(self._done_bytes)} of {human(self._total_bytes)}"
        self._interpolate()
        return True

    def feed(self, line: str) -> bool:
        """Update from one log line; True when something visible changed."""
        for marker in FAILURE_MARKERS:
            if marker in line and not self.error:
                self.error = line.split(marker, 1)[1].strip()
                self.waiting, self.paused = False, ""
                return True
        if PAUSE_MARKER in line:
            self.paused = line.split(PAUSE_MARKER, 1)[1].strip()
            self.waiting = False
            return True
        if any(marker in line for marker in RESUME_MARKERS):
            changed, self.paused = bool(self.paused), ""
            return changed
        if OFFLINE_MARKER in line or any(marker in line for marker in ONLINE_MARKERS):
            waiting = OFFLINE_MARKER in line
            changed, self.waiting = waiting != self.waiting, waiting
            return changed
        for index in range(self._index + 1, len(STAGES)):
            stage = STAGES[index]
            if stage.marker in line:
                self._enter_stage(index)
                return True
        return self._pacman(line)

    def note(self, line: str) -> bool:
        """Show any other log line as the current activity (without its time stamp)."""
        text = STAMP.sub("", line).strip()
        if not text or text == self.detail or len(text) > 200:
            return False
        self.detail = text
        return True
