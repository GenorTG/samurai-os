// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//! Resumable AI CLI sessions, read from each tool's own store (formats checked against
//! the installed versions on 2026-12-07):
//!
//! * Claude Code 2.1: `~/.claude/projects/<cwd, non-alphanumerics -> '-'>/<id>.jsonl`;
//!   lines carry `cwd`, `timestamp`, `type` (user/assistant/summary/custom-title/ai-title),
//!   `message.model`. Resume: `claude --resume <id>` in the project dir.
//! * Codex 0.174: `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`; first line
//!   `{"type":"session_meta","payload":{"id","cwd",...}}`, user text in `response_item`
//!   messages (`input_text`), model in `turn_context`. Resume: `codex resume <id>`.
//! * OpenCode 2.4: SQLite `~/.local/share/opencode/opencode.db`, table `session_v2`
//!   (title, directory, model, time_updated) + `session_message`. Resume:
//!   `opencode --session <id>`.
//!
//! Only a title snippet (80 chars, one line) leaves this module: never transcript text.

use serde::Serialize;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct AiSession {
    pub tool: String,
    pub id: String,
    pub title: String,
    pub dir: String,
    /// ms since epoch
    pub updated: u64,
    pub messages: u32,
    pub model: String,
    pub resume: Vec<String>,
}

pub fn snippet(s: &str) -> String {
    let one: String = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if one.chars().count() > 80 {
        one.chars().take(79).collect::<String>() + "…"
    } else {
        one
    }
}

