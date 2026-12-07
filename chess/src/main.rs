// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! samurai-chess: the Chess widget's backend.
//!
//! `samurai-chess serve` binds a WebSocket on 127.0.0.1 (random port) and writes
//! `$XDG_RUNTIME_DIR/samurai-chess/endpoint.json` {port, token} (0600). The QML pane reads
//! that file and connects; every message must carry the token. One process per user
//! (file lock). Stockfish runs as two long-lived children (bot, analyst), started on
//! demand, killed after `ENGINE_IDLE` without commands; the server exits after
//! `SERVER_IDLE` without a client. QML never spawns anything per move.
//!
//! Other subcommands are for tests and scripting: `pgn-check <file>`.

mod bots;
mod classify;
mod game;
mod uci;

use classify::{Class, MoveEval};
use game::{Game, Settings};
use serde_json::{json, Value};
use shakmaty::{Color, Position, Role, Square};
use std::collections::HashMap;
use std::io::{ErrorKind, Read};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tungstenite::Message;

const ENGINE_IDLE: Duration = Duration::from_secs(120);
const SERVER_IDLE: Duration = Duration::from_secs(300);
const REVIEW_DEPTH: u32 = 12;
const LIVE_DEPTH: u32 = 20;

/// Engine verdict on one position, side to move's point of view.
#[derive(Clone, Debug)]
struct PosEval {
    best: Option<String>,
    best_cp: i32,
    second_cp: Option<i32>,
    mate: Option<i32>,
    pv: Vec<String>,
    depth: u32,
}

struct State {
    game: Game,
    evals: HashMap<String, PosEval>,
    /// Bumped on every change of the game: workers drop stale results.
    gen: u64,
    clients: Vec<(u64, Sender<String>)>,
    next_client: u64,
    last_client: Instant,
    last_cmd: Instant,
    turn_started: Instant,
    hint: bool,
    bot_thinking: bool,
    notice: String,
    engine_path: Option<String>,
    live: Option<(String, PosEval)>,
}

type Shared = Arc<(Mutex<State>, Condvar)>;

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn runtime_dir() -> std::path::PathBuf {
    std::env::var("XDG_RUNTIME_DIR")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|_| std::env::temp_dir())
        .join("samurai-chess")
}

fn token() -> String {
    let mut b = [0u8; 16];
    if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
        let _ = f.read_exact(&mut b);
    }
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("serve") => serve(),
        Some("pgn-check") => {
            let s = std::fs::read_to_string(&args[2]).expect("read");
            match Game::from_pgn(&s, Settings::default()) {
                Ok(g) => print!("{}", g.to_pgn("White", "Black")),
                Err(e) => {
                    eprintln!("{e}");
                    std::process::exit(1)
                }
            }
        }
        _ => {
            eprintln!("usage: samurai-chess serve | pgn-check FILE");
            std::process::exit(2)
        }
    }
}

fn serve() {
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
    let dir = runtime_dir();
    let _ = std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir);
    let lock = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(dir.join("lock")).expect("lock file");
    if lock.try_lock().is_err() {
        // another server owns the endpoint
        return;
    }
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().unwrap().port();
    let tok = token();
    let tmp = dir.join("endpoint.tmp");
    {
        use std::io::Write;
        let mut f = std::fs::OpenOptions::new().create(true).truncate(true).write(true).mode(0o600).open(&tmp).expect("endpoint");
        let _ = f.write_all(json!({"port": port, "token": tok, "pid": std::process::id()}).to_string().as_bytes());
    }
    let _ = std::fs::rename(&tmp, dir.join("endpoint.json"));

    let game = game::load::<Game>().unwrap_or_else(|| Game::new(Settings::default(), None).unwrap());
    let st = State {
        game,
        evals: HashMap::new(),
        gen: 1,
        clients: vec![],
        next_client: 0,
        last_client: Instant::now(),
        last_cmd: Instant::now(),
        turn_started: Instant::now(),
        hint: false,
        bot_thinking: false,
        notice: String::new(),
        engine_path: uci::find_stockfish(),
        live: None,
    };
    let shared: Shared = Arc::new((Mutex::new(st), Condvar::new()));

    { let s = shared.clone(); std::thread::spawn(move || analyst(s)); }
    { let s = shared.clone(); std::thread::spawn(move || bot_worker(s)); }
    { let s = shared.clone(); std::thread::spawn(move || ticker(s)); }

    for stream in listener.incoming().flatten() {
        let s = shared.clone();
        let tok = tok.clone();
        std::thread::spawn(move || client(s, stream, tok));
    }
}

