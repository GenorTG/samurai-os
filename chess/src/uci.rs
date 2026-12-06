// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Stockfish over UCI: a long-lived child process, line parsing, and a blocking
//! "search this position" call. One `Engine` per role (bot, analyst) so changing the
//! bot's strength never weakens the analysis.

use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::time::Duration;

/// Engine score from the side to move's point of view.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Score {
    Cp(i32),
    Mate(i32),
}

impl Score {
    /// Centipawns with mates mapped far outside any real evaluation (sign kept).
    pub fn as_cp(self) -> i32 {
        match self {
            Score::Cp(c) => c,
            Score::Mate(m) if m > 0 => 10_000 - m.min(100) * 10,
            Score::Mate(m) if m < 0 => -10_000 + (-m).min(100) * 10,
            // "mate 0": the side to move is mated
            Score::Mate(_) => -10_000,
        }
    }
    #[cfg(test)]
    pub fn negate(self) -> Score {
        match self {
            Score::Cp(c) => Score::Cp(-c),
            Score::Mate(m) => Score::Mate(-m),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Info {
    pub depth: u32,
    pub multipv: u32,
    pub score: Score,
    pub pv: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Line {
    Info(Info),
    BestMove(Option<String>),
    ReadyOk,
    UciOk,
    Other,
}

/// Parse one engine output line. `info` lines without a score (currmove, string) are Other.
pub fn parse_line(line: &str) -> Line {
    let mut it = line.split_whitespace();
    match it.next() {
        Some("readyok") => Line::ReadyOk,
        Some("uciok") => Line::UciOk,
        Some("bestmove") => {
            let m = it.next().filter(|m| *m != "(none)" && *m != "0000");
            Line::BestMove(m.map(str::to_owned))
        }
        Some("info") => {
            let toks: Vec<&str> = it.collect();
            let (mut depth, mut multipv, mut score, mut pv) = (0, 1, None, Vec::new());
            let mut i = 0;
            while i < toks.len() {
                match toks[i] {
                    "depth" => {
                        depth = toks.get(i + 1).and_then(|v| v.parse().ok()).unwrap_or(0);
                        i += 2;
                    }
                    "multipv" => {
                        multipv = toks.get(i + 1).and_then(|v| v.parse().ok()).unwrap_or(1);
                        i += 2;
                    }
                    "score" => {
                        let v = toks.get(i + 2).and_then(|v| v.parse().ok());
                        score = match (toks.get(i + 1), v) {
                            (Some(&"cp"), Some(v)) => Some(Score::Cp(v)),
                            (Some(&"mate"), Some(v)) => Some(Score::Mate(v)),
                            _ => None,
                        };
                        i += 3;
                        // lowerbound/upperbound: a fail-high/low, not a real score
                        if matches!(toks.get(i), Some(&"lowerbound") | Some(&"upperbound")) {
                            return Line::Other;
                        }
                    }
                    "pv" => {
                        pv = toks[i + 1..].iter().map(|s| s.to_string()).collect();
                        break;
                    }
                    "string" => return Line::Other,
                    _ => i += 1,
                }
            }
            match score {
                Some(score) => Line::Info(Info { depth, multipv, score, pv }),
                None => Line::Other,
            }
        }
        _ => Line::Other,
    }
}

/// Result of one search: best move and the deepest line per multipv slot.
#[derive(Debug, Clone, Default)]
pub struct SearchResult {
    pub best: Option<String>,
    pub lines: Vec<Info>, // index = multipv - 1
}

pub struct Engine {
    child: Child,
    stdin: ChildStdin,
    rx: Receiver<String>,
}

impl Engine {
    pub fn spawn(path: &str) -> std::io::Result<Engine> {
        let mut child = Command::new(path)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let stdin = child.stdin.take().expect("piped stdin");
        let stdout = child.stdout.take().expect("piped stdout");
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        let mut e = Engine { child, stdin, rx };
        e.send("uci")?;
        e.wait_for(|l| matches!(l, Line::UciOk), Duration::from_secs(10))?;
        e.set_option("Threads", "1")?;
        e.set_option("Hash", "32")?;
        e.ready()?;
        Ok(e)
    }

    pub fn send(&mut self, cmd: &str) -> std::io::Result<()> {
        writeln!(self.stdin, "{cmd}")?;
        self.stdin.flush()
    }

    pub fn set_option(&mut self, name: &str, value: &str) -> std::io::Result<()> {
        self.send(&format!("setoption name {name} value {value}"))
    }

    pub fn ready(&mut self) -> std::io::Result<()> {
        self.send("isready")?;
        self.wait_for(|l| matches!(l, Line::ReadyOk), Duration::from_secs(10))
    }

    fn wait_for(&mut self, f: impl Fn(&Line) -> bool, t: Duration) -> std::io::Result<()> {
        loop {
            match self.rx.recv_timeout(t) {
                Ok(l) if f(&parse_line(&l)) => return Ok(()),
                Ok(_) => {}
                Err(_) => return Err(std::io::Error::other("engine did not answer")),
            }
        }
    }

    /// Search `fen` with `go <limit>`; `on_info` sees every scored line (for a live eval
    /// bar); `stop()` returning true sends `stop` (the result is still collected).
    pub fn search(
        &mut self,
        fen: &str,
        limit: &str,
        multipv: u32,
        mut on_info: impl FnMut(&Info),
        stop: impl Fn() -> bool,
    ) -> std::io::Result<SearchResult> {
        self.set_option("MultiPV", &multipv.to_string())?;
        self.send(&format!("position fen {fen}"))?;
        self.send(&format!("go {limit}"))?;
        let mut res = SearchResult::default();
        let mut stopped = false;
        loop {
            match self.rx.recv_timeout(Duration::from_millis(50)) {
                Ok(l) => match parse_line(&l) {
                    Line::Info(info) => {
                        let k = info.multipv.max(1) as usize - 1;
                        if res.lines.len() <= k {
                            res.lines.resize(k + 1, info.clone());
                        }
                        on_info(&info);
                        res.lines[k] = info;
                    }
                    Line::BestMove(m) => {
                        res.best = m;
                        return Ok(res);
                    }
                    _ => {}
                },
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => {
                    return Err(std::io::Error::other("engine exited"));
                }
            }
            if !stopped && stop() {
                stopped = true;
                self.send("stop")?;
            }
        }
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        let _ = self.send("quit");
        std::thread::sleep(Duration::from_millis(30));
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// Stockfish's binary, or None (the widget then says how to install it).
pub fn find_stockfish() -> Option<String> {
    if let Ok(p) = std::env::var("SAMURAI_CHESS_ENGINE") {
        return Some(p);
    }
    // the user unit's PATH has no ~/.local/bin; a hand-installed engine lives there
    let home = std::env::var("HOME").unwrap_or_default();
    let path = std::env::var("PATH").unwrap_or_else(|_| "/usr/bin".into());
    path.split(':')
        .map(String::from)
        // [samurai]'s samurai-stockfish first: Arch has Stockfish only in the AUR
        .chain(["/usr/lib/samurai/stockfish".into(), "/usr/bin".into(), "/usr/games".into(), format!("{home}/.local/bin")])
        .map(|d| format!("{d}/stockfish"))
        .find(|p| std::path::Path::new(p).is_file())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cp_info() {
        let l = parse_line("info depth 18 seldepth 25 multipv 2 score cp -34 nodes 1 nps 2 hashfull 3 tbhits 0 time 10 pv e7e5 g1f3 b8c6");
        assert_eq!(
            l,
            Line::Info(Info { depth: 18, multipv: 2, score: Score::Cp(-34), pv: vec!["e7e5".into(), "g1f3".into(), "b8c6".into()] })
        );
    }

    #[test]
    fn parses_mate_and_bounds() {
        match parse_line("info depth 5 score mate -3 pv h7h8") {
            Line::Info(i) => {
                assert_eq!(i.score, Score::Mate(-3));
                assert_eq!(i.multipv, 1);
                assert!(i.score.as_cp() < -9000);
            }
            l => panic!("{l:?}"),
        }
        assert_eq!(parse_line("info depth 9 score cp 20 lowerbound nodes 4 pv e2e4"), Line::Other);
        assert_eq!(parse_line("info depth 9 currmove e2e4 currmovenumber 1"), Line::Other);
        assert_eq!(parse_line("info string NNUE evaluation using nn.nnue"), Line::Other);
    }

    #[test]
    fn parses_bestmove() {
        assert_eq!(parse_line("bestmove e2e4 ponder e7e5"), Line::BestMove(Some("e2e4".into())));
        assert_eq!(parse_line("bestmove (none)"), Line::BestMove(None));
        assert_eq!(parse_line("readyok"), Line::ReadyOk);
        assert_eq!(parse_line("uciok"), Line::UciOk);
    }

    #[test]
    fn mate_ordering() {
        assert!(Score::Mate(1).as_cp() > Score::Mate(5).as_cp());
        assert!(Score::Mate(5).as_cp() > Score::Cp(2000).as_cp());
        assert_eq!(Score::Mate(2).negate(), Score::Mate(-2));
    }
}
