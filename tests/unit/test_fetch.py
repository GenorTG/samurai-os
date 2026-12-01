"""samurai-fetch (installer/samurai-fetch): the live medium's pacman downloader.

Real curl against a loopback server; only the TLS cases use a fake curl."""
from __future__ import annotations

import http.server
import importlib.machinery
import importlib.util
import os
import pathlib
import re
import shutil
import socket
import subprocess
import sys
import threading
import time

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = REPO / "installer" / "samurai-fetch"
CURL = shutil.which("curl")


def load_module():
    loader = importlib.machinery.SourceFileLoader("samurai_fetch", str(SCRIPT))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    sys.modules[loader.name] = module    # dataclass() looks the module up
    loader.exec_module(module)
    return module


fetch = load_module()


class Server:
    """Answers each request with the next planned step for its path (the last one repeats).
    A step is an HTTP status, "stall" (headers, some bytes, silence) or "cut" (short body)."""

    def __init__(self, plan: dict[str, list], port: int = 0):
        self.plan, self.hits, self.release = plan, [], threading.Event()
        server = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                server.hits.append(self.path)
                steps = server.plan.get(self.path, [404])
                step = steps.pop(0) if len(steps) > 1 else steps[0]
                if step in ("stall", "cut"):
                    self.send_response(200)
                    self.send_header("Content-Length", "1000000")
                    self.end_headers()
                    self.wfile.write(b"partial")
                    self.wfile.flush()
                    if step == "stall":
                        server.release.wait(20)
                    self.close_connection = True
                    return
                body = b"payload" if step == 200 else b"error page"
                self.send_response(step)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self.httpd.daemon_threads = True
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def url(self, path: str) -> str:
        return f"http://127.0.0.1:{self.port}{path}"

    def close(self) -> None:
        self.release.set()
        self.httpd.shutdown()
        self.httpd.server_close()


@pytest.fixture
def serve():
    servers = []

    def make(plan, port=0):
        servers.append(Server(plan, port))
        return servers[-1]

    yield make
    for server in servers:
        server.close()


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture
def settings(tmp_path):
    def make(**changes):
        values = {"retries": 3, "backoff": 0.01, "connect_timeout": 2, "stall_time": 1,
                  "stall_bytes": 100, "net_wait": 5.0, "net_poll": 0.1,
                  "probes": (f"127.0.0.1:{free_port()}",), "state": tmp_path, "curl": CURL}
        values.update(changes)
        return fetch.Settings(**values)

    return make


@pytest.fixture(autouse=True)
def no_proxy(monkeypatch):
    for name in ("http_proxy", "https_proxy", "HTTPS_PROXY", "ALL_PROXY"):
        monkeypatch.delenv(name, raising=False)


# ---------------------------------------------------------------- one file

def test_success(tmp_path, serve, settings, capsys):
    server = serve({"/core.db": [200]})
    out = tmp_path / "core.db.part"
    assert fetch.fetch(settings(), str(out), server.url("/core.db"), os.getpid()) == 0
    assert out.read_bytes() == b"payload"
    assert capsys.readouterr().out == ""        # no progress meter, no noise


@pytest.mark.parametrize("status", [400, 403, 404, 410])
def test_client_errors_are_never_retried(tmp_path, serve, settings, status):
    server = serve({"/x.pkg.tar.zst": [status]})
    out = tmp_path / "x.part"
    started = time.monotonic()
    assert fetch.fetch(settings(backoff=30), str(out), server.url("/x.pkg.tar.zst"),
                       os.getpid()) == fetch.EXIT_NOT_THERE
    assert server.hits == ["/x.pkg.tar.zst"] and not out.exists()
    assert time.monotonic() - started < 3


def test_missing_database_signature_is_silent(tmp_path, serve, settings, capsys):
    server = serve({})
    assert fetch.fetch(settings(), str(tmp_path / "s"), server.url("/core.db.sig"),
                       os.getpid()) != 0
    assert server.hits == ["/core.db.sig"] and capsys.readouterr().out == ""


