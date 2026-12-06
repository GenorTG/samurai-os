// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Game state on top of shakmaty: move history with SAN/UCI/FEN per ply, undo/redo,
//! clocks, result, PGN export/import and the saved-game file.

use serde::{Deserialize, Serialize};
use shakmaty::fen::Fen;
use shakmaty::san::{San, SanPlus};
use shakmaty::uci::UciMove;
use shakmaty::{CastlingMode, Chess, Color, EnPassantMode, Move, Position, Role};

pub const START_FEN: &str = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Ply {
    pub uci: String,
    pub san: String,
    /// FEN after this move.
    pub fen: String,
    pub capture: bool,
    pub castle: bool,
    pub check: bool,
    /// Milliseconds the mover had left after the move (time controls only).
    #[serde(default)]
    pub clock_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Settings {
    /// "bot" or "human" (pass and play)
    pub mode: String,
    pub bot: String,
    /// The human's side when playing a bot: "white" | "black"
    pub side: String,
    /// Base minutes (0 = no clock) and increment seconds.
    pub base_min: f64,
    pub inc_s: u32,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { mode: "bot".into(), bot: "kenji".into(), side: "white".into(), base_min: 0.0, inc_s: 0 }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Game {
    pub start_fen: String,
    pub plies: Vec<Ply>,
    /// Plies taken back and available to redo (last = next to redo).
    pub redo: Vec<Ply>,
    pub settings: Settings,
    /// "*", "1-0", "0-1", "1/2-1/2"
    pub result: String,
    pub termination: String,
    pub clocks_ms: [u64; 2], // [white, black]
}

pub fn parse_fen(fen: &str) -> Result<Chess, String> {
    let f: Fen = fen.parse().map_err(|e| format!("bad FEN: {e}"))?;
    f.into_position(CastlingMode::Standard).map_err(|e| format!("illegal position: {e}"))
}

pub fn fen_of(pos: &Chess) -> String {
    Fen::from_position(pos.clone(), EnPassantMode::Legal).to_string()
}

pub fn uci_of(m: &Move) -> String {
    UciMove::from_move(m, CastlingMode::Standard).to_string()
}

pub fn parse_uci(pos: &Chess, uci: &str) -> Result<Move, String> {
    let u: UciMove = uci.parse().map_err(|_| format!("bad move {uci}"))?;
    u.to_move(pos).map_err(|_| format!("illegal move {uci}"))
}

/// Material in pawns for one colour (P1 N3 B3 R5 Q9).
pub fn material(pos: &Chess, c: Color) -> i32 {
    let b = pos.board();
    let n = |r: Role| (b.by_role(r) & b.by_color(c)).count() as i32;
    n(Role::Pawn) + 3 * n(Role::Knight) + 3 * n(Role::Bishop) + 5 * n(Role::Rook) + 9 * n(Role::Queen)
}

impl Game {
    pub fn new(settings: Settings, start_fen: Option<&str>) -> Result<Game, String> {
        let fen = start_fen.unwrap_or(START_FEN).to_string();
        let pos = parse_fen(&fen)?;
        let ms = (settings.base_min * 60_000.0) as u64;
        let mut g = Game {
            start_fen: fen_of(&pos),
            plies: vec![],
            redo: vec![],
            settings,
            result: "*".into(),
            termination: String::new(),
            clocks_ms: [ms, ms],
        };
        g.update_result();
        Ok(g)
    }

    pub fn start_pos(&self) -> Chess {
        parse_fen(&self.start_fen).unwrap_or_default()
    }

    pub fn position(&self) -> Chess {
        match self.plies.last() {
            Some(p) => parse_fen(&p.fen).unwrap_or_default(),
            None => self.start_pos(),
        }
    }

    /// Position before ply `i` (0 = start).
    pub fn position_at(&self, i: usize) -> Chess {
        if i == 0 { self.start_pos() } else { parse_fen(&self.plies[i - 1].fen).unwrap_or_default() }
    }

    pub fn fen_at(&self, i: usize) -> String {
        if i == 0 { self.start_fen.clone() } else { self.plies[i - 1].fen.clone() }
    }

    pub fn timed(&self) -> bool {
        self.settings.base_min > 0.0
    }

    pub fn over(&self) -> bool {
        self.result != "*"
    }

    pub fn uci_history(&self) -> Vec<String> {
        self.plies.iter().map(|p| p.uci.clone()).collect()
    }

    /// Play a move given in UCI; replaying the next redo move keeps the rest of redo.
    pub fn play(&mut self, uci: &str) -> Result<(), String> {
        if self.over() {
            return Err("game over".into());
        }
        let pos = self.position();
        let m = parse_uci(&pos, uci)?;
        let san = SanPlus::from_move(pos.clone(), &m);
        let capture = m.is_capture();
        let castle = m.is_castle();
        let next = pos.play(&m).map_err(|_| "illegal move".to_string())?;
        // the server stamps the mover's remaining time after charging the clock
        let clock_ms = None;
        let ply = Ply { uci: uci_of(&m), san: san.to_string(), fen: fen_of(&next), capture, castle, check: next.is_check(), clock_ms };
        // redo continues only if the same move is replayed
        match self.redo.last() {
            Some(r) if r.uci == ply.uci => {
                self.redo.pop();
            }
            _ => self.redo.clear(),
        }
        self.plies.push(ply);
        self.update_result();
        Ok(())
    }

    pub fn undo(&mut self) -> bool {
        match self.plies.pop() {
            Some(p) => {
                self.redo.push(p);
                self.result = "*".into();
                self.termination.clear();
                self.update_result();
                true
            }
            None => false,
        }
    }

    pub fn redo_one(&mut self) -> bool {
        match self.redo.last().cloned() {
            Some(p) => self.play(&p.uci).is_ok(),
            None => false,
        }
    }

    pub fn finish(&mut self, result: &str, why: &str) {
        self.result = result.into();
        self.termination = why.into();
    }

    fn update_result(&mut self) {
        let pos = self.position();
        if pos.is_checkmate() {
            let r = if pos.turn() == Color::White { "0-1" } else { "1-0" };
            self.finish(r, "checkmate");
        } else if pos.is_stalemate() {
            self.finish("1/2-1/2", "stalemate");
        } else if pos.is_insufficient_material() {
            self.finish("1/2-1/2", "insufficient material");
        } else if pos.halfmoves() >= 100 {
            self.finish("1/2-1/2", "fifty-move rule");
        } else if self.repetitions() >= 3 {
            self.finish("1/2-1/2", "threefold repetition");
        }
    }

    fn repetitions(&self) -> usize {
        let key = |f: &str| f.split(' ').take(4).collect::<Vec<_>>().join(" ");
        let now = key(&self.fen_at(self.plies.len()));
        (0..=self.plies.len()).filter(|&i| key(&self.fen_at(i)) == now).count()
    }

    pub fn to_pgn(&self, white: &str, black: &str) -> String {
        let mut s = String::new();
        s += "[Event \"Samurai Chess\"]\n[Site \"Samurai desktop\"]\n";
        s += &format!("[White \"{white}\"]\n[Black \"{black}\"]\n[Result \"{}\"]\n", self.result);
        if self.start_fen != START_FEN {
            s += &format!("[SetUp \"1\"]\n[FEN \"{}\"]\n", self.start_fen);
        }
        if !self.termination.is_empty() {
            s += &format!("[Termination \"{}\"]\n", self.termination);
        }
        s += "\n";
        let start = self.start_pos();
        let mut num = start.fullmoves().get();
        let mut white_to_move = start.turn() == Color::White;
        let mut body = Vec::new();
        for (i, p) in self.plies.iter().enumerate() {
            if white_to_move {
                body.push(format!("{num}."));
            } else if i == 0 {
                body.push(format!("{num}..."));
            }
            body.push(p.san.clone());
            if !white_to_move {
                num += 1;
            }
            white_to_move = !white_to_move;
        }
        body.push(self.result.clone());
        // wrap at ~80 columns
        let mut line = String::new();
        for t in body {
            if line.len() + t.len() + 1 > 80 {
                s += line.trim_end();
                s += "\n";
                line.clear();
            }
            line += &t;
            line += " ";
        }
        s += line.trim_end();
        s += "\n";
        s
    }

    /// Import a PGN: tags (FEN), SAN moves; comments, NAGs and variations are skipped.
    pub fn from_pgn(pgn: &str, settings: Settings) -> Result<Game, String> {
        let mut fen = None;
        let mut result = None;
        let mut movetext = String::new();
        for line in pgn.lines() {
            let t = line.trim();
            if t.starts_with('[') {
                if let Some(v) = tag(t, "FEN") {
                    fen = Some(v);
                }
                if let Some(v) = tag(t, "Result") {
                    result = Some(v);
                }
            } else {
                movetext += t;
                movetext += " ";
            }
        }
        // strip {comments}, ;comments are rare in exports, (variations)
        let mut clean = String::new();
        let (mut brace, mut paren) = (false, 0);
        for c in movetext.chars() {
            match c {
                '{' => brace = true,
                '}' => brace = false,
                '(' if !brace => paren += 1,
                ')' if !brace => paren -= 1,
                _ if !brace && paren == 0 => clean.push(c),
                _ => {}
            }
        }
        let mut g = Game::new(settings, fen.as_deref())?;
        for tok in clean.split_whitespace() {
            let tok = tok.trim_start_matches(|c: char| c.is_ascii_digit() || c == '.');
            if tok.is_empty() || tok.starts_with('$') || matches!(tok, "*" | "1-0" | "0-1" | "1/2-1/2") {
                continue;
            }
            let pos = g.position();
            let san: San = tok.trim_end_matches(['+', '#', '!', '?']).parse().map_err(|_| format!("bad SAN {tok}"))?;
            let m = san.to_move(&pos).map_err(|_| format!("illegal move {tok}"))?;
            g.play(&uci_of(&m))?;
        }
        if let Some(r) = result {
            if !g.over() && r != "*" {
                g.finish(&r, "imported");
            }
        }
        g.redo.clear();
        Ok(g)
    }
}

pub fn idx(c: Color) -> usize {
    match c {
        Color::White => 0,
        Color::Black => 1,
    }
}

fn tag(line: &str, name: &str) -> Option<String> {
    let rest = line.strip_prefix('[')?.strip_prefix(name)?.trim_start();
    let v = rest.strip_prefix('"')?;
    Some(v[..v.find('"')?].to_string())
}

/// Save file: $XDG_STATE_HOME/samurai-chess/game.json (written atomically).
pub fn save_path() -> std::path::PathBuf {
    let base = std::env::var("XDG_STATE_HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|_| std::path::PathBuf::from(std::env::var("HOME").unwrap_or_default()).join(".local/state"));
    base.join("samurai-chess/game.json")
}

pub fn save<T: Serialize>(v: &T) -> std::io::Result<()> {
    let p = save_path();
    std::fs::create_dir_all(p.parent().unwrap())?;
    let tmp = p.with_extension("tmp");
    std::fs::write(&tmp, serde_json::to_vec(v)?)?;
    std::fs::rename(tmp, p)
}

pub fn load<T: for<'a> Deserialize<'a>>() -> Option<T> {
    serde_json::from_slice(&std::fs::read(save_path()).ok()?).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn play_all(g: &mut Game, moves: &str) {
        for m in moves.split(' ') {
            g.play(m).unwrap();
        }
    }

    #[test]
    fn pgn_round_trip() {
        let mut g = Game::new(Settings::default(), None).unwrap();
        play_all(&mut g, "e2e4 e7e5 g1f3 b8c6 f1c4 g8f6 f3g5 d7d5 e4d5 f6d5 g5f7 e8f7 d1f3 f7e6 b1c3 c6b4 e1g1");
        let pgn = g.to_pgn("Me", "Kenji");
        assert!(pgn.contains("1. e4 e5 2. Nf3 Nc6"), "{pgn}");
        assert!(pgn.contains("Nxf7 Kxf7"), "{pgn}");
        assert!(pgn.contains("O-O"), "{pgn}");
        let back = Game::from_pgn(&pgn, Settings::default()).unwrap();
        assert_eq!(back.uci_history(), g.uci_history());
        assert_eq!(back.position(), g.position());
        assert_eq!(back.to_pgn("Me", "Kenji"), pgn);
    }

    #[test]
    fn pgn_with_comments_fen_and_black_start() {
        let pgn = "[FEN \"4k3/8/8/8/8/8/4P3/4K3 b - - 0 1\"]\n[Result \"*\"]\n\n1... Kd7 {a comment} 2. e4 (2. e3 Kc6) Kc6 $1 *";
        let g = Game::from_pgn(pgn, Settings::default()).unwrap();
        assert_eq!(g.plies.len(), 3);
        let out = g.to_pgn("a", "b");
        assert!(out.contains("1... Kd7 2. e4 Kc6"), "{out}");
        assert!(out.contains("[SetUp \"1\"]"));
        let again = Game::from_pgn(&out, Settings::default()).unwrap();
        assert_eq!(again.uci_history(), g.uci_history());
    }

    #[test]
    fn undo_redo_and_mate() {
        let mut g = Game::new(Settings::default(), None).unwrap();
        play_all(&mut g, "f2f3 e7e5 g2g4");
        assert!(g.undo());
        assert_eq!(g.redo.len(), 1);
        assert!(g.redo_one());
        assert!(g.redo.is_empty());
        g.play("d8h4").unwrap();
        assert_eq!(g.result, "0-1");
        assert_eq!(g.termination, "checkmate");
        assert!(g.plies.last().unwrap().san.ends_with('#'));
        assert!(g.undo());
        assert_eq!(g.result, "*");
        // a different move clears redo
        g.play("a7a6").unwrap();
        assert!(g.redo.is_empty());
    }

    #[test]
    fn promotion_and_material() {
        let mut g = Game::new(Settings::default(), Some("8/P6k/8/8/8/8/8/K7 w - - 0 1")).unwrap();
        g.play("a7a8q").unwrap();
        assert_eq!(g.plies[0].san, "a8=Q");
        assert_eq!(material(&g.position(), Color::White), 9);
    }

    #[test]
    fn save_load() {
        let d = std::env::temp_dir().join(format!("chess-test-{}", std::process::id()));
        std::env::set_var("XDG_STATE_HOME", &d);
        let mut g = Game::new(Settings::default(), None).unwrap();
        g.play("e2e4").unwrap();
        save(&g).unwrap();
        let back: Game = load().unwrap();
        assert_eq!(back, g);
        let _ = std::fs::remove_dir_all(d);
    }
}