// ---------------------------------------------------------------- clients

fn client(shared: Shared, stream: TcpStream, tok: String) {
    let Ok(mut ws) = tungstenite::accept(stream) else { return };
    let _ = ws.get_ref().set_read_timeout(Some(Duration::from_millis(40)));
    let (tx, rx) = mpsc::channel::<String>();
    let mut authed = false;
    let mut my_id = u64::MAX;
    loop {
        match ws.read() {
            Ok(Message::Text(t)) => {
                let Ok(v) = serde_json::from_str::<Value>(&t) else { continue };
                if v["token"].as_str() != Some(tok.as_str()) {
                    let _ = ws.close(None);
                    return;
                }
                if !authed {
                    authed = true;
                    let (m, _) = &*shared;
                    let mut st = m.lock().unwrap();
                    st.next_client += 1;
                    my_id = st.next_client;
                    if st.clients.is_empty() {
                        // clocks were paused while no widget was open
                        st.turn_started = Instant::now();
                    }
                    st.clients.push((my_id, tx.clone()));
                    let snap = snapshot(&st);
                    drop(st);
                    let _ = ws.send(Message::Text(snap));
                }
                if let Some(reply) = command(&shared, &v) {
                    let _ = ws.send(Message::Text(reply));
                }
            }
            Ok(Message::Close(_)) => break,
            Ok(_) => {}
            Err(tungstenite::Error::Io(e)) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {}
            Err(_) => break,
        }
        let mut dead = false;
        while let Ok(out) = rx.try_recv() {
            if ws.send(Message::Text(out)).is_err() {
                dead = true;
                break;
            }
        }
        if dead {
            break;
        }
    }
    let (m, _) = &*shared;
    let mut st = m.lock().unwrap();
    st.clients.retain(|(id, _)| *id != my_id);
    st.last_client = Instant::now();
    if st.clients.is_empty() {
        pause_clock(&mut st);
    }
}

/// Nobody is watching (widget closed, shell restarting): bank the mover's time so far and
/// stop the clock; the next client restarts it. Otherwise a closed widget loses on time.
fn pause_clock(st: &mut State) {
    if !st.game.timed() || st.game.over() || st.game.plies.is_empty() {
        return;
    }
    let i = game::idx(st.game.position().turn());
    let spent = st.turn_started.elapsed().as_millis() as u64;
    st.game.clocks_ms[i] = st.game.clocks_ms[i].saturating_sub(spent);
    st.turn_started = Instant::now();
    let _ = game::save(&st.game);
}

fn broadcast(st: &mut State) {
    let snap = snapshot(st);
    st.clients.retain(|(_, c)| c.send(snap.clone()).is_ok());
}

/// Apply a game change: bump generation, save, wake workers, push state.
fn changed(shared: &Shared, st: &mut State) {
    st.gen += 1;
    st.hint = false;
    st.turn_started = Instant::now();
    let _ = game::save(&st.game);
    broadcast(st);
    shared.1.notify_all();
}

fn human_turn(st: &State) -> bool {
    let g = &st.game;
    g.settings.mode != "bot" || (g.position().turn() == Color::White) == (g.settings.side == "white")
}

/// Charge the mover's clock and add the increment, before the move is pushed.
fn charge_clock(st: &mut State) {
    if !st.game.timed() || st.game.plies.is_empty() {
        return; // white's first move starts the clocks
    }
    let i = game::idx(st.game.position().turn());
    let spent = st.turn_started.elapsed().as_millis() as u64;
    let inc = st.game.settings.inc_s as u64 * 1000;
    st.game.clocks_ms[i] = st.game.clocks_ms[i].saturating_sub(spent) + inc;
}

