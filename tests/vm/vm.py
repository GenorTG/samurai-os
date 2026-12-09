"""QEMU VM orchestration for the Samurai OS test harness (spec 11).

Boots QEMU directly (no libvirt): q35, OVMF, virtio disk/net, serial chardev on a
unix socket (logged + scriptable), QMP for power control, guest-agent via
virtio-serial (no guest network port). Everything is reproducible from one host.
"""
from __future__ import annotations

import json
import os
import pathlib
import re
import socket
import subprocess
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
WORK = REPO / ".vm"
RUN_ID = os.environ.get("SAMURAI_VM_RUN_ID", "").strip()


def _artifact_name(name: str) -> str:
    """Keep outputs from a named validation run separate from prior evidence."""
    return f"{RUN_ID}-{name}" if RUN_ID else name

# Serial streams are full of ANSI/OSC noise (zsh colours split words like
# 'root@samurai', boot menu box art). Matching happens on the cleaned text;
# the raw stream stays on disk in the serial log for forensics.
# Covers: CSI sequences, OSC strings, two-char charset designations (ESC ( B —
# that one sits between 'root' and '@samurai' in the live prompt!), and other
# two-character escape forms.
ANSI_RE = re.compile(
    "\x1b(?:"
    r"\[[0-9;?=!/<>*\"']*[ -/]*[@-~]"
    r"|\][^\x07\x1b]*(?:\x07|\x1b\\)"
    r"|[()][0-9A-Za-z]"
    r"|[@-Z\\-_]"
    ")"
)
OVMF_CODE_CANDIDATES = [
    "/usr/share/OVMF/OVMF_CODE_4M.fd",
    "/usr/share/OVMF/OVMF_CODE.fd",
    "/usr/share/ovmf/OVMF_CODE.fd",
]


SECBOOT_CODE = "/usr/share/OVMF/OVMF_CODE_4M.secboot.fd"
SECBOOT_EMPTY_VARS = "/usr/share/OVMF/OVMF_VARS_4M.fd"


def _find_ovmf() -> tuple[str, str]:
    for code in OVMF_CODE_CANDIDATES:
        if os.path.exists(code):
            return code, code.replace("OVMF_CODE", "OVMF_VARS")
    raise RuntimeError("no OVMF firmware found")