fn iso_ms(s: &str) -> u64 {
    // 2026-12-07T01:02:03.456Z -> ms (UTC); enough for ordering and "ago"
    let b = s.as_bytes();
    if b.len() < 19 {
        return 0;
    }
    let n = |a: usize, l: usize| s.get(a..a + l).and_then(|x| x.parse::<i64>().ok()).unwrap_or(0);
    let (y, mo, d, h, mi, se) = (n(0, 4), n(5, 2), n(8, 2), n(11, 2), n(14, 2), n(17, 2));
    // days from civil (Howard Hinnant)
    let y2 = if mo <= 2 { y - 1 } else { y };
    let era = y2.div_euclid(400);
    let yoe = y2 - era * 400;
    let doy = (153 * (mo + if mo > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    let ms = s.get(20..23).and_then(|x| x.parse::<i64>().ok()).unwrap_or(0);
    ((days * 86400 + h * 3600 + mi * 60 + se) * 1000 + ms).max(0) as u64
}

fn text_of(v: &serde_json::Value) -> Option<String> {
    match v {
        serde_json::Value::String(s) => Some(s.clone()),
        serde_json::Value::Array(a) => a.iter().find_map(|p| {
            let t = p.get("type").and_then(|t| t.as_str()).unwrap_or("");
            if t == "text" || t == "input_text" {
                p.get("text").and_then(|x| x.as_str()).map(String::from)
            } else {
                None
            }
        }),
        _ => None,
    }
}

/// The text a person typed, not a tool result or an injected system reminder.
fn human(t: &str) -> bool {
    let t = t.trim_start();
    !(t.is_empty() || t.starts_with('<') || t.starts_with("Caveat:"))
}

pub fn claude_file(path: &Path) -> Option<AiSession> {
    let id = path.file_stem()?.to_str()?.to_string();
    let f = std::fs::File::open(path).ok()?;
    let (mut custom, mut ai, mut summary, mut first) = (None, None, None, None);
    let (mut cwd, mut model, mut updated, mut messages) = (String::new(), String::new(), 0u64, 0u32);
    for line in BufReader::new(f).lines().map_while(Result::ok) {
        let Ok(v) = serde_json::from_str::<serde_json::Value>(&line) else { continue };
        let ty = v.get("type").and_then(|t| t.as_str()).unwrap_or("");
        if let Some(ts) = v.get("timestamp").and_then(|t| t.as_str()) {
            updated = updated.max(iso_ms(ts));
        }
        if cwd.is_empty() {
            if let Some(c) = v.get("cwd").and_then(|c| c.as_str()) {
                cwd = c.to_string();
            }
        }
        match ty {
            "custom-title" => custom = v.get("customTitle").and_then(|x| x.as_str()).map(String::from),
            "ai-title" => ai = v.get("aiTitle").and_then(|x| x.as_str()).map(String::from),
            "summary" => summary = v.get("summary").and_then(|x| x.as_str()).map(String::from),
            "user" | "assistant" => {
                if v.get("isSidechain").and_then(|x| x.as_bool()) == Some(true) {
                    continue;
                }
                messages += 1;
                if ty == "assistant" {
                    if let Some(m) = v.pointer("/message/model").and_then(|x| x.as_str()) {
                        model = m.to_string();
                    }
                } else if first.is_none() {
                    first = v.pointer("/message/content").and_then(text_of).filter(|t| human(t));
                }
            }
            _ => {}
        }
    }
    if messages == 0 || cwd.is_empty() {
        return None;
    }
    let title = custom.or(ai).or(summary).or(first).unwrap_or_else(|| "(no prompt)".into());
    Some(AiSession {
        tool: "claude".into(),
        resume: vec!["claude".into(), "--resume".into(), id.clone()],
        id,
        title: snippet(&title),
        dir: cwd,
        updated,
        messages,
        model,
    })
}

pub fn codex_file(path: &Path) -> Option<AiSession> {
    let f = std::fs::File::open(path).ok()?;
    let (mut id, mut cwd, mut model, mut first) = (String::new(), String::new(), String::new(), None);
    let (mut updated, mut messages) = (0u64, 0u32);
    for line in BufReader::new(f).lines().map_while(Result::ok) {
        let Ok(v) = serde_json::from_str::<serde_json::Value>(&line) else { continue };
        if let Some(ts) = v.get("timestamp").and_then(|t| t.as_str()) {
            updated = updated.max(iso_ms(ts));
        }
        let p = v.get("payload").cloned().unwrap_or_default();
        match v.get("type").and_then(|t| t.as_str()).unwrap_or("") {
            "session_meta" => {
                id = p.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string();
                cwd = p.get("cwd").and_then(|x| x.as_str()).unwrap_or("").to_string();
            }
            "turn_context" => {
                if let Some(m) = p.get("model").and_then(|x| x.as_str()) {
                    model = m.to_string();
                }
            }
            "response_item" if p.get("type").and_then(|t| t.as_str()) == Some("message") => {
                let role = p.get("role").and_then(|r| r.as_str()).unwrap_or("");
                if role == "user" || role == "assistant" {
                    if role == "user" && first.is_none() {
                        first = p.get("content").and_then(text_of).filter(|t| human(t));
                    }
                    if role == "assistant" || first.is_some() {
                        messages += 1;
                    }
                }
            }
            _ => {}
        }
    }
    if id.is_empty() || cwd.is_empty() {
        return None;
    }
    Some(AiSession {
        tool: "codex".into(),
        resume: vec!["codex".into(), "resume".into(), id.clone()],
        id,
        title: snippet(&first.unwrap_or_else(|| "(no prompt)".into())),
        dir: cwd,
        updated,
        messages,
        model,
    })
}

pub fn opencode_db(db: &Path) -> Vec<AiSession> {
    use rusqlite::{Connection, OpenFlags};
    // The db is in WAL mode and this daemon's home is read-only (ProtectHome): a plain
    // read-only open must create -shm and fails. With no WAL content (OpenCode not
    // running) everything is in the main file: open it immutable. With a live WAL, the
    // existing -shm is read read-only (SQLite >= 3.22).
    let wal = db.with_extension("db-wal");
    let live = std::fs::metadata(&wal).map(|m| m.len() > 0).unwrap_or(false);
    let uri = format!("file:{}?mode=ro{}", db.display(), if live { "" } else { "&immutable=1" });
    let Ok(c) = Connection::open_with_flags(&uri, OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX | OpenFlags::SQLITE_OPEN_URI) else {
        return vec![];
    };
    let sql = "SELECT s.id, COALESCE(s.title,''), s.directory, s.time_updated, COALESCE(s.model,''), \
               (SELECT COUNT(*) FROM session_message m WHERE m.session_id = s.id) \
               FROM session_v2 s WHERE s.parent_id IS NULL AND s.time_archived IS NULL \
               ORDER BY s.time_updated DESC LIMIT 200";
    let Ok(mut st) = c.prepare(sql) else { return vec![] };
    let rows = st.query_map([], |r| {
        let id: String = r.get(0)?;
        let title: String = r.get(1)?;
        let model: String = r.get(4)?;
        // model is JSON ({"providerID":..,"modelID":..}) or plain text
        let model = serde_json::from_str::<serde_json::Value>(&model)
            .ok()
            .and_then(|v| v.get("modelID").and_then(|m| m.as_str()).map(String::from))
            .unwrap_or(model);
        Ok(AiSession {
            tool: "opencode".into(),
            resume: vec!["opencode".into(), "--session".into(), id.clone()],
            id,
            title: snippet(if title.is_empty() { "(untitled)" } else { &title }),
            dir: r.get(2)?,
            updated: r.get::<_, i64>(3)?.max(0) as u64,
            messages: r.get::<_, i64>(5)?.max(0) as u32,
            model,
        })
    });
    rows.map(|it| it.flatten().collect()).unwrap_or_default()
}

fn walk_jsonl(dir: &Path, depth: u32, out: &mut Vec<PathBuf>) {
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        let p = e.path();
        if p.is_dir() && depth > 0 {
            walk_jsonl(&p, depth - 1, out);
        } else if p.extension().is_some_and(|x| x == "jsonl") {
            out.push(p);
        }
    }
}

/// Newest mtime under the stores: the index is rebuilt only when it moves.
pub fn stamp(home: &str) -> u128 {
    let mut newest = 0u128;
    let mut files = Vec::new();
    walk_jsonl(&Path::new(home).join(".claude/projects"), 1, &mut files);
    walk_jsonl(&Path::new(home).join(".codex/sessions"), 3, &mut files);
    files.push(Path::new(home).join(".local/share/opencode/opencode.db-wal"));
    files.push(Path::new(home).join(".local/share/opencode/opencode.db"));
    for f in &files {
        if let Ok(t) = std::fs::metadata(f).and_then(|m| m.modified()) {
            let ms = t.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0);
            newest = newest.max(ms);
        }
    }
    newest ^ files.len() as u128
}

