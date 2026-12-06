#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Play a full game through the Chess pane's UI on real hardware.

Reads the position over the backend socket (as a second, read-only client) and moves
by clicking the board with ~/qa/click (click-to-move: from square, then to square;
promotions pick the queen in the picker). Expects the pane zoomed to full screen, white
at the bottom. Board geometry comes from CHESS_BOARD="x0,y0,square" in screen pixels.
Takes one move back through the UI's Back button after move 6 and checks it.
"""
import os, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from chess_protocol import WS, done  # noqa: E402
import json

x0, y0, sq = (float(v) for v in os.environ.get("CHESS_BOARD", "45,120,109").split(","))
BACK = tuple(int(v) for v in os.environ.get("CHESS_BACK", "954,918").split(","))
click = lambda x, y: (subprocess.run([os.path.expanduser("~/qa/click"), str(int(x)), str(int(y))]), time.sleep(0.35))


def centre(s):
    return x0 + ("abcdefgh".index(s[0]) + 0.5) * sq, y0 + (8 - int(s[1]) + 0.5) * sq


ep = json.load(open(os.path.join(os.environ["XDG_RUNTIME_DIR"], "samurai-chess/endpoint.json")))
ws = WS(ep["port"])
ws.send({"cmd": "hello", "token": ep["token"]})
state = {}


def latest(pred, secs=40):
    global state
    if state and pred(state):
        return True
    end = time.time() + secs
    while time.time() < end:
        try:
            m = ws.recv()
        except TimeoutError:
            return False
        if m.get("type") == "state":
            state = m
            if pred(m):
                return True
    return False


latest(lambda m: True)
took_back = False
while not done(state):
    if not state["humanTurn"]:
        latest(lambda m: m["humanTurn"] or done(m))
        continue
    n = len(state["plies"])
    if n >= 12 and not took_back:
        click(*BACK)
        took_back = latest(lambda m: len(m["plies"]) == n - 2)
        print("takeback via UI:", "ok" if took_back else "FAIL", n, "->", len(state["plies"]))
        if not took_back:
            sys.exit(1)
        continue
    # the engine's choice: wait for live eval with a best move at decent depth
    latest(lambda m: (m.get("eval") or {}).get("depth", 0) >= 10 and m["eval"].get("best") or done(m), 30)
    if done(state):
        break
    u = state["eval"]["best"]
    click(*centre(u[:2]))
    click(*centre(u[2:4]))
    if len(u) == 5:
        click(*centre(u[2:4]))   # queen is the first picker entry, on the target square
    if not latest(lambda m: len(m["plies"]) > n or done(m), 20):
        print("move did not land:", u); sys.exit(1)
    print(len(state["plies"]), state["plies"][n]["san"], flush=True)
print("RESULT", state["result"], state["termination"], len(state["plies"]), "plies")
