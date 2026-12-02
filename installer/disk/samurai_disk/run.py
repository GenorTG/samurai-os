"""Fixed-argv command execution for the root engine: no shell, secrets on stdin only."""
from __future__ import annotations

import contextlib
import pathlib
import subprocess
import tempfile
from typing import Callable, Iterator


class CommandError(RuntimeError):
    def __init__(self, argv: list[str], code: int, output: str):
        super().__init__(f"{argv[0]} failed (exit {code}): {output.strip()[-800:]}")
        self.code = code
        self.output = output


class Runner:
    def __init__(self, log: Callable[[str], None] = lambda _line: None):
        self.log = log

    def run(self, argv: list[str], stdin: bytes | None = None,
            ok: tuple[int, ...] = (0,)) -> str:
        """Output (stdout and stderr) of ``argv``; :class:`CommandError` on another exit code.
        ``stdin`` is never logged."""
        self.log("run: " + " ".join(argv))
        try:
            done = subprocess.run(argv, input=stdin if stdin is not None else b"",
                                  capture_output=True, check=False)
        except OSError as e:
            raise CommandError(argv, 127, str(e)) from e
        output = (done.stdout + done.stderr).decode("utf-8", "replace")
        if done.returncode not in ok:
            raise CommandError(argv, done.returncode, output)
        return output

    def capture(self, argv: list[str]) -> str:
        """stdout only (for machine readable output)."""
        self.log("run: " + " ".join(argv))
        try:
            done = subprocess.run(argv, capture_output=True, check=False)
        except OSError as e:
            raise CommandError(argv, 127, str(e)) from e
        if done.returncode != 0:
            raise CommandError(argv, done.returncode, done.stderr.decode("utf-8", "replace"))
        return done.stdout.decode("utf-8", "replace")

    @contextlib.contextmanager
    def read_only_mount(self, node: str, fstype: str) -> Iterator[pathlib.Path]:
        """``node`` mounted read-only in a private directory, always unmounted again."""
        directory = tempfile.mkdtemp(prefix="samurai-disk-")
        try:
            self.run(["mount", "-t", fstype, "-o", "ro,nodev,nosuid,noexec", node, directory])
            try:
                yield pathlib.Path(directory)
            finally:
                self.run(["umount", directory])
        finally:
            with contextlib.suppress(OSError):
                pathlib.Path(directory).rmdir()
