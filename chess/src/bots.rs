// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Bot personas and the small opening book used both by bots and for "Book" moves.

use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
pub struct Bot {
    pub id: &'static str,
    pub name: &'static str,
    pub elo: u32,
    pub style: &'static str,
    /// Preferred first moves / replies, as UCI sequences tried in order.
    #[serde(skip)]
    pub openings: &'static [&'static str],
    /// Contempt-like taste for keeping pieces on (centipawns added to unbalanced lines).
    #[serde(skip)]
    pub aggression: i32,
    /// Softmax temperature over MultiPV candidates (cp); 0 = always the engine's choice.
    #[serde(skip)]
    pub temperature: f64,
}

pub const BOTS: &[Bot] = &[
    Bot { id: "pebble", name: "Pebble", elo: 400, style: "Beginner: hangs pieces, loves queen sorties",
          openings: &["e2e4 e7e5 d1h5", "a2a3"], aggression: 0, temperature: 220.0 },
    Bot { id: "kenji", name: "Kenji", elo: 800, style: "Casual: develops, misses tactics",
          openings: &["e2e4 e7e5 g1f3 b8c6 f1c4", "d2d4 d7d5"], aggression: 10, temperature: 120.0 },
    Bot { id: "hana", name: "Hana", elo: 1200, style: "Club player: solid Queen's Gambit, careful",
          openings: &["d2d4 d7d5 c2c4", "d2d4 g8f6 c2c4 e7e6"], aggression: 0, temperature: 60.0 },
    Bot { id: "ronin", name: "Ronin", elo: 1500, style: "Attacker: King's Gambit, sacrifices for initiative",
          openings: &["e2e4 e7e5 f2f4", "e2e4 c7c5 b1c3 b8c6 f2f4"], aggression: 40, temperature: 35.0 },
    Bot { id: "sensei", name: "Sensei", elo: 1800, style: "Positional: English, squeezes small edges",
          openings: &["c2c4 e7e5 b1c3", "c2c4 g8f6 b1c3"], aggression: -10, temperature: 18.0 },
    Bot { id: "shogun", name: "Shogun", elo: 2200, style: "Expert: Sicilian Najdorf, sharp and precise",
          openings: &["e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6"], aggression: 20, temperature: 8.0 },
    Bot { id: "oni", name: "Oni", elo: 2600, style: "Master: universal, punishes everything",
          openings: &[], aggression: 0, temperature: 3.0 },
    Bot { id: "kami", name: "Kami", elo: 3000, style: "Full-strength Stockfish",
          openings: &[], aggression: 0, temperature: 0.0 },
];

pub fn bot(id: &str) -> &'static Bot {
    BOTS.iter().find(|b| b.id == id).unwrap_or(&BOTS[1])
}

