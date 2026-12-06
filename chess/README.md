# samurai-chess

Backend of the desktop's Chess widget (`dashboard/plasmoid/contents/ui/ChessPane.qml`).
QML draws; this crate owns the rules (shakmaty), Stockfish, the bots, clocks,
classification, review and the saved game.

- `samurai-chess serve`: started by the widget through the user unit `samurai-chess.service`.
  Binds a WebSocket on 127.0.0.1 (random port), writes
  `$XDG_RUNTIME_DIR/samurai-chess/endpoint.json` {port, token} (0600); every message must
  carry the token. One server per user (file lock).
- Why a WebSocket and not desktopd's state file + `ctl`: the board needs pushes (bot reply,
  live eval every 250 ms, clocks) and a move per click; the file pattern costs a process
  per action plus polling latency. Nothing is spawned per move.
- Stockfish: two long-lived children (bot, analyst), started on demand, killed after
  2 min without commands or when no widget is connected; the server exits 5 min after the
  last widget closes. Clocks pause while no widget is connected.
- Bots: 8 personas 400-3000 (`src/bots.rs`). Below 1300: Skill Level + shallow depth +
  softmax over MultiPV + an Elo-scaled blunder rate (random legal move, 25 % at 400);
  1320+: `UCI_LimitStrength`/`UCI_Elo`; 3000: full strength.
- Classification (`src/classify.rs`): lichess win-% model, chess.com categories
  (Brilliant … Blunder, Miss, Book); accuracy = lichess per-move formula, blended means.
- Game saved to `$XDG_STATE_HOME/samurai-chess/game.json` after every change.
- Commands (JSON, `cmd`): hello, ping, move{uci}, new{mode,bot,side,base,inc,fen}, undo,
  redo, resign, draw, hint, pgn, import{text}. Replies: full `state`, `pgn`, `error`.
- Tests: `cargo test` (classification, UCI parsing, PGN round-trip, save/load, bots);
  on hardware `tests/hw/chess_protocol.py` (protocol, full game) and
  `tests/hw/chess_ui_game.py` (full game by clicking the board).