class VM:
    def __init__(self, name: str, iso: str | None = None, disk: str | None = None,
                 disk_size: str = "40G", ram: str = "4096", smp: str = "4",
                 pointer: bool = False, graphical: bool = False, tpm: bool = False,
                 display: tuple[int, int] = (1280, 800), secure_vars: str | None = None,
                 bios: bool = False):
        name = _artifact_name(name)
        self.name = name
        WORK.mkdir(parents=True, exist_ok=True)
        self.iso = iso
        self.disk_path = disk or str(WORK / f"{name}.qcow2")
        self.fresh = True
        # tests need a fresh disk every run: a reused qcow2 would boot the
        # PREVIOUS test's installed system (same bug class as stale build
        # work dirs / stale repo dbs)
        if disk is None and os.path.exists(self.disk_path):
            os.unlink(self.disk_path)
        self.ram, self.smp = ram, smp
        self.pointer = pointer  # absolute USB tablet, for scenarios that click in the GUI
        self.graphical = graphical   # KMS-capable display + absolute pointer for GUI tests
        self.bios = bios             # legacy BIOS firmware (SeaBIOS) instead of UEFI
        self.display = display             # preferred guest resolution for graphical runs
        self.extra_args: list[str] = []   # further QEMU arguments (e.g. a hot-added device)
        # firmware boot order of the main disk; needed once another device has a bootindex
        # (OVMF then connects only the listed devices: the disk vanished, UEFI shell)
        self.disk_bootindex: int | None = None
        # keep the firmware variables of the last start (boot entries, HibernateLocation)
        self.keep_vars = False
        # Secure Boot firmware (SMM) with a variable store that persists across VM objects:
        # created empty (setup mode) when the file does not exist yet
        self.secure_vars = secure_vars
        # an emulated TPM 2.0 whose state survives restarts until the test deletes it
        self.tpm_state = WORK / f"{name}-tpm" if tpm else None
        self.tpm_sock = str(WORK / f"{name}-tpm.sock")
        self._swtpm: subprocess.Popen | None = None
        self.code, self.vars = _find_ovmf()
        self.vars_rw = str(WORK / f"{name}-VARS.fd")
        self.serial_sock = str(WORK / f"{name}-serial.sock")
        self.qmp_sock = str(WORK / f"{name}-qmp.sock")
        self.qga_sock = str(WORK / f"{name}-qga.sock")
        self.serial_log = str(WORK / f"{name}-serial.log")
        self.proc: subprocess.Popen | None = None
        self._serial: socket.socket | None = None
        self._serial_buf = b""
        self._seen_serial = 0

        if not disk and not os.path.exists(self.disk_path):
            subprocess.run(["qemu-img", "create", "-f", "qcow2", self.disk_path, disk_size], check=True)
        if os.path.exists(self.serial_log):
            os.unlink(self.serial_log)
        for s in (self.serial_sock, self.qmp_sock, self.qga_sock):
            if os.path.exists(s):
                os.unlink(s)

    def start(self) -> None:
        code, vars_rw, machine = self.code, self.vars_rw, "q35,accel=kvm"
        if self.secure_vars is None:
            if not (self.keep_vars and os.path.exists(vars_rw)):
                subprocess.run(["cp", self.vars, vars_rw], check=True)
        else:
            code, vars_rw = SECBOOT_CODE, self.secure_vars
            machine += ",smm=on"
            if not os.path.exists(vars_rw):
                subprocess.run(["cp", SECBOOT_EMPTY_VARS, vars_rw], check=True)
        firmware = [] if self.bios else [
            "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={code}",
            "-drive", f"if=pflash,format=raw,unit=1,file={vars_rw}"]
        cmd = [
            "qemu-system-x86_64", "-machine", machine, "-cpu", "host",
            "-m", self.ram, "-smp", self.smp,
            *firmware,
            *self._disk_args(),
            "-nic", "user,model=virtio-net-pci,id=net0",
            "-display", "none",
            "-serial", f"unix:{self.serial_sock},server=on,wait=off",
            "-qmp", f"unix:{self.qmp_sock},server=on,wait=off",
            "-chardev", f"socket,path={self.qga_sock},server=on,wait=off,id=qga0",
            "-device", "virtio-serial",
            "-device", "virtserialport,chardev=qga0,name=org.qemu.guest_agent.0",
            "-monitor", "none",
        ]
        if self.secure_vars is not None:
            # only SMM may write the flash that holds the keys
            cmd += ["-global", "driver=cfi.pflash01,property=secure,value=on"]
        if self.pointer and not self.graphical:
            cmd += ["-device", "qemu-xhci", "-device", "usb-tablet"]
        if self.iso:
            cmd += ["-drive", f"file={self.iso},media=cdrom,read-only=on"]
        if self.graphical:
            cmd += ["-vga", "none", "-device", f"virtio-vga,xres={self.display[0]},yres={self.display[1]}",
                    "-device", "qemu-xhci", "-device", "usb-tablet",
                    # a restart asked for inside the guest pauses the VM, so the test
                    # can eject the medium before the firmware looks at it again
                    "-action", "reboot=shutdown,shutdown=pause"]
        cmd += self.extra_args
        if self.tpm_state is not None:
            self._start_swtpm()
            cmd += ["-chardev", f"socket,id=chrtpm,path={self.tpm_sock}",
                    "-tpmdev", "emulator,id=tpm0,chardev=chrtpm", "-device", "tpm-tis,tpmdev=tpm0"]
        # pylint: disable=consider-using-with
        self.proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)

    def _disk_args(self) -> list[str]:
        if self.disk_bootindex is None:
            return ["-drive", f"file={self.disk_path},if=virtio,format=qcow2"]
        return ["-drive", f"file={self.disk_path},if=none,id=disk0,format=qcow2",
                "-device", f"virtio-blk-pci,drive=disk0,bootindex={self.disk_bootindex}"]

    def _start_swtpm(self) -> None:
        self.tpm_state.mkdir(parents=True, exist_ok=True)
        pathlib.Path(self.tpm_sock).unlink(missing_ok=True)
        # pylint: disable=consider-using-with
        self._swtpm = subprocess.Popen(
            ["swtpm", "socket", "--tpm2", "--tpmstate", f"dir={self.tpm_state}",
             "--ctrl", f"type=unixio,path={self.tpm_sock}", "--terminate"],
            stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
        deadline = time.time() + 20
        while not os.path.exists(self.tpm_sock):
            if time.time() > deadline or self._swtpm.poll() is not None:
                raise RuntimeError("swtpm did not start")
            time.sleep(0.1)

    def wait_socket(self, path: str, timeout: float = 60.0) -> None:
        deadline = time.time() + timeout
        while time.time() < deadline:
            if os.path.exists(path):
                try:
                    with socket.socket(socket.AF_UNIX) as probe:
                        probe.connect(path)
                    return
                except (ConnectionRefusedError, FileNotFoundError, BlockingIOError):
                    pass
            time.sleep(0.3)
        raise TimeoutError(f"socket never appeared: {path}")

    # --- serial ---
    def serial_connect(self) -> None:
        self.wait_socket(self.serial_sock)
        self._serial = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self._serial.settimeout(0.5)
        self._serial.connect(self.serial_sock)

    def serial_read(self, max_wait: float = 1.0) -> str:
        if self._serial is None:
            self.serial_connect()
        got = b""
        deadline = time.time() + max_wait
        while time.time() < deadline:
            try:
                data = self._serial.recv(65536)  # type: ignore[union-attr]
                if data:
                    got += data
            except socket.timeout:
                break
        if got:
            with open(self.serial_log, "ab") as f:
                f.write(got)
        return ANSI_RE.sub("", got.decode("utf-8", "replace"))

    def wait_for(self, pattern: str, timeout: float = 120.0) -> str:
        """Read the serial stream until `pattern` appears; returns the full new text."""
        deadline = time.time() + timeout
        acc = ""
        while time.time() < deadline:
            acc += self.serial_read(max_wait=1.5)
            if pattern in acc:
                return acc
            errors = ("FATAL", "ERROR: Failed to install packages to new root", "error: target not found:")
            if any(error in acc for error in errors):
                raise RuntimeError(f"serial install error while waiting for {pattern!r}:\n{acc[-800:]}")
        raise TimeoutError(f"serial never showed {pattern!r}; last:\n{acc[-800:]}")

    def wait_for_any(self, patterns: list[str], timeout: float = 120.0,
                     required: bool = True) -> tuple[str, str] | tuple[None, str]:
        """Wait until any pattern appears; returns (matched_pattern, acc).

        required=False returns (None, acc) on timeout instead of raising —
        used for short opportunistic waits (e.g. autologin may beat us).
        """
        deadline = time.time() + timeout
        acc = ""
        while time.time() < deadline:
            acc += self.serial_read(max_wait=1.5)
            for p in patterns:
                if p in acc:
                    return p, acc
            if "FATAL" in acc:
                raise RuntimeError(f"serial FATAL while waiting for {patterns}:\n{acc[-800:]}")
        if required:
            raise TimeoutError(f"serial never showed any of {patterns}; last:\n{acc[-800:]}")
        return None, acc

    def send(self, text: str) -> None:
        if self._serial is None:
            self.serial_connect()
        self._serial.sendall(text.encode())  # type: ignore[union-attr]

    def login_root(self, timeout: float = 300.0) -> None:
        """Get a root shell on the serial console, autologin-aware.

        The live ISO autologins instantly (serial-getty drop-in): the getty
        prompt prints a beat before the autologin completes, so sending
        'root' blindly would just be an unknown command in the shell. Wait
        briefly for autologin; only if it does not happen, log in by hand.
        """
        matched, _ = self.wait_for_any(["root@samurai", " login:"], timeout=timeout)
        if matched != "root@samurai":
            # autologin may still land on its own (spawn under boot load is
            # slow); give it a real chance before logging in by hand
            m, _ = self.wait_for_any(["root@samurai"], timeout=15, required=False)
            if m is None:
                self.send("root\n")
                self.wait_for("root@samurai", timeout=120)

    def serial_cmd(self, cmd: str, expect: str, timeout: float = 180.0) -> str:
        # Prompt-race guard: a send during prompt rendering gets swallowed.
        # Nudge the shell with a bare newline, let it settle, discard noise,
        # then send the real command.
        self.send("\n")
        time.sleep(1.0)
        self.serial_read(max_wait=1.0)
        self.send(cmd + "\n")
        return self.wait_for(expect, timeout=timeout)

    def screendump(self, name: str, shots_dir: str | None = None) -> str:
        """Capture the VGA console as PNG (host-side QMP screendump + convert).

        Note: captures tty1; the serial wizard UI itself lives in the serial
        log. Returns the PNG path.
        """
        import subprocess
        name = _artifact_name(name)
        ppm = str(WORK / f"{name}.ppm")
        self.qmp_command("screendump", filename=ppm)
        target_dir = shots_dir or str(pathlib.Path.home() / ".openclaw/workspace/samurai-shots")
        pathlib.Path(target_dir).mkdir(parents=True, exist_ok=True)
        png = str(pathlib.Path(target_dir) / f"{name}.png")
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", ppm, png],
            check=True, timeout=30,
        )
        return png

    # --- guest agent ---
    def qga(self, timeout: float = 120.0):
        from qga import GuestAgent  # noqa: local import for sys.path simplicity
        self.wait_socket(self.qga_sock, timeout=60)
        # the chardev takes one client: while QEMU is still dropping the previous one a
        # connect fails with EAGAIN
        for _ in range(40):
            try:
                return GuestAgent(self.qga_sock, timeout=timeout)
            except BlockingIOError:
                time.sleep(0.25)
        return GuestAgent(self.qga_sock, timeout=timeout)

    def ensure_qga(self) -> "GuestAgent":
        """Start the agent in the guest if the socket isn't live yet."""
        try:
            return self.qga(timeout=10)
        except Exception:
            # via serial: log in if needed, start the agent, reconnect
            self.login_root(timeout=240)
            self.send("systemctl start qemu-guest-agent.service\n")
            time.sleep(2)
            return self.qga()

    # --- network ---
    def network(self, up: bool) -> None:
        """Plug in or pull the network cable (the guest sees the carrier change)."""
        reply = self.qmp_command("set_link", name="net0", up=up)
        if "error" in reply:
            raise RuntimeError(f"set_link failed: {reply['error']}")

    # --- power ---
    @staticmethod
    def _qmp_reply(stream) -> dict:
        """The reply to the last command. Asynchronous events can arrive first;
        taking one for the reply and disconnecting makes QEMU drop the queued
        command (a post-install system_reset got lost this way, 2026-11-26)."""
        while True:
            line = stream.readline()
            if not line:
                raise ConnectionError("QMP socket closed before the reply")
            message = json.loads(line)
            if "return" in message or "error" in message:
                return message

    def _qmp_call(self, cmd: str, args: dict | None = None) -> dict:
        self.wait_socket(self.qmp_sock)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(30)
            s.connect(self.qmp_sock)
            with s.makefile("rw") as stream:
                stream.readline()  # greeting
                stream.write('{"execute": "qmp_capabilities"}\n')
                stream.flush()
                self._qmp_reply(stream)
                request: dict = {"execute": cmd}
                if args:
                    request["arguments"] = args
                stream.write(json.dumps(request) + "\n")
                stream.flush()
                return self._qmp_reply(stream)

    def qmp_command(self, cmd: str, **args) -> dict:
        return self._qmp_call(cmd, args)

    def qmp_query_block(self) -> list:
        return self._qmp_call("query-block").get("return", [])

    def wait_guest_restart(self, timeout: float = 180.0) -> None:
        """Graphical VMs: wait until the guest itself asked to restart or power off."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            # drain the console: with nobody reading it the guest's PID 1 blocks on the
            # serial tty in the middle of shutting down
            self.serial_read(max_wait=1.0)
            status = self._qmp_call("query-status").get("return", {}).get("status")
            if status == "shutdown":
                return
            time.sleep(1)
        raise TimeoutError("the guest never restarted")

    def resume_after_restart(self) -> None:
        """Reset and run a VM paused by its own restart request."""
        # back to normal actions first: "reboot=shutdown" also turns our reset into a stop
        reply = self.qmp_command("set-action", reboot="reset", shutdown="poweroff")
        if "error" in reply:
            raise RuntimeError(f"set-action failed: {reply['error']}")
        self.reboot()
        # the reset is processed after the command returns; until then QEMU refuses cont
        for _ in range(40):
            time.sleep(0.5)
            reply = self.qmp_command("cont")
            if "error" not in reply:
                return
        raise RuntimeError(f"cont failed: {reply['error']}")

    # --- keyboard and pointer (graphical tests) ---
    def key(self, *qcodes: str) -> None:
        """Press the given keys together (QEMU qcodes), then release them."""
        keys = [{"type": "qcode", "data": code} for code in qcodes]
        reply = self.qmp_command("send-key", keys=keys, **{"hold-time": 40})
        if "error" in reply:
            raise RuntimeError(f"send-key {qcodes} failed: {reply['error']}")
        time.sleep(0.12)

    def type_text(self, text: str) -> None:
        """Type printable ASCII (letters, digits, a little punctuation) on a US keyboard."""
        plain = {" ": "spc", "-": "minus", ".": "dot", "/": "slash", "=": "equal", ",": "comma"}
        for char in text:
            if char.isascii() and (char.islower() or char.isdigit()):
                self.key(char)
            elif char.isascii() and char.isupper():
                self.key("shift", char.lower())
            elif char in plain:
                self.key(plain[char])
            elif char == "_":            # x86_64 in ISO file names
                self.key("shift", "minus")
            else:
                raise ValueError(f"type_text cannot type {char!r}")

    def _input(self, *events: dict) -> None:
        reply = self.qmp_command("input-send-event", events=list(events))
        if "error" in reply:
            raise RuntimeError(f"input-send-event failed: {reply['error']}")

    def move(self, x: int, y: int, width: int = 1280, height: int = 800) -> None:
        """Put the absolute pointer on screen pixel (x, y)."""
        self._input({"type": "abs", "data": {"axis": "x", "value": x * 32767 // width}},
                    {"type": "abs", "data": {"axis": "y", "value": y * 32767 // height}})
        time.sleep(0.2)

    def click(self, x: int, y: int, width: int = 1280, height: int = 800,
              double: bool = False) -> None:
        """Left click at screen pixel (x, y) through the absolute pointer."""
        self.move(x, y, width, height)
        for _ in range(2 if double else 1):
            for down in (True, False):
                self._input({"type": "btn", "data": {"down": down, "button": "left"}})
                time.sleep(0.07)

    def eject_iso(self) -> None:
        """Remove the attached ISO so the reboot lands on the installed disk
        (OVMF prefers the CD when both are present)."""
        for b in self.qmp_query_block():
            if b.get("removable") and b.get("inserted"):
                device = b["device"]
                self.qmp_command("eject", device=device, force=True)
                return

    def set_link(self, up: bool) -> None:
        """Pull or plug the guest's network cable."""
        reply = self.qmp_command("set_link", name="net0", up=up)
        if "error" in reply:
            raise RuntimeError(f"set_link failed: {reply['error']}")

    def reboot(self) -> None:
        reply = self.qmp_command("system_reset")
        if "error" in reply:
            raise RuntimeError(f"system_reset failed: {reply['error']}")

    def stop(self) -> None:
        if self.proc:
            # Graceful first: ACPI powerdown lets the guest unmount + flush.
            # An abrupt QMP quit killed the guest mid-write-lifecycle and left
            # the ESP's vfat dirty/inconsistent (a broken cluster chain on the
            # regen's initramfs, a stale dirty flag, a wrong free-cluster
            # summary) — the flake behind the rollback regen's "missing"
            # initramfs and the verify boot's panic (2026-11-20). Panicked or
            # hung guests ignore ACPI and fall through to quit after the wait.
            try:
                self.qmp_command("system_powerdown")
            except Exception:
                pass
            try:
                self.proc.wait(timeout=25)
            except subprocess.TimeoutExpired:
                try:
                    self.qmp_command("quit")
                except Exception:
                    self.proc.terminate()
                try:
                    self.proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
            self.proc = None
        if self._swtpm:
            self._swtpm.terminate()
            try:
                self._swtpm.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self._swtpm.kill()
            self._swtpm = None
