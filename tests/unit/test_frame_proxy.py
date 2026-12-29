"""The scroll relay (frame-proxy.py): adds wl_pointer.frame after axis events, passes fds."""
import os
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PROXY = Path(__file__).resolve().parents[2] / "dashboard/plasmoid/contents/code/frame-proxy.py"


def msg(obj, opcode, body=b""):
    return struct.pack("=II", obj, (8 + len(body)) << 16 | opcode) + body


def u(*values):
    return struct.pack(f"={len(values)}I", *values)


def read(sock, size):
    data, fds = b"", []
    while len(data) < size:
        chunk, got, _, _ = socket.recv_fds(sock, size - len(data), 4)
        assert chunk, "connection closed"
        data, fds = data + chunk, fds + got
    return data, fds


def test_a_scroll_gets_its_frame_and_descriptors_pass(tmp_path):
    short = Path(tempfile.mkdtemp(prefix="relay-", dir="/tmp"))   # socket paths are limited to ~100
    listen, upstream = str(short / "in"), str(short / "up")
    server = socket.socket(socket.AF_UNIX)
    server.bind(upstream)
    server.listen()
    server.settimeout(5)
    proxy = subprocess.Popen([sys.executable, "-I", str(PROXY), listen, upstream])
    try:
        for _ in range(100):
            if os.path.exists(listen):
                break
            time.sleep(0.05)
        client = socket.socket(socket.AF_UNIX)
        client.settimeout(5)
        client.connect(listen)
        app, _ = server.accept()
        app.settimeout(5)
        # get_registry(2), bind(seat as 3), get_pointer(4)
        requests = (msg(1, 1, u(2)) + msg(2, 0, u(11, 8) + b"wl_seat\0" + u(4, 3))
                    + msg(3, 0, u(4)))
        read_end, write_end = os.pipe()
        socket.send_fds(client, [requests], [write_end])
        data, fds = read(app, len(requests))
        assert data == requests and len(fds) == 1
        os.write(fds[0], b"x")
        assert os.read(read_end, 1) == b"x"
        axis = msg(4, 4, u(100, 0, 2560))
        motion = msg(4, 2, u(100, 1, 1))
        app.sendall(motion + axis)
        want = motion + axis + msg(4, 5)
        assert read(client, len(want))[0] == want
    finally:
        proxy.kill()
        proxy.wait()