fn play_move(shared: &Shared, st: &mut State, uci: &str) -> Result<(), String> {
    if st.game.over() {
        return Err("game over".into());
    }
    charge_clock(st);
    let before = st.game.clocks_ms;
    st.game.play(uci)?;
    if let Some(p) = st.game.plies.last_mut() {
        if st.game.settings.base_min > 0.0 {
            let mover = if p.fen.split(' ').nth(1) == Some("b") { 0 } else { 1 };
            p.clock_ms = Some(before[mover]);
        }
    }
    st.notice.clear();
    changed(shared, st);
    Ok(())
}

/// Clocks after an undo come from the plies that are left.
fn restore_clocks(st: &mut State) {
    let g = &mut st.game;
    let base = (g.settings.base_min * 60_000.0) as u64;
    let mut c = [base, base];
    for p in &g.plies {
        let mover = if p.fen.split(' ').nth(1) == Some("b") { 0 } else { 1 };
        if let Some(ms) = p.clock_ms {
            c[mover] = ms;
        }
    }
    g.clocks_ms = c;
}

fn command(shared: &Shared, v: &Value) -> Option<String> {
    let (m, _) = &**shared;
    let mut st = m.lock().unwrap();
    st.last_cmd = Instant::now();
    let cmd = v["cmd"].as_str().unwrap_or("");
    let s = |k: &str| v[k].as_str().unwrap_or("").to_string();
    let res: Result<(), String> = match cmd {
        "hello" | "ping" => Ok(()),
        "move" => {
            if st.bot_thinking || !human_turn(&st) {
                Err("not your turn".into())
            } else {
                play_move(shared, &mut st, &s("uci"))
            }
        }
        "new" => {
            let set = Settings {
                mode: v["mode"].as_str().unwrap_or("bot").into(),
                bot: v["bot"].as_str().unwrap_or("kenji").into(),
                side: match v["side"].as_str().unwrap_or("white") {
                    "random" => if now_ms() % 2 == 0 { "white".into() } else { "black".into() },
                    x => x.into(),
                },
                base_min: v["base"].as_f64().unwrap_or(0.0),
                inc_s: v["inc"].as_u64().unwrap_or(0) as u32,
            };
            let fen = v["fen"].as_str().filter(|f| !f.trim().is_empty());
            match Game::new(set, fen) {
                Ok(g) => {
                    st.game = g;
                    st.notice = "New game".into();
                    changed(shared, &mut st);
                    Ok(())
                }
                Err(e) => Err(e),
            }
        }
        "undo" => {
            // against a bot: back to the human's previous turn
            let mut n = 0;
            while st.game.undo() {
                n += 1;
                if human_turn(&st) {
                    break;
                }
            }
            if n == 0 {
                Err("nothing to take back".into())
            } else {
                restore_clocks(&mut st);
                st.bot_thinking = false;
                changed(shared, &mut st);
                Ok(())
            }
        }
        "redo" => {
            let mut n = 0;
            while st.game.redo_one() {
                n += 1;
                if human_turn(&st) || st.game.redo.is_empty() {
                    break;
                }
            }
            restore_clocks(&mut st);
            if n == 0 { Err("nothing to redo".into()) } else { changed(shared, &mut st); Ok(()) }
        }
        "resign" => {
            if st.game.over() {
                Err("game over".into())
            } else {
                let loser_white = if st.game.settings.mode == "bot" {
                    st.game.settings.side == "white"
                } else {
                    st.game.position().turn() == Color::White
                };
                pause_clock(&mut st); // charge the time spent on this move
                st.game.finish(if loser_white { "0-1" } else { "1-0" }, "resignation");
                changed(shared, &mut st);
                Ok(())
            }
        }
        "draw" => {
            if st.game.over() {
                Err("game over".into())
            } else if st.game.settings.mode != "bot" {
                pause_clock(&mut st);
                st.game.finish("1/2-1/2", "agreement");
                changed(shared, &mut st);
                Ok(())
            } else {
                // the bot accepts when it is worse, or in a dead-equal late position
                let fen = game::fen_of(&st.game.position());
                let cp_white = st.evals.get(&fen).map(|e| white_cp(&fen, e.best_cp)).or_else(|| {
                    st.live.as_ref().filter(|(f, _)| *f == fen).map(|(f, e)| white_cp(f, e.best_cp))
                });
                let bot_white = st.game.settings.side != "white";
                let accept = cp_white.is_some_and(|cp| {
                    let bot_cp = if bot_white { cp } else { -cp };
                    bot_cp <= -150 || (st.game.plies.len() >= 60 && bot_cp.abs() <= 30)
                });
                if accept {
                    pause_clock(&mut st);
                    st.game.finish("1/2-1/2", "agreement");
                    st.notice = "Draw accepted".into();
                    changed(shared, &mut st);
                } else {
                    st.notice = "Draw declined".into();
                    broadcast(&mut st);
                }
                Ok(())
            }
        }
        "hint" => {
            st.hint = true;
            broadcast(&mut st);
            shared.1.notify_all();
            Ok(())
        }
        "pgn" => {
            let (w, b) = names(&st.game);
            return Some(json!({"type": "pgn", "pgn": st.game.to_pgn(&w, &b)}).to_string());
        }
        "import" => {
            let text = s("text");
            let t = text.trim();
            let settings = Settings { mode: "human".into(), ..st.game.settings.clone() };
            let r = if t.is_empty() {
                Err("nothing to import: paste a PGN or a FEN".to_string())
            } else if t.contains('[') || t.contains("1.") {
                Game::from_pgn(t, settings)
            } else {
                Game::new(Settings { base_min: 0.0, ..settings }, Some(t))
            };
            match r {
                Ok(g) => {
                    st.game = g;
                    st.notice = "Imported".into();
                    changed(shared, &mut st);
                    Ok(())
                }
                Err(e) => Err(e),
            }
        }
        _ => Err(format!("unknown command {cmd}")),
    };
    if let Err(e) = res {
        return Some(json!({"type": "error", "message": e}).to_string());
    }
    None
}

