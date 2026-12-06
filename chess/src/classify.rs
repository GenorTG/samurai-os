// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Move classification (chess.com style) from engine evaluations through a win-probability
//! model, and per-side accuracy. Pure functions: the thresholds are unit-tested.

use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum Class {
    Brilliant,
    Great,
    Best,
    Excellent,
    Good,
    Book,
    Inaccuracy,
    Mistake,
    Blunder,
    Miss,
}

/// Win probability (0..100) for the side whose centipawn score this is. Same logistic
/// curve lichess fits to its game database.
pub fn win_pct(cp: i32) -> f64 {
    let cp = cp.clamp(-4000, 4000) as f64;
    50.0 + 50.0 * (2.0 / (1.0 + (-0.003_682_08 * cp).exp()) - 1.0)
}

/// Accuracy of one move from the win-probability it gave away (lichess formula).
pub fn move_accuracy(win_loss: f64) -> f64 {
    (103.166_8 * (-0.043_54 * win_loss.max(0.0)).exp() - 3.166_9).clamp(0.0, 100.0)
}

/// Side accuracy: blend of arithmetic and harmonic means, so one blunder costs more
/// than a plain average would show.
pub fn side_accuracy(moves: &[f64]) -> Option<f64> {
    if moves.is_empty() {
        return None;
    }
    let n = moves.len() as f64;
    let mean = moves.iter().sum::<f64>() / n;
    let harm = n / moves.iter().map(|a| 1.0 / a.max(1.0)).sum::<f64>();
    Some(((mean + harm) / 2.0).clamp(0.0, 100.0))
}

/// Everything known about one move, all scores from the mover's point of view.
#[derive(Debug, Clone, Copy)]
pub struct MoveEval {
    /// Score of the engine's best move in the position before the move.
    pub best_cp: i32,
    /// Score of the engine's second choice there, if there was one.
    pub second_cp: Option<i32>,
    /// Score after the move that was played.
    pub played_cp: i32,
    /// The played move is the engine's first choice.
    pub is_best: bool,
    /// Still inside the opening book.
    pub is_book: bool,
    /// The move gives up material the opponent can take (at least a minor's worth net).
    pub sacrifice: bool,
    /// The opponent's previous move was a Mistake or Blunder (a chance to punish it).
    pub after_opponent_error: bool,
}

pub const EXCELLENT_MAX: f64 = 2.0;
pub const GOOD_MAX: f64 = 5.0;
pub const INACCURACY_MAX: f64 = 10.0;
pub const MISTAKE_MAX: f64 = 20.0;
/// Second-best has to be this much worse for the best move to count as "Great" (only move).
pub const GREAT_GAP: f64 = 10.0;

/// Win-probability the move gave away (>= 0).
pub fn win_loss(e: &MoveEval) -> f64 {
    (win_pct(e.best_cp) - win_pct(e.played_cp)).max(0.0)
}

pub fn classify(e: &MoveEval) -> Class {
    if e.is_book {
        return Class::Book;
    }
    let loss = win_loss(e);
    let wp_best = win_pct(e.best_cp);
    let wp_played = win_pct(e.played_cp);
    if e.is_best || loss < 1.0 {
        // a sound sacrifice that keeps the game at least balanced, and that was not
        // simply "anything wins" already
        if e.sacrifice && wp_played >= 50.0 && wp_best < 97.0 {
            return Class::Brilliant;
        }
        if let Some(s) = e.second_cp {
            if wp_best - win_pct(s) >= GREAT_GAP && wp_played >= 35.0 {
                return Class::Great;
            }
        }
        return Class::Best;
    }
    // the opponent erred, the winning reply existed, and it was not played
    if e.after_opponent_error && loss >= GOOD_MAX && wp_best >= 60.0 && wp_played < 60.0 {
        return Class::Miss;
    }
    if loss < EXCELLENT_MAX {
        Class::Excellent
    } else if loss < GOOD_MAX {
        Class::Good
    } else if loss < INACCURACY_MAX {
        Class::Inaccuracy
    } else if loss < MISTAKE_MAX {
        Class::Mistake
    } else {
        Class::Blunder
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ev(best: i32, played: i32) -> MoveEval {
        MoveEval {
            best_cp: best,
            second_cp: None,
            played_cp: played,
            is_best: false,
            is_book: false,
            sacrifice: false,
            after_opponent_error: false,
        }
    }

    #[test]
    fn win_pct_shape() {
        assert!((win_pct(0) - 50.0).abs() < 1e-9);
        assert!(win_pct(300) > 74.0 && win_pct(300) < 76.0);
        assert!((win_pct(200) + win_pct(-200) - 100.0).abs() < 1e-9);
        assert!(win_pct(10_000) > 99.0);
    }

    #[test]
    fn thresholds() {
        // ~0 loss is Best
        assert_eq!(classify(&ev(30, 28)), Class::Best);
        assert_eq!(classify(&ev(30, 0)), Class::Good); // 2.76% given away
        // pick exact losses through the curve
        let at = |loss: f64| {
            // find a played cp giving `loss` from 0cp best
            let mut cp = 0;
            while 50.0 - win_pct(cp) < loss {
                cp -= 1;
            }
            classify(&ev(0, cp))
        };
        assert_eq!(at(1.5), Class::Excellent);
        assert_eq!(at(3.0), Class::Good);
        assert_eq!(at(7.0), Class::Inaccuracy);
        assert_eq!(at(15.0), Class::Mistake);
        assert_eq!(at(25.0), Class::Blunder);
    }

    #[test]
    fn winning_positions_are_forgiving() {
        // +900 -> +700 still a near-certain win: only a small win% loss
        assert!(matches!(classify(&ev(900, 700)), Class::Excellent | Class::Good));
        // +100 -> -300: a blunder
        assert_eq!(classify(&ev(100, -300)), Class::Blunder);
        // mate thrown away for a draw
        assert_eq!(classify(&ev(9990, 0)), Class::Blunder);
    }

    #[test]
    fn great_brilliant_book_miss() {
        let mut e = ev(50, 50);
        e.is_best = true;
        assert_eq!(classify(&e), Class::Best);
        e.second_cp = Some(-150);
        assert_eq!(classify(&e), Class::Great);
        e.sacrifice = true;
        assert_eq!(classify(&e), Class::Brilliant);
        // a sacrifice that loses is not brilliant
        let mut bad = ev(-200, -200);
        bad.is_best = true;
        bad.sacrifice = true;
        assert_eq!(classify(&bad), Class::Best);
        let mut b = ev(0, -500);
        b.is_book = true;
        assert_eq!(classify(&b), Class::Book);
        let mut m = ev(400, 20);
        m.after_opponent_error = true;
        assert_eq!(classify(&m), Class::Miss);
    }

    #[test]
    fn accuracy() {
        assert!(move_accuracy(0.0) > 99.9);
        // lichess: losing 20 win-% in one move is ~40 accuracy
        let a = move_accuracy(20.0);
        assert!((39.0..41.5).contains(&a), "{a}");
        let perfect = side_accuracy(&[100.0, 100.0, 100.0]).unwrap();
        assert!(perfect > 99.0);
        let one_blunder = side_accuracy(&[100.0, 100.0, 5.0]).unwrap();
        assert!(one_blunder < 50.0, "{one_blunder}");
        assert_eq!(side_accuracy(&[]), None);
    }
}
