#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Drive a running samurai-chess over its WebSocket the way the Chess pane does.

Run on the machine with the server (stdlib only): plays as white against Pebble until the
game ends or MAX plies, checks bot replies, live eval, hint, takeback, review accuracy,
PGN export and that a bad token is refused. Exit 0 = all checks passed.
"""
import base64, json, os, socket, struct, sys, time

MAX = int(os.environ.get("CHESS_MAX_PLIES", "80"))


class WS:
    def __init__(self, port):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=30)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f"GET / HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\n"
                        f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            buf += self.s.recv(1024)
        assert b" 101 " in buf.split(b"\r\n")[0], buf
        self.rest = buf.split(b"\r\n\r\n", 1)[1]

    def send(self, obj):
        data = json.dumps(obj).encode()
        mask = os.urandom(4)
        n = len(data)
        hdr = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n))
        self.s.sendall(hdr + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _read(self, n):
        while len(self.rest) < n:
            chunk = self.s.recv(65536)
            if not chunk:
                raise EOFError
            self.rest += chunk
        out, self.rest = self.rest[:n], self.rest[n:]
        return out

    def recv(self):
        b0, b1 = self._read(2)
        n = b1 & 0x7F
        if n == 126:
            n = struct.unpack(">H", self._read(2))[0]
        elif n == 127:
            n = struct.unpack(">Q", self._read(8))[0]
        payload = self._read(n)
        if b0 & 0x0F == 8:
            raise EOFError
        return json.loads(payload)


def done(m):
    return m.get("result") not in (None, "", "*")


def main():
    ep = json.load(open(os.path.join(os.environ["XDG_RUNTIME_DIR"], "samurai-chess/endpoint.json")))
    fails = []
    check = lambda ok, what: (print(("ok   " if ok else "FAIL ") + what), ok or fails.append(what))

    bad = WS(ep["port"])
    bad.send({"cmd": "hello", "token": "nope"})
    try:
        bad.recv(); refused = False
    except (EOFError, OSError):
        refused = True
    check(refused, "wrong token is refused")

    ws = WS(ep["port"])
    tok = ep["token"]
    cmd = lambda **k: ws.send(dict(k, token=tok))
    state = {}

    def wait(pred, secs=30):
        end = time.time() + secs
        nonlocal state
        while time.time() < end:
            m = ws.recv()
            if m.get("type") == "state":
                state = m
                if pred(m):
                    return True
            elif m.get("type") in ("pgn", "error"):
                state = dict(state, _last=m)
                if pred(m):
                    return True
        return False

    cmd(cmd="hello")
    check(wait(lambda m: m.get("type") == "state"), "hello -> state")
    check(state.get("engine") is True, "Stockfish found")
    cmd(cmd="new", mode="bot", bot="pebble", side="white", base=10, inc=0)
    check(wait(lambda m: m.get("type") == "state" and len(m["plies"]) == 0 and m["settings"]["bot"] == "pebble"), "new game vs Pebble")
    check(wait(lambda m: m.get("eval") is not None, 20), "live eval arrives")
    cmd(cmd="hint")
    check(wait(lambda m: m.get("hint"), 20), "hint arrow move")
    hint = state.get("hint")
    check(hint and hint[:2] in state["legal"], f"hint {hint} is legal")

    # one move then take it back
    cmd(cmd="move", uci="e2e4")
    check(wait(lambda m: len(m.get("plies", [])) == 2, 30), "bot replies to e2e4")
    cmd(cmd="undo")
    check(wait(lambda m: m.get("type") == "state" and len(m["plies"]) == 0), "takeback returns to the human's turn")
    cmd(cmd="redo")
    check(wait(lambda m: m.get("type") == "state" and len(m["plies"]) == 2), "redo")

    # play on: always the engine's suggestion (hint) or the first legal move
    t0 = time.time()
    while not done(state) and len(state["plies"]) < MAX and time.time() - t0 < 600:
        if not state.get("humanTurn"):
            wait(lambda m: m.get("type") == "state" and (m["humanTurn"] or done(m)), 30)
            continue
        cmd(cmd="hint")
        wait(lambda m: m.get("type") == "state" and (m.get("hint") or done(m)), 15)
        u = state.get("hint") or next(iter(state["legal"].values()))[0]
        if done(state):
            break
        cmd(cmd="move", uci=u)
        n = len(state["plies"])
        wait(lambda m: m.get("type") == "state" and (len(m["plies"]) > n or done(m)), 30)
    print("game:", state.get("result"), state.get("termination"), len(state["plies"]), "plies")
    check(done(state), "game reached a result")
    complete = lambda m: m.get("type") == "state" and m["review"]["complete"]
    check(complete(state) or wait(complete, 240), "review analysed every ply")
    acc = state["review"]["accuracy"]
    check(acc[0] is not None and acc[1] is not None, f"accuracy white {acc[0]} black {acc[1]}")
    classes = [p["class"] for p in state["plies"]]
    check(all(classes), "every ply classified")
    print("counts:", state["review"]["counts"])
    cmd(cmd="pgn")
    check(wait(lambda m: m.get("type") == "pgn", 10), "PGN export")
    pgn = state["_last"]["pgn"]
    check("[Result" in pgn and "1. e4" in pgn, "PGN has headers and moves")
    print("FAILED:" if fails else "ALL OK", fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