fn names(g: &Game) -> (String, String) {
    if g.settings.mode != "bot" {
        return ("White".into(), "Black".into());
    }
    let b = bots::bot(&g.settings.bot);
    let bot = format!("{} ({})", b.name, b.elo);
    if g.settings.side == "white" { ("You".into(), bot) } else { (bot, "You".into()) }
}

fn white_cp(fen: &str, stm_cp: i32) -> i32 {
    if fen.split(' ').nth(1) == Some("b") { -stm_cp } else { stm_cp }
}

// ---------------------------------------------------------------- snapshot

/// Evaluation of the position before ply `i` that can be used, or a terminal verdict.
fn eval_at<'a>(st: &'a State, i: usize) -> Option<std::borrow::Cow<'a, PosEval>> {
    let fen = st.game.fen_at(i);
    let pos = st.game.position_at(i);
    if pos.is_checkmate() {
        return Some(std::borrow::Cow::Owned(PosEval { best: None, best_cp: -10_000, second_cp: None, mate: Some(0), pv: vec![], depth: 99 }));
    }
    if pos.is_stalemate() || pos.is_insufficient_material() {
        return Some(std::borrow::Cow::Owned(PosEval { best: None, best_cp: 0, second_cp: None, mate: None, pv: vec![], depth: 99 }));
    }
    st.evals.get(&fen).map(std::borrow::Cow::Borrowed)
}

/// Material (mover minus opponent) after the moves of `pv` from `pos`.
fn balance_after(pos: &shakmaty::Chess, pv: &[String], mover: Color) -> i32 {
    let mut p = pos.clone();
    for u in pv {
        match game::parse_uci(&p, u) {
            Ok(m) => p.play_unchecked(&m),
            Err(_) => break,
        }
    }
    game::material(&p, mover) - game::material(&p, !mover)
}

struct Classified {
    class: Option<Class>,
    accuracy: Option<f64>,
    best_san: Option<String>,
}