@pytest.mark.parametrize("status", [408, 429, 500, 502, 503, 618])
def test_passing_server_errors_are_retried(tmp_path, serve, settings, capsys, status):
    server = serve({"/a.db": [status, status, 200]})
    out = tmp_path / "a"
    assert fetch.fetch(settings(), str(out), server.url("/a.db"), os.getpid()) == 0
    assert len(server.hits) == 3 and out.read_bytes() == b"payload"
    text = capsys.readouterr().out
    assert f"HTTP {status}" in text and "retry 2/3" in text


def test_retries_are_bounded(tmp_path, serve, settings):
    server = serve({"/a.db": [503]})
    assert fetch.fetch(settings(), str(tmp_path / "a"), server.url("/a.db"),
                       os.getpid()) == fetch.EXIT_NOT_THERE
    assert len(server.hits) == 4


def test_a_failing_host_gets_one_attempt_after_three_strikes(tmp_path, serve, settings):
    server = serve({f"/{n}": [503] for n in range(4)} | {"/ok": [200], "/again": [503]})
    config = settings(retries=1)
    for n in range(4):
        fetch.fetch(config, str(tmp_path / "o"), server.url(f"/{n}"), os.getpid())
    assert [server.hits.count(f"/{n}") for n in range(4)] == [2, 2, 2, 1]
    # one success forgives the host
    assert fetch.fetch(config, str(tmp_path / "o"), server.url("/ok"), os.getpid()) == 0
    fetch.fetch(config, str(tmp_path / "o"), server.url("/again"), os.getpid())
    assert server.hits.count("/again") == 2


def test_a_failing_mirror_is_skipped_while_another_one_serves(tmp_path, serve, settings):
    bad = serve({f"/os/x86_64/{n}": [503] for n in range(5)})
    good = serve({"/os/x86_64/0": [200]})
    config = settings(retries=0)
    out = str(tmp_path / "o")
    for n in range(3):
        fetch.fetch(config, out, bad.url(f"/os/x86_64/{n}"), os.getpid())
    # nothing else has served yet: still asked
    fetch.fetch(config, out, bad.url("/os/x86_64/3"), os.getpid())
    assert len(bad.hits) == 4
    # the second loopback address is another host to the downloader
    other = good.url("/os/x86_64/0").replace("127.0.0.1", "localhost")
    assert fetch.fetch(config, out, other, os.getpid()) == 0
    assert fetch.fetch(config, out, bad.url("/os/x86_64/4"), os.getpid()) != 0
    assert len(bad.hits) == 4
    # another repository set keeps asking it: nobody else serves that one
    fetch.fetch(config, out, bad.url("/download/x86_64/samurai.db"), os.getpid())
    assert len(bad.hits) == 5


@pytest.mark.parametrize("step", ["stall", "cut"])
def test_stalled_or_cut_transfer_restarts_from_zero(tmp_path, serve, settings, step):
    server = serve({"/p": [step, 200]})
    out = tmp_path / "p"
    started = time.monotonic()
    assert fetch.fetch(settings(), str(out), server.url("/p"), os.getpid()) == 0
    assert out.read_bytes() == b"payload"        # not appended to the partial file
    assert time.monotonic() - started < 15


def test_stall_never_leaves_a_partial_file(tmp_path, serve, settings):
    server = serve({"/p": ["stall"]})
    out = tmp_path / "p"
    assert fetch.fetch(settings(retries=1), str(out), server.url("/p"), os.getpid()) != 0
    assert not out.exists()


def fake_curl(tmp_path, code: int, message: str, succeed_after: int = 99) -> str:
    script = tmp_path / "curl"
    script.write_text(f"""#!/bin/sh
n=$(cat {tmp_path}/n 2>/dev/null || echo 0); n=$((n+1)); echo $n > {tmp_path}/n
[ $n -gt {succeed_after} ] && {{ printf 200; exit 0; }}
echo "curl: ({code}) {message}" >&2; printf 000; exit {code}
""")
    script.chmod(0o755)
    return str(script)