/// UCI options and search limit for a bot of this Elo. Stockfish's UCI_Elo floor is
/// 1320, so below it we use Skill Level plus shallow depth and wide candidate sampling.
pub struct Strength {
    pub options: Vec<(&'static str, String)>,
    pub limit: String,
    pub multipv: u32,
}

/// Chance that a sub-1300 bot plays a random legal move instead of a searched one.
/// Depth-1 search with sampling still never hangs a piece; real 400-800 players do,
/// often (measured: Pebble without this scored 92% accuracy, no mistakes, 2026-12-06).
pub fn blunder_rate(elo: u32) -> f64 {
    (1300.0 - elo as f64).max(0.0) / 900.0 * 0.25
}

pub fn strength(elo: u32) -> Strength {
    if elo >= 2900 {
        return Strength {
            options: vec![("UCI_LimitStrength", "false".into()), ("Skill Level", "20".into())],
            limit: "movetime 800".into(),
            multipv: 1,
        };
    }
    if elo >= 1320 {
        return Strength {
            options: vec![("UCI_LimitStrength", "true".into()), ("UCI_Elo", elo.to_string())],
            limit: "movetime 400".into(),
            multipv: 3,
        };
    }
    // 400 -> skill 0 depth 1, 1300 -> skill 5 depth 5
    let t = (elo.saturating_sub(400)) as f64 / 900.0;
    let skill = (t * 5.0).round() as u32;
    let depth = 1 + (t * 4.0).round() as u32;
    Strength {
        options: vec![("UCI_LimitStrength", "false".into()), ("Skill Level", skill.to_string())],
        limit: format!("depth {depth}"),
        multipv: 5,
    }
}

/// Well-known opening lines (UCI) for "Book" classification; a move is book when the
/// game so far is a prefix of one of these.
pub const BOOK: &[&str] = &[
    "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1 f8e7",
    "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 c2c3 g8f6 d2d4",
    "e2e4 e7e5 g1f3 b8c6 f1c4 g8f6 d2d3",
    "e2e4 e7e5 g1f3 b8c6 d2d4 e5d4 f3d4",
    "e2e4 e7e5 g1f3 g8f6 f3e5 d7d6 e5f3 f6e4",
    "e2e4 e7e5 f2f4 e5f4 g1f3",
    "e2e4 e7e5 b1c3 g8f6",
    "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6",
    "e2e4 c7c5 g1f3 b8c6 d2d4 c5d4 f3d4 g8f6 b1c3 e7e5",
    "e2e4 c7c5 g1f3 e7e6 d2d4 c5d4 f3d4",
    "e2e4 c7c5 b1c3 b8c6 f2f4",
    "e2e4 c7c5 c2c3 g8f6 e4e5 f6d5",
    "e2e4 e7e6 d2d4 d7d5 b1c3 g8f6",
    "e2e4 e7e6 d2d4 d7d5 e4e5 c7c5 c2c3",
    "e2e4 c7c6 d2d4 d7d5 b1c3 d5e4 c3e4 c8f5",
    "e2e4 c7c6 d2d4 d7d5 e4e5 c8f5",
    "e2e4 d7d5 e4d5 d8d5 b1c3 d5a5",
    "e2e4 d7d6 d2d4 g8f6 b1c3 g7g6",
    "e2e4 g7g6 d2d4 f8g7",
    "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 f8e7",
    "d2d4 d7d5 c2c4 c7c6 g1f3 g8f6 b1c3",
    "d2d4 d7d5 c2c4 d5c4 g1f3 g8f6 e2e3",
    "d2d4 d7d5 g1f3 g8f6 c1f4",
    "d2d4 d7d5 c1f4 g8f6 e2e3",
    "d2d4 g8f6 c2c4 e7e6 b1c3 f8b4",
    "d2d4 g8f6 c2c4 e7e6 g1f3 b7b6",
    "d2d4 g8f6 c2c4 g7g6 b1c3 f8g7 e2e4 d7d6",
    "d2d4 g8f6 c2c4 g7g6 b1c3 d7d5",
    "d2d4 g8f6 c2c4 c7c5 d4d5 b7b5",
    "d2d4 f7f5 c2c4 g8f6 g2g3",
    "c2c4 e7e5 b1c3 g8f6 g1f3 b8c6",
    "c2c4 g8f6 b1c3 e7e6",
    "c2c4 c7c5 g1f3",
    "g1f3 d7d5 g2g3 g8f6 f1g2",
    "g1f3 g8f6 c2c4",
];

/// Is `played` (UCI moves so far, the last one included) a prefix of a book line?
pub fn is_book(played: &[String]) -> bool {
    if played.is_empty() {
        return false;
    }
    BOOK.iter().any(|line| {
        let toks: Vec<&str> = line.split(' ').collect();
        toks.len() >= played.len() && toks.iter().zip(played).all(|(a, b)| *a == b.as_str())
    })
}

/// The bot's book move for this game prefix, if its repertoire has one.
pub fn book_move(bot: &Bot, played: &[String]) -> Option<String> {
    for line in bot.openings {
        let toks: Vec<&str> = line.split(' ').collect();
        if toks.len() > played.len() && toks.iter().zip(played).all(|(a, b)| *a == b.as_str()) {
            return Some(toks[played.len()].to_string());
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn book() {
        let p = |s: &str| s.split(' ').map(String::from).collect::<Vec<_>>();
        assert!(is_book(&p("e2e4 e7e5 g1f3")));
        assert!(!is_book(&p("e2e4 e7e5 g1f3 b8c6 a2a3")));
        assert_eq!(book_move(bot("ronin"), &p("e2e4 e7e5")), Some("f2f4".into()));
        assert_eq!(book_move(bot("ronin"), &p("d2d4")), None);
    }

    #[test]
    fn strength_ranges() {
        assert!(strength(400).limit.starts_with("depth 1"));
        assert!(strength(1500).options.iter().any(|(k, v)| *k == "UCI_Elo" && v == "1500"));
        assert_eq!(strength(3000).multipv, 1);
        assert!((blunder_rate(400) - 0.25).abs() < 1e-9);
        assert!(blunder_rate(800) > 0.1 && blunder_rate(800) < 0.2);
        assert_eq!(blunder_rate(1500), 0.0);
    }
}