fn classify_ply(st: &State, i: usize, prev: Option<Class>) -> Classified {
    let none = Classified { class: None, accuracy: None, best_san: None };
    let (Some(before), Some(after)) = (eval_at(st, i), eval_at(st, i + 1)) else { return none };
    if before.depth < REVIEW_DEPTH.min(10) || after.depth < REVIEW_DEPTH.min(10) {
        return none;
    }
    let ply = &st.game.plies[i];
    let pos = st.game.position_at(i);
    let mover = pos.turn();
    let played_cp = -after.best_cp;
    let hist: Vec<String> = st.game.plies[..=i].iter().map(|p| p.uci.clone()).collect();
    let bal0 = game::material(&pos, mover) - game::material(&pos, !mover);
    let after_pos = st.game.position_at(i + 1);
    let reply: Vec<String> = after.pv.iter().take(2).cloned().collect();
    let sacrifice = !reply.is_empty() && balance_after(&after_pos, &reply, mover) <= bal0 - 2;
    let e = MoveEval {
        best_cp: before.best_cp.max(played_cp),
        second_cp: before.second_cp,
        played_cp,
        is_best: before.best.as_deref() == Some(ply.uci.as_str()),
        is_book: st.game.start_fen == game::START_FEN && bots::is_book(&hist),
        sacrifice,
        after_opponent_error: matches!(prev, Some(Class::Mistake) | Some(Class::Blunder)),
    };
    let best_san = before.best.as_ref().and_then(|b| {
        let m = game::parse_uci(&pos, b).ok()?;
        Some(shakmaty::san::San::from_move(&pos, &m).to_string())
    });
    Classified { class: Some(classify::classify(&e)), accuracy: Some(classify::move_accuracy(classify::win_loss(&e))), best_san }
}

fn snapshot(st: &State) -> String {
    let g = &st.game;
    let pos = g.position();
    let fen = game::fen_of(&pos);

    // legal moves: from -> [uci...]
    let mut legal: HashMap<String, Vec<String>> = HashMap::new();
    if !g.over() {
        for m in pos.legal_moves() {
            let u = game::uci_of(&m);
            legal.entry(u[..2].to_string()).or_default().push(u);
        }
    }

    // per-ply data, classification, graph, accuracy
    let mut plies = Vec::new();
    let mut prev = None;
    let mut acc: [Vec<f64>; 2] = [vec![], vec![]];
    let mut counts: [HashMap<String, u32>; 2] = [HashMap::new(), HashMap::new()];
    let mut moments = Vec::new();
    let mut graph = Vec::new();
    graph.push(eval_at(st, 0).map(|e| white_cp(&g.fen_at(0), e.best_cp)));
    for (i, p) in g.plies.iter().enumerate() {
        let c = classify_ply(st, i, prev);
        let side = game::idx(g.position_at(i).turn());
        if let Some(a) = c.accuracy {
            acc[side].push(a);
        }
        let name = c.class.map(|k| format!("{k:?}"));
        if let Some(n) = &name {
            *counts[side].entry(n.clone()).or_default() += 1;
        }
        if matches!(c.class, Some(Class::Brilliant | Class::Great | Class::Miss | Class::Mistake | Class::Blunder)) {
            moments.push(json!({"ply": i, "san": p.san, "class": name, "best": c.best_san}));
        }
        let after = eval_at(st, i + 1);
        let cpw = after.as_ref().map(|e| white_cp(&p.fen, e.best_cp));
        graph.push(cpw);
        plies.push(json!({
            "uci": p.uci, "san": p.san, "fen": p.fen, "capture": p.capture, "castle": p.castle,
            "check": p.check, "class": name, "best": c.best_san, "cp": cpw, "clock": p.clock_ms,
        }));
        prev = c.class;
    }

    // captured pieces: what each side lost since the game's own start position (an
    // imported FEN starts with nothing captured; counting against a full set showed 15
    // "captures" in K+P v K, QA 2026-12-07). A promoted pawn does not count as lost.
    let board = pos.board();
    let start_pos = g.start_pos();
    let start_board = start_pos.board();
    let missing = |c: Color| {
        let mut v = Vec::new();
        for ch in ['p', 'n', 'b', 'r', 'q'] {
            let role = Role::from_char(ch).unwrap();
            let n = (start_board.by_role(role) & start_board.by_color(c)).count();
            let have = (board.by_role(role) & board.by_color(c)).count();
            for _ in have..n {
                v.push(ch.to_string());
            }
        }
        v
    };
    let mat = game::material(&pos, Color::White) - game::material(&pos, Color::Black);

    // live eval: current position, white's view
    let live = st.live.as_ref().filter(|(f, _)| *f == fen).map(|(_, e)| e.clone()).or_else(|| eval_at(st, g.plies.len()).map(|e| e.into_owned()));
    let live_json = live.as_ref().map(|e| {
        json!({"cp": white_cp(&fen, e.best_cp), "mate": e.mate.map(|m| if fen.split(' ').nth(1) == Some("b") { -m } else { m }),
               "depth": e.depth, "best": e.best})
    });
    let hint = if st.hint { live.as_ref().and_then(|e| e.best.clone()).filter(|_| live.as_ref().unwrap().depth >= 8) } else { None };

    let check_sq = if pos.is_check() {
        pos.board().king_of(pos.turn()).map(|s: Square| s.to_string())
    } else {
        None
    };
    let (wn, bn) = names(g);
    let running = if g.timed() && !g.over() && !g.plies.is_empty() { Some(if pos.turn() == Color::White { "w" } else { "b" }) } else { None };
    let elapsed = st.turn_started.elapsed().as_millis() as u64;
    let analysed = (0..=g.plies.len()).all(|i| eval_at(st, i).is_some_and(|e| e.depth >= REVIEW_DEPTH));

    json!({
        "type": "state",
        "fen": fen,
        "startFen": g.start_fen,
        "turn": if pos.turn() == Color::White { "w" } else { "b" },
        "plies": plies,
        "legal": legal,
        "check": check_sq,
        "result": g.result,
        "termination": g.termination,
        "settings": g.settings,
        "names": [wn, bn],
        "humanTurn": human_turn(st) && !g.over(),
        "botThinking": st.bot_thinking,
        "canRedo": !g.redo.is_empty(),
        "captured": {"byWhite": missing(Color::Black), "byBlack": missing(Color::White)},
        "material": mat,
        "clocks": [g.clocks_ms[0].saturating_sub(if running == Some("w") { elapsed } else { 0 }),
                   g.clocks_ms[1].saturating_sub(if running == Some("b") { elapsed } else { 0 })],
        "running": running,
        "eval": live_json,
        "hint": hint,
        "graph": graph,
        "review": {
            "complete": analysed,
            "accuracy": [classify::side_accuracy(&acc[0]), classify::side_accuracy(&acc[1])],
            "counts": counts,
            "moments": moments,
        },
        "bots": bots::BOTS,
        "engine": st.engine_path.is_some(),
        "notice": st.notice,
    })
    .to_string()
}