/// Per-file parse cache keyed by path, valid while (mtime, size) are unchanged: a growing
/// transcript is re-parsed, the other hundreds are not.
#[derive(Default)]
pub struct Cache {
    files: std::collections::HashMap<PathBuf, ((u128, u64), Option<AiSession>)>,
    db: Option<(Vec<(u128, u64)>, Vec<AiSession>)>,
    /// parse counter (tests)
    pub parses: usize,
}

fn sig(p: &Path) -> (u128, u64) {
    std::fs::metadata(p)
        .map(|m| {
            let ms = m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
            (ms, m.len())
        })
        .unwrap_or((0, 0))
}

impl Cache {
    fn file(&mut self, f: &Path, parse: fn(&Path) -> Option<AiSession>) -> Option<AiSession> {
        let s = sig(f);
        if let Some((old, v)) = self.files.get(f) {
            if *old == s {
                return v.clone();
            }
        }
        self.parses += 1;
        let v = parse(f);
        self.files.insert(f.to_path_buf(), (s, v.clone()));
        v
    }
}

pub fn scan(home: &str) -> Vec<AiSession> {
    scan_cached(home, &mut Cache::default())
}

pub fn scan_cached(home: &str, cache: &mut Cache) -> Vec<AiSession> {
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    let mut files = Vec::new();
    walk_jsonl(&Path::new(home).join(".claude/projects"), 1, &mut files);
    for f in &files {
        seen.insert(f.clone());
        out.extend(cache.file(f, claude_file));
    }
    let mut files = Vec::new();
    walk_jsonl(&Path::new(home).join(".codex/sessions"), 3, &mut files);
    for f in &files {
        seen.insert(f.clone());
        out.extend(cache.file(f, codex_file));
    }
    cache.files.retain(|k, _| seen.contains(k));
    let db = Path::new(home).join(".local/share/opencode/opencode.db");
    if db.exists() {
        let sigs = vec![sig(&db), sig(&db.with_extension("db-wal"))];
        match &cache.db {
            Some((s, v)) if *s == sigs => out.extend(v.iter().cloned()),
            _ => {
                let v = opencode_db(&db);
                out.extend(v.iter().cloned());
                cache.db = Some((sigs, v));
            }
        }
    }
    out.sort_by(|a, b| b.updated.cmp(&a.updated));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn claude_title_order_and_counts() {
        let d = std::env::temp_dir().join(format!("aisess-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        let f = d.join("abc.jsonl");
        std::fs::write(&f, concat!(
            r#"{"type":"user","cwd":"/home/u/p","timestamp":"2026-12-07T10:00:00.000Z","message":{"role":"user","content":"<system-reminder>x</system-reminder>"}}"#, "\n",
            r#"{"type":"user","cwd":"/home/u/p","timestamp":"2026-12-07T10:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":"fix the   login\nbug"}]}}"#, "\n",
            r#"{"type":"assistant","timestamp":"2026-12-07T10:00:05.000Z","message":{"role":"assistant","model":"claude-opus-5-5","content":[]}}"#, "\n",
            r#"{"type":"ai-title","aiTitle":"Login bug"}"#, "\n",
        )).unwrap();
        let s = claude_file(&f).unwrap();
        assert_eq!((s.title.as_str(), s.dir.as_str(), s.model.as_str(), s.messages), ("Login bug", "/home/u/p", "claude-opus-5-5", 3));
        assert_eq!(s.resume, vec!["claude", "--resume", "abc"]);
        assert_eq!(iso_ms("1970-01-01T00:00:01.500Z"), 1500);
        std::fs::remove_dir_all(&d).ok();
    }

    #[test]
    fn codex_meta_and_first_prompt() {
        let d = std::env::temp_dir().join(format!("codexsess-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        let f = d.join("rollout-x.jsonl");
        std::fs::write(&f, concat!(
            r#"{"timestamp":"2026-12-07T09:00:00.000Z","type":"session_meta","payload":{"id":"u-1","cwd":"/w"}}"#, "\n",
            r#"{"timestamp":"2026-12-07T09:00:01.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>e</environment_context>"}]}}"#, "\n",
            r#"{"timestamp":"2026-12-07T09:00:02.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"add tests"}]}}"#, "\n",
            r#"{"timestamp":"2026-12-07T09:00:03.000Z","type":"turn_context","payload":{"model":"gpt-6-codex"}}"#, "\n",
        )).unwrap();
        let s = codex_file(&f).unwrap();
        assert_eq!((s.id.as_str(), s.title.as_str(), s.dir.as_str(), s.model.as_str()), ("u-1", "add tests", "/w", "gpt-6-codex"));
        std::fs::remove_dir_all(&d).ok();
    }

    #[test]
    fn unchanged_files_are_not_reparsed() {
        let d = std::env::temp_dir().join(format!("aicache-{}", std::process::id()));
        let pd = d.join(".claude/projects/p");
        std::fs::create_dir_all(&pd).unwrap();
        for n in ["a", "b"] {
            std::fs::write(pd.join(format!("{n}.jsonl")), format!("{{\"type\":\"ai-title\",\"aiTitle\":\"{n}\",\"cwd\":\"/x\"}}\n")).unwrap();
        }
        let mut c = Cache::default();
        let h = d.to_str().unwrap();
        assert_eq!(scan_cached(h, &mut c).len(), 2);
        assert_eq!(c.parses, 2);
        scan_cached(h, &mut c);
        assert_eq!(c.parses, 2, "nothing changed");
        std::fs::write(pd.join("a.jsonl"), "{\"type\":\"ai-title\",\"aiTitle\":\"a2\",\"cwd\":\"/x\"}\n{}\n").unwrap();
        scan_cached(h, &mut c);
        assert_eq!(c.parses, 3, "only the changed file");
        std::fs::remove_dir_all(&d).ok();
    }

    #[test]
    fn snippet_is_one_short_line() {
        assert_eq!(snippet("a\n b"), "a b");
        assert_eq!(snippet(&"x".repeat(200)).chars().count(), 80);
    }
}