def test_tls_errors_are_retried(tmp_path, serve, settings):
    server = serve({})      # reachable, so this is not "no network"
    curl = fake_curl(tmp_path, 35, "OpenSSL SSL_connect: SSL_ERROR_SSL in connection", 2)
    assert fetch.fetch(settings(curl=curl), str(tmp_path / "o"), server.url("/f"),
                       os.getpid()) == 0
    assert (tmp_path / "n").read_text().strip() == "3"


def test_wrong_tls_name_is_not_retried(tmp_path, serve, settings):
    server = serve({})
    curl = fake_curl(tmp_path, 35, "OpenSSL: error:0A000458:SSL routines::tlsv1 unrecognized name")
    assert fetch.fetch(settings(curl=curl), str(tmp_path / "o"), server.url("/f"),
                       os.getpid()) == fetch.EXIT_NOT_THERE
    assert (tmp_path / "n").read_text().strip() == "1"


@pytest.mark.parametrize("code", [60, 23])
def test_certificate_and_disk_errors_are_final(tmp_path, serve, settings, code):
    server = serve({})
    curl = fake_curl(tmp_path, code, "no")
    assert fetch.fetch(settings(curl=curl), str(tmp_path / "o"), server.url("/f"),
                       os.getpid()) != 0
    assert (tmp_path / "n").read_text().strip() == "1"


def test_curl_never_resumes_and_has_timeouts():
    argv = fetch.curl_argv(fetch.Settings(), "out", "https://example.org/f")
    assert "--continue-at" not in argv and "-C" not in argv and "--retry" not in argv
    for flag in ("--connect-timeout", "--speed-limit", "--speed-time", "--silent", "--fail"):
        assert flag in argv
    assert argv[-2:] == ["--", "https://example.org/f"]


# ---------------------------------------------------------------- network loss

def test_waits_for_the_network_and_continues(tmp_path, serve, settings, capsys):
    port = free_port()
    later = threading.Timer(1.0, serve, args=({"/p": [200]}, port))
    later.start()
    config = settings(retries=0, probes=())
    out = tmp_path / "p"
    assert fetch.fetch(config, str(out), f"http://127.0.0.1:{port}/p", os.getpid()) == 0
    later.join()
    text = capsys.readouterr().out
    assert "samurai-fetch: waiting for network" in text and "network is back" in text
    assert out.read_bytes() == b"payload"


def test_gives_up_once_per_pacman_run(tmp_path, settings, capsys):
    config = settings(net_wait=0.6)
    url = f"http://127.0.0.1:{free_port()}/p"
    assert fetch.fetch(config, str(tmp_path / "p"), url, os.getpid()) == fetch.EXIT_NO_NETWORK
    text = capsys.readouterr().out
    assert "giving up: no network" in text and "start the installation again" in text
    started = time.monotonic()      # pacman asks the next mirror: no second wait
    assert fetch.fetch(config, str(tmp_path / "p"), url, os.getpid()) == fetch.EXIT_NO_NETWORK
    assert time.monotonic() - started < 0.5 and capsys.readouterr().out == ""
    # another pacman run waits again
    assert fetch.fetch(config, str(tmp_path / "p"), url, 1) == fetch.EXIT_NO_NETWORK
    assert "waiting for network" in capsys.readouterr().out


def test_a_dead_host_with_a_working_network_does_not_wait(tmp_path, serve, settings, capsys):
    alive = serve({})
    config = settings(probes=(f"127.0.0.1:{alive.port}",))
    url = f"http://127.0.0.1:{free_port()}/p"
    assert fetch.fetch(config, str(tmp_path / "p"), url, os.getpid()) == fetch.EXIT_NOT_THERE
    text = capsys.readouterr().out
    assert "waiting" not in text and "retry 1/1" in text        # connect failures: one retry


def test_a_proxy_counts_as_online(settings):
    assert fetch.online(settings(), env={"https_proxy": "http://proxy:3128"})
    assert not fetch.online(settings(), env={})