// ---------------------------------------------------------------- workers

/// Background analysis: the current position deep (live bar), then every ply of the game
/// at review depth with MultiPV 2 (classification). Results are cached by FEN.
fn analyst(shared: Shared) {
    let mut engine: Option<uci::Engine> = None;
    let (m, cv) = &*shared;
    loop {
        // pick work
        let job = {
            let mut st = m.lock().unwrap();
            loop {
                if st.last_cmd.elapsed() > ENGINE_IDLE || st.clients.is_empty() {
                    engine = None; // kill when idle
                }
                if st.clients.is_empty() && st.last_client.elapsed() > SERVER_IDLE {
                    std::process::exit(0);
                }
                if st.engine_path.is_some() && !st.clients.is_empty() && st.last_cmd.elapsed() < ENGINE_IDLE {
                    let n = st.game.plies.len();
                    let cur = st.game.fen_at(n);
                    let terminal = st.game.position().legal_moves().is_empty();
                    let cur_depth = st.evals.get(&cur).map_or(0, |e| e.depth);
                    if !terminal && cur_depth < REVIEW_DEPTH {
                        break Some((cur, REVIEW_DEPTH, false, st.gen));
                    }
                    // newest first, so the last move is classified before old ones
                    let missing = (0..n).rev().map(|i| st.game.fen_at(i)).find(|f| st.evals.get(f).map_or(0, |e| e.depth) < REVIEW_DEPTH);
                    if let Some(f) = missing {
                        break Some((f, REVIEW_DEPTH, false, st.gen));
                    }
                    if !terminal && cur_depth < LIVE_DEPTH {
                        break Some((cur, LIVE_DEPTH, true, st.gen));
                    }
                }
                st = cv.wait_timeout(st, Duration::from_secs(2)).unwrap().0;
            }
        };
        let Some((fen, depth, live, gen)) = job else { continue };
        if engine.is_none() {
            let path = m.lock().unwrap().engine_path.clone().unwrap();
            engine = uci::Engine::spawn(&path).ok();
            if engine.is_none() {
                m.lock().unwrap().engine_path = None;
                continue;
            }
        }
        let e = engine.as_mut().unwrap();
        let mut last_push = Instant::now();
        let stm_black = fen.split(' ').nth(1) == Some("b");
        let _ = stm_black;
        let r = e.search(
            &fen,
            &format!("depth {depth}"),
            2,
            |info| {
                if live && info.multipv == 1 && info.depth >= 8 && last_push.elapsed() > Duration::from_millis(250) {
                    last_push = Instant::now();
                    let mut st = m.lock().unwrap();
                    let pe = to_eval(info, None, info.pv.first().cloned());
                    st.live = Some((fen.clone(), pe));
                    broadcast(&mut st);
                }
            },
            || m.lock().map(|st| live && st.gen != gen).unwrap_or(true),
        );
        let Ok(r) = r else {
            engine = None;
            continue;
        };
        let mut st = m.lock().unwrap();
        if let Some(l1) = r.lines.first() {
            let second = r.lines.get(1).map(|l| l.score.as_cp());
            let pe = to_eval(l1, second, r.best.clone());
            let completed = !live || st.gen == gen;
            if completed {
                st.evals.insert(fen.clone(), pe.clone());
            }
            if live {
                st.live = Some((fen.clone(), pe));
            }
        } else {
            // no legal moves or no output: mark so we do not loop
            st.evals.insert(fen.clone(), PosEval { best: None, best_cp: 0, second_cp: None, mate: None, pv: vec![], depth: 99 });
        }
        broadcast(&mut st);
    }
}

