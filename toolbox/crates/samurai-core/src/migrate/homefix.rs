//! The old distribution's calls left in the kept /home: a fish prompt that asks for Garuda's
//! fastfetch file, `grep` aliased to a tool that is not there, Konsole starting a Garuda command.

use std::fs;
use std::path::Path;

const MARKS: &[&str] = &["garuda", "dr460nized"];
/// Alias targets Garuda ships that may well be absent.
const TOOLS: &[&str] = &["ugrep", "eza", "exa", "bat"];
const OFF: &str = "# off (Samurai migration): ";

/// (new text, lines switched off, lines to look at by hand)
pub fn clean_fish(text: &str, has: &dyn Fn(&str) -> bool) -> (String, usize, Vec<String>) {
    let (mut out, mut off, mut manual) = (String::new(), 0, Vec::new());
    for line in text.lines() {
        let t = line.trim();
        let marked = MARKS.iter().any(|m| t.to_ascii_lowercase().contains(m));
        let dead_alias = t.strip_prefix("alias ").is_some_and(|a| {
            let target = a
                .split_once([' ', '='])
                .map_or("", |x| x.1)
                .trim_start_matches(['\'', '"', ' ']);
            let cmd = target.split([' ', '\'', '"']).next().unwrap_or("");
            TOOLS.contains(&cmd) && !has(cmd)
        });
        if !t.starts_with('#') && (marked || dead_alias) {
            // commenting out the start or end of a block would break the whole file
            let block = [
                "if ",
                "for ",
                "while ",
                "function ",
                "switch ",
                "begin",
                "end",
                "else",
            ]
            .iter()
            .any(|k| t.starts_with(k))
                || t.ends_with('\\');
            if block {
                manual.push(t.to_string());
            } else {
                out.push_str(OFF);
                off += 1;
            }
        }
        out.push_str(line);
        out.push('\n');
    }
    (out, off, manual)
}

/// Konsole profile: a Garuda command or colour scheme falls back to the defaults.
pub fn clean_konsole(text: &str) -> (String, usize) {
    let (mut out, mut off) = (String::new(), 0);
    for line in text.lines() {
        let l = line.to_ascii_lowercase();
        if (l.starts_with("command=") || l.starts_with("colorscheme="))
            && MARKS.iter().any(|m| l.contains(m))
        {
            out.push_str(OFF);
            off += 1;
        }
        out.push_str(line);
        out.push('\n');
    }
    (out, off)
}

fn rewrite(file: &Path, new: &str) -> std::io::Result<()> {
    use std::os::unix::fs::MetadataExt;
    let bak = file.with_file_name(format!(
        "{}.pre-migrate",
        file.file_name().unwrap_or_default().to_string_lossy()
    ));
    if !bak.exists() {
        fs::copy(file, &bak)?;
        let m = fs::metadata(file)?;
        let _ = std::os::unix::fs::lchown(&bak, Some(m.uid()), Some(m.gid()));
    }
    fs::write(file, new)
}

/// Every home under `root/home`. Returns one note per changed file or line to check.
pub fn clean_homes(root: &Path, dry: bool) -> Vec<String> {
    let has = |cmd: &str| {
        ["usr/bin", "usr/local/bin"]
            .iter()
            .any(|d| root.join(d).join(cmd).exists())
    };
    let mut notes = Vec::new();
    for home in fs::read_dir(root.join("home"))
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.path())
    {
        let fish = home.join(".config/fish/config.fish");
        if let Ok(text) = fs::read_to_string(&fish) {
            let (new, off, manual) = clean_fish(&text, &has);
            if off > 0 && (dry || rewrite(&fish, &new).is_ok()) {
                notes.push(format!("{}: {off} line(s) off", fish.display()));
            }
            notes.extend(
                manual
                    .iter()
                    .map(|l| format!("check by hand in {}: {l}", fish.display())),
            );
        }
        for p in fs::read_dir(home.join(".local/share/konsole"))
            .into_iter()
            .flatten()
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.extension().is_some_and(|x| x == "profile"))
        {
            if let Ok(text) = fs::read_to_string(&p) {
                let (new, off) = clean_konsole(&text);
                if off > 0 && (dry || rewrite(&p, &new).is_ok()) {
                    notes.push(format!("{}: {off} line(s) off", p.display()));
                }
            }
        }
    }
    notes
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn garuda_calls_are_switched_off_and_the_rest_stays() {
        let f = "set x 1\nfastfetch --config dr460nized.jsonc\nalias upd garuda-update\nalias grep 'ugrep --color'\nif test -d ~/.config/garuda\nend\n";
        let (new, off, manual) = clean_fish(f, &|_| false);
        assert_eq!(off, 3);
        assert_eq!(manual.len(), 1);
        assert!(new.contains("\nif test") && new.starts_with("set x 1\n# off"));
        assert_eq!(clean_fish(&new, &|_| false).1, 0);
        assert_eq!(clean_fish("alias grep ugrep\n", &|_| true).1, 0);
        let k = "[General]\nCommand=/usr/bin/garuda-fish\nName=Garuda\n";
        assert_eq!(clean_konsole(k).1, 1);
    }
}