def test_settings_from_environment(tmp_path):
    s = fetch.Settings.from_env({"SAMURAI_FETCH_RETRIES": "1", "SAMURAI_FETCH_NET_WAIT": "x",
                                 "SAMURAI_FETCH_PROBES": "a:1 b:2",
                                 "SAMURAI_FETCH_STATE": str(tmp_path)})
    assert (s.retries, s.net_wait, s.probes, s.state) == (1, 900.0, ("a:1", "b:2"), tmp_path)


# ---------------------------------------------------------------- command line

def run(*args, **env):
    base = {k: v for k, v in os.environ.items() if not k.lower().endswith("_proxy")}
    return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True,
                          env=base | env, timeout=60, check=False)


def test_xfercommand_form(tmp_path, serve):
    server = serve({"/core.db": [200]})
    done = run(str(tmp_path / "core.db.part"), server.url("/core.db"),
               SAMURAI_FETCH_STATE=str(tmp_path))
    assert (done.returncode, done.stdout, done.stderr) == (0, "", "")
    done = run(str(tmp_path / "x"), server.url("/nope"), SAMURAI_FETCH_STATE=str(tmp_path))
    assert done.returncode == 22 and "HTTP 404" in done.stdout and "%" not in done.stdout


def test_retry_repeats_a_download_command(tmp_path, serve):
    server = serve({})
    command = f"n=$(cat {tmp_path}/n 2>/dev/null || echo 0); echo $((n+1)) > {tmp_path}/n; [ $n -ge 2 ]"
    done = run("--retry", "--", "sh", "-c", command, SAMURAI_FETCH_BACKOFF="0",
               SAMURAI_FETCH_PROBES=f"127.0.0.1:{server.port}")
    assert done.returncode == 0 and "retry 2/3" in done.stdout, done.stdout
    done = run("--retry", "--", "false", SAMURAI_FETCH_BACKOFF="0",
               SAMURAI_FETCH_PROBES=f"127.0.0.1:{server.port}")
    assert done.returncode == 1 and "after 4 attempts" in done.stdout


def test_retry_gives_up_without_network():
    done = run("--retry", "--", "false", SAMURAI_FETCH_NET_WAIT="0.5", SAMURAI_FETCH_NET_POLL="0.1",
               SAMURAI_FETCH_PROBES=f"127.0.0.1:{free_port()}")
    assert done.returncode == 75 and "giving up: no network" in done.stdout


def test_online_and_usage(serve):
    server = serve({})
    assert run("--online", SAMURAI_FETCH_PROBES=f"127.0.0.1:{server.port}").returncode == 0
    assert run("--online", SAMURAI_FETCH_PROBES=f"127.0.0.1:{free_port()}").returncode == 75
    for bad in ((), ("one",), ("--retry", "--"), ("--bogus", "x")):
        assert run(*bad).returncode == 64


# ---------------------------------------------------------------- wiring

@pytest.mark.parametrize("conf", ["iso/pacman.conf", "iso/airootfs/etc/pacman.conf"])
def test_live_pacman_uses_the_downloader(conf):
    lines = [l for l in (REPO / conf).read_text().splitlines() if l.startswith("XferCommand")]
    assert lines == ["XferCommand = /usr/lib/samurai-installer/samurai-fetch %o %u"]


def test_no_blanket_curl_retries_remain():
    for name in ("ci/build-iso.sh", "iso/pacman.conf", "iso/airootfs/etc/pacman.conf"):
        assert "--retry-all-errors" not in (REPO / name).read_text(), name


def test_live_mirrorlist_is_short():
    text = (REPO / "iso/airootfs/etc/pacman.d/mirrorlist").read_text()
    servers = re.findall(r"(?m)^Server = (\S+)$", text)
    assert 3 <= len(servers) <= 8
    assert all(s.startswith("https://") and s.endswith("$repo/os/$arch") for s in servers)


def test_downloader_is_executable_and_shipped():
    assert os.access(SCRIPT, os.X_OK)
    profiledef = (REPO / "iso" / "profiledef.sh").read_text()
    assert '["/usr/lib/samurai-installer/samurai-fetch"]="0:0:755"' in profiledef
    assert "installer/samurai-fetch" in (REPO / "ci" / "build-iso.sh").read_text()