fn to_eval(info: &uci::Info, second: Option<i32>, best: Option<String>) -> PosEval {
    PosEval {
        best,
        best_cp: info.score.as_cp(),
        second_cp: second,
        mate: match info.score { uci::Score::Mate(m) => Some(m), _ => None },
        pv: info.pv.clone(),
        depth: info.depth,
    }
}

/// Plays the bot's moves: book line first, then Stockfish at the persona's strength with
/// softmax sampling over MultiPV candidates.
fn bot_worker(shared: Shared) {
    let mut engine: Option<uci::Engine> = None;
    let mut configured_for = String::new();
    let (m, cv) = &*shared;
    let mut seed = now_ms();
    loop {
        let job = {
            let mut st = m.lock().unwrap();
            loop {
                if st.last_cmd.elapsed() > ENGINE_IDLE || st.clients.is_empty() {
                    engine = None;
                    configured_for.clear();
                }
                let g = &st.game;
                if g.settings.mode == "bot" && !g.over() && !human_turn(&st) && st.engine_path.is_some() {
                    let job = (g.fen_at(g.plies.len()), g.uci_history(), g.settings.bot.clone(), st.gen);
                    st.bot_thinking = true;
                    break job;
                }
                st = cv.wait_timeout(st, Duration::from_secs(2)).unwrap().0;
            }
        };
        let (fen, hist, bot_id, gen) = job;
        let bot = bots::bot(&bot_id);
        let started = Instant::now();
        let mut choice = if m.lock().unwrap().game.start_fen == game::START_FEN { bots::book_move(bot, &hist) } else { None };
        if choice.is_none() {
            if engine.is_none() {
                let path = m.lock().unwrap().engine_path.clone().unwrap();
                engine = uci::Engine::spawn(&path).ok();
                configured_for.clear();
            }
            if let Some(e) = engine.as_mut() {
                let s = bots::strength(bot.elo);
                if configured_for != bot.id {
                    for (k, v) in &s.options {
                        let _ = e.set_option(k, v);
                    }
                    let _ = e.ready();
                    configured_for = bot.id.to_string();
                }
                let r = e.search(&fen, &s.limit, s.multipv, |_| {}, || m.lock().map(|st| st.gen != gen).unwrap_or(true));
                match r {
                    Ok(r) => choice = pick(&r, bot, &mut seed),
                    Err(_) => engine = None,
                }
            }
        }
        // low-rated personas blunder: sometimes a random legal move instead
        if choice.is_some() && bots::blunder_rate(bot.elo) > 0.0 {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            if (seed % 10_000) as f64 / 10_000.0 < bots::blunder_rate(bot.elo) {
                let legal: Vec<String> = m.lock().unwrap().game.position().legal_moves().iter().map(game::uci_of).collect();
                if !legal.is_empty() {
                    choice = Some(legal[(seed / 10_000) as usize % legal.len()].clone());
                }
            }
        }
        // never answer instantly: it looks broken and premoves need a beat
        let min = Duration::from_millis(500);
        if started.elapsed() < min {
            std::thread::sleep(min - started.elapsed());
        }
        let mut st = m.lock().unwrap();
        st.bot_thinking = false;
        if st.gen != gen {
            continue;
        }
        match choice {
            Some(u) => {
                if play_move(&shared, &mut st, &u).is_err() {
                    st.notice = format!("bot move {u} rejected");
                    broadcast(&mut st);
                    drop(st);
                    std::thread::sleep(Duration::from_secs(1));
                }
            }
            None => {
                broadcast(&mut st);
                drop(st);
                std::thread::sleep(Duration::from_secs(1));
            }
        }
    }
}

