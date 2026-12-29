#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Wayland relay between an embedded app and the desktop's display server: adds the missing
wl_pointer.frame after every scroll event. Qt's compositor (wl_seat 4) never sends one, and
Chromium only acts on a scroll when the frame arrives, so Electron apps could not scroll.
Everything else passes through unchanged.

    frame-proxy.py <listen socket> <display server socket>
"""
import os
import socket
import struct
import sys
import threading

HEADER = struct.Struct("=II")   # object id, size << 16 | opcode
MAX_FDS = 28                    # libwayland's limit per message


class Wire:
    """What this connection's ids are: just enough to find the pointers."""

    def __init__(self):
        self.registries, self.seats, self.pointers = set(), set(), set()

    def request(self, obj, opcode, body):
        def new_id(at=0):
            return struct.unpack_from("=I", body, at)[0]
        if obj == 1 and opcode == 1:                      # wl_display.get_registry
            self.registries.add(new_id())
        elif obj in self.registries and opcode == 0:      # bind(name, interface, version, id)
            length = new_id(4)
            if body[8:8 + length - 1] == b"wl_seat":
                self.seats.add(new_id(8 + (length + 3) // 4 * 4 + 4))
        elif obj in self.seats and opcode == 0:           # wl_seat.get_pointer
            self.pointers.add(new_id())
        return b""

    def event(self, obj, opcode, body):
        if obj == 1 and opcode == 1:                      # wl_display.delete_id
            gone = struct.unpack_from("=I", body)[0]
            for ids in (self.registries, self.seats, self.pointers):
                ids.discard(gone)
        elif obj in self.pointers and opcode == 4:        # axis -> add a frame
            return HEADER.pack(obj, HEADER.size << 16 | 5)
        return b""


def pump(source, sink, handle):
    """Forwards whole messages; descriptors never arrive later than their message."""
    buffer, fds = b"", []
    try:
        while True:
            data, got, _flags, _ = socket.recv_fds(source, 65536, MAX_FDS)
            fds += got
            if not data:
                break
            buffer += data
            out, at = [], 0
            while len(buffer) - at >= HEADER.size:
                obj, word = HEADER.unpack_from(buffer, at)
                size = word >> 16
                if size < HEADER.size or len(buffer) - at < size:
                    break
                message = buffer[at:at + size]
                out.append(message + handle(obj, word & 0xffff, message[HEADER.size:]))
                at += size
            buffer = buffer[at:]
            chunk = b"".join(out)
            while chunk:
                if fds:
                    sent = socket.send_fds(sink, [chunk], fds[:MAX_FDS])
                    for fd in fds[:MAX_FDS]:
                        os.close(fd)
                    del fds[:MAX_FDS]
                else:
                    sent = sink.send(chunk)
                chunk = chunk[sent:]
    except OSError:
        pass
    finally:
        for fd in fds:
            os.close(fd)
        for end in (source, sink):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def serve(client, upstream_path):
    with client, socket.socket(socket.AF_UNIX) as server:
        try:
            server.connect(upstream_path)
        except OSError:
            return
        wire = Wire()
        back = threading.Thread(target=pump, args=(server, client, wire.event), daemon=True)
        back.start()
        pump(client, server, wire.request)
        back.join()


def main(listen_path, upstream_path):
    if os.path.exists(listen_path):
        os.unlink(listen_path)
    with socket.socket(socket.AF_UNIX) as listener:
        os.umask(0o077)
        listener.bind(listen_path)
        listener.listen()
        while True:
            client, _ = listener.accept()
            threading.Thread(target=serve, args=(client, upstream_path), daemon=True).start()


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
