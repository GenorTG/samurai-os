# Plan: AI usage-limits widget (Genor 2026-12-14, later; not blocking the migration)

Goal: a desktop widget (own Plasma applet, same stack as `dashboard/plasmoid`) showing the
hourly / weekly / monthly limits of AI subscriptions (Claude, Codex/ChatGPT, OpenCode Go, ...),
refreshed every few minutes so nobody opens "Settings -> Usage" by hand.

Shape (proposal):
- A `samurai-usage` user service (systemd user unit + timer) with one small provider module per
  service. Each provider returns `{name, windows:[{label, used, limit, resets_at}]}` as JSON
  to `~/.cache/samurai/usage.json`; the widget only reads that file (no network in QML).
- Credentials: use each tool's own login where it exists (Claude Code / Codex CLI keep a token
  under their config dir), read-only, never copied into the widget; otherwise KWallet.
  Never log tokens.
- Open question per provider: is there a stable usage endpoint, or only the web page? Check
  docs first (docs-first); a provider that has no API gets a "not supported" tile, not a scraper.
- Test in a VM only (the test laptop is off); a fake provider fixture proves the widget.