fn pick(r: &uci::SearchResult, bot: &bots::Bot, seed: &mut u64) -> Option<String> {
    if bot.temperature <= 0.0 || r.lines.len() < 2 {
        return r.best.clone();
    }
    let top = r.lines.iter().map(|l| l.score.as_cp()).max().unwrap_or(0);
    let weights: Vec<f64> = r
        .lines
        .iter()
        .map(|l| {
            let mut cp = l.score.as_cp() as f64;
            // aggressive bots like keeping material and the initiative: prefer captures
            // and checks in the PV slightly (cheap proxy for contempt)
            if bot.aggression > 0 && l.pv.len() > 1 {
                cp += bot.aggression as f64 * 0.5;
            }
            ((cp - top as f64) / bot.temperature).exp()
        })
        .collect();
    let sum: f64 = weights.iter().sum();
    // xorshift
    *seed ^= *seed << 13;
    *seed ^= *seed >> 7;
    *seed ^= *seed << 17;
    let mut x = (*seed % 1_000_000) as f64 / 1_000_000.0 * sum;
    for (w, l) in weights.iter().zip(&r.lines) {
        if x < *w {
            return l.pv.first().cloned().or_else(|| r.best.clone());
        }
        x -= w;
    }
    r.best.clone()
}

/// Flags on time and keeps clients' clocks in sync once a second.
fn ticker(shared: Shared) {
    let (m, _) = &*shared;
    loop {
        std::thread::sleep(Duration::from_millis(200));
        let mut st = m.lock().unwrap();
        if !st.game.timed() || st.game.over() || st.game.plies.is_empty() || st.clients.is_empty() {
            continue;
        }
        let turn = st.game.position().turn();
        let left = st.game.clocks_ms[game::idx(turn)].saturating_sub(st.turn_started.elapsed().as_millis() as u64);
        if left == 0 {
            let i = game::idx(turn);
            st.game.clocks_ms[i] = 0;
            let r = if turn == Color::White { "0-1" } else { "1-0" };
            st.game.finish(r, "time");
            changed(&shared, &mut st);
        }
    }
}

#[cfg(test)]
mod capture_tests {
    use super::*;
    #[test]
    fn imported_fen_starts_with_nothing_captured() {
        let g = game::Game::new(game::Settings::default(), Some("8/8/8/4k3/8/8/4P3/4K3 w - - 0 1")).unwrap();
        let start = g.start_pos();
        let now = g.position();
        let lost = |c: Color| {
            ['p', 'n', 'b', 'r', 'q'].iter().map(|ch| {
                let r = Role::from_char(*ch).unwrap();
                (start.board().by_role(r) & start.board().by_color(c)).count()
                    .saturating_sub((now.board().by_role(r) & now.board().by_color(c)).count())
            }).sum::<usize>()
        };
        assert_eq!(lost(Color::White) + lost(Color::Black), 0);
    }
}
