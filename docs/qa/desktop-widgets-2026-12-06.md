# Desktop widget QA matrix — 2026-12-06

Laptop (1920x1080, Plasma 6.8 Wayland), packaged install of `samurai-desktop-kde` +
`samurai-desktopd`, fixes deployed through `.tmp/dev-deploy.sh` and released afterwards.
Every row is a real click with the QA pointer (`~/qa/click`, `~/qa/wheel`, `~/qa/type`)
followed by a screenshot. Screenshots: `~/.openclaw/workspace/samurai-shots/qa/<id>.png`
on genorbox1.

Result: ✅ works as clicked · 🔧 was broken, fixed, re-clicked · ⚠️ open (reason given)

## Frame (every widget)

| Control | Result | Shot | Notes |
|---|---|---|---|
| Settings button | ✅ | mon-01-settings | dialog: columns, rows, scroll inside, per-widget options |
| Settings → width 2 → Save | 🔧 | mon-02-width2 → mon-05-sb | a short row crushed the body (Monitor bars hidden). Rows now grow to each widget's minimum body; a user-chosen small height scrolls inside |
| Inner scrollbar | 🔧 | mon-05-sb | bar covered the right-aligned numbers; 16 px reserved |
| Wheel over widget / grid | ✅ | mon-06-wheel | grid scrolls when the widget body fits |
| Fullscreen enter | ✅ | mon-08-zoomed | |
| Fullscreen exit | ✅ | mon-09-unzoom | back to the same cell and scroll position |

## Monitor

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Loading | 🔧 | mon-08-zoomed | a fresh widget showed "0 / 1 MiB", "swap none"; now "—" until a sample |
| Populated | ✅ | mon-05-sb | CPU, memory, swap, GTX 1050 from samurai-desktopd |
| Full screen | 🔧 | mon-10 → mon-11-graphs | was four bars on an empty screen; now 2-minute CPU/memory/GPU graphs, history kept by the daemon so they are full at once |

## Search

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Populated (empty query) | ✅ | srch-05-clear | first ten apps |
| Type → filtered | 🔧 | srch-01 → srch-04-rust | worked, but each keystroke ran search.sh: **~800 ms** of awk over 230 desktop files. Now samurai-desktopd keeps the index (`apps.json`, rebuilt when an applications dir changes) and the widget filters in-process: 0 processes per keystroke, same 70 entries as search.sh |
| No matches | 🔧 | srch-02-empty | message sat in a narrow strip at the left; centred |
| Clear (×) | 🔧 | srch-03 → srch-05-clear | showed "Nothing to launch": the executable source stayed connected, so the same query never ran again |
| Ranking | 🔧 | srch-06 → srch-07-rank | "calc" opened a spreadsheet that only lists calc as a keyword; name prefix, then name contains, then other fields |
| Down arrow | ✅ | srch-08-down | |
| Escape | ✅ | srch-09-esc | clears the field |
| Enter launches | ✅ | srch-06-enter | |
| Click a result launches | ✅ | srch-10-mouse | KCalc in its own app scope |

## Console

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Populated (local fish in tmux) | ✅ | con-05-tabs | |
| + → menu | ✅ | con-01-plus, con-10-menu | local console or one of three sandbox profiles |
| + → Local console | ✅ | con-02-newtab | opens and zooms to full screen |
| New tab size while zoomed | 🔧 | con-08 → con-09-size | 6 rows + a screen of dots: the hidden grid copy is a second tmux client and `window-size latest` followed it; now `largest` |
| Type a command | ✅ | con-02-newtab | |
| Switch tab | ✅ | con-03-switch | |
| Close tab (✕) | 🔧 | con-04 → con-07-close | the tab's own MouseArea lay on top of ✕ and swallowed the click; tmux session is removed with the tab |
| + → Sandbox: Agent → project picker | ✅ | con-11-sandbox-pick | remembers the last project |
| Sandbox jail in a home project | 🔧 | con-12 → con-14-jail-ok | **every project under $HOME failed** ("bwrap: Can't chdir"): the project was bound before the private home, which covered it. `sandbox.sh check` only used /tmp; it now uses a project under $HOME (8/8) |
| Tabs after a shell restart | ⚠️ | con-05-tabs | not restored (their tmux sessions are removed, no leak); a design choice to revisit |

## Sandbox widget

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Profiles listed | ✅ | grid-01 | agent, offline, review |
| Run isolation check | ✅ | sbx-01-check | 8 PASS (project under $HOME since the fix) |
| Open (no network) → picker | ✅ | sbx-02-open | |
| Picker cancelled | ✅ | sbx-03-cancel | says nothing started; no unjailed shell |

## Gaming

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Empty library | ✅ | g-01-full | Steam store / Heroic offered |
| Populated (3 fixture manifests, real cover art) | ✅ | g-02-grid | fixtures removed again before Steam started |
| Full screen | 🔧 | g-03 → g-04-full | covers took their width from the full height and covered everything; hero capped at 330 px, library wraps in a grid |
| Launchers in a short cell | 🔧 | g-00 → g-01-full | pinned to the bottom, cut off; now under the live figures |
| Per-game GameMode / MangoHud / Gamescope | 🔧 | g-05 → g-06-gamemode, g-07, g-08-mango | **missing** (asked for on 12-06). Now chips under Play and a right-click menu per cover, written to Steam's own LaunchOptions (localconfig.vdf, backup kept), so Steam's Properties shows the same; refused with a note while Steam runs (it rewrites the file on exit) |
| Proton per game | 🔧 | — | **missing**; the cover menu shows Steam's CompatToolMapping or "Steam default" |
| Friends / Downloads links | 🔧 | g-11-friends, g-12-downloads | **missing**; added, open Steam's pages |
| Steam | ✅ | g-09 | own app scope |
| Big Picture | ✅ | g-13, g-14 | |
| Heroic | ✅ | g-15-heroic | |
| Proton (ProtonUp-Qt) | ✅ | g-16-proton | |
| Game mode on/off | ✅ | 55/56 (s1206) | balanced → performance → balanced |
| Play | ⚠️ | — | no game installed on the laptop; Play with a fixture would make Steam download it |

## All widgets: one-shot commands

🔧 23 executable DataSources never disconnected, so the same command a second time did
nothing (second Pause, launching the same app twice, re-running the isolation check, the
Logs pane's refresh timer). All disconnect after their result now.

## Grid

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Reach the last row | 🔧 | bot-01 → bot-03 | the scroll range summed preferred row heights below the new minimums: Clock/Messaging/Media were unreachable |
| Wheel over a widget that has nothing to scroll | 🔧 | bot-02 | the Gaming library and the whole Clock took the wheel; now only an overflowing list does, and the Clock changes month only over the month |

## Clock

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Next / previous month | ✅ | clk-01-next, clk-02-prev2 | ISO week 53 for Jan 2027 is right |
| Title → today | ✅ | clk-03-today | |
| Full screen | ✅ | clk-04-full | |

## Messaging

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Populated | ✅ | bot-03 | WhatsApp 0, Vesktop, Messenger "—", Thunderbird |
| DND on/off, raise, cold start | ✅ | s1206 20/21/25/27 | earlier tonight |
| Full screen | ✅ | msg-10-full | |

## Media

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Empty | ✅ | bot-03 | |
| Playing (Haruna) | ✅ | med-01 | from samurai-desktopd |
| Pause → play → pause (same button 3×) | 🔧 | med-02-paused | playerctl verbs fixed; the 2nd identical command used to do nothing |
| Full screen / grid size | 🔧 | med-03 → med-04, med-05-full | 96 px cover in a corner, controls in the other; one centred composition that scales (cover 72–320 px) |

## Services

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Your services list | 🔧 | svc-02 → svc-07-rust | worked, but services.sh cost 91 ms (user) / 129 ms (system) every 15 s and its refresh never re-ran (one-shot bug). Now samurai-desktopd lists units over D-Bus (same fields, 0 diffs) and also shows loaded inactive units, so Start is useful |
| Filter | ✅ | svc-03-filter | |
| ⋮ → Restart | ✅ | svc-05-restarted | samurai-desktopd PID 74880 → 94015 |
| ⋮ → Start / Stop | ✅ | svc-09-started, svc-10-stopped | dirmngr, list updates within 2.5 s (daemon refresh on action) |
| System services | ✅ | svc-06-system | actions on system units not clicked (stopping sshd would cut the test link) |
| samurai-desktopd shown "disabled" | 🔧 | svc-03-filter | a wants link in /usr/lib; now `systemctl --global enable` in the package |

## Logs

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| All ten categories | ✅ | log-c1 … log-c10 | System, Everything, Services, Your session, Boot and kernel, Desktop, Security, Packages, Docker, Python, AI tools |
| Refresh every 10 s | 🔧 | — | the reader never disconnected, so the timer re-ran nothing (one-shot bug) |
| Newest lines visible | 🔧 | log-c1 → log-03-all | opened at the oldest of 200 lines; follows the bottom unless you scrolled up |
| Empty category | 🔧 | log-c3/c8 vs c9/c10 → log-04-empty | two different empty states (journalctl's "-- No entries --" vs a blank box + footer); one centred message |
| Cost | — | — | logs.sh read: 4–16 ms per 10 s: stays shell (Rust rule: gains nothing) |

## SSH hosts

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Empty | ✅ | ssh-04-full | |
| + → form | ✅ | ssh-05-plus | |
| Save | 🔧 | ssh-07 → ssh-08-saved | stayed disabled after a host was typed (field edits on a `var` object notify nothing), and the click fell through the full-screen card to the backdrop, which closed the zoom |
| Reachability dot | ✅ | ssh-08-saved, ssh-16-import | green for 127.0.0.1, red for 192.0.2.10 |
| Connect | ✅ | ssh-09-connect | opens a console tab |
| Tab after ssh exits | 🔧 | ssh-09 → ssh-10-ended | dropped into a **local** shell in a tab named after the host (after a failed login it looked like a remote session); now says it ended, Enter reconnects, s = local shell, Ctrl+D closes |
| Edit | ✅ | ssh-11-edit | |
| Delete | 🔧 | ssh-12 → ssh-18-clean | only in a hidden right-click menu; added to the form; Cancel/Delete left the form's buttons over a half-hidden list |
| Import ~/.ssh/config | 🔧 | ssh-15 → ssh-16-import | did nothing: the quoted script path never matched "ssh.sh import" |

## Shortcuts

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Populated | 🔧 | sc-01 → sc-04-full | Konsole tile had a blank icon (`konsole` is not in the theme; `utilities-terminal`) |
| Full screen | 🔧 | sc-03 → sc-04-full | three thin strips with 26 px icons; columns and tile/icon size follow the room |
| + → picker, filter | 🔧 | sc-05 … sc-09-autofocus | typed keys went to KRunner while the field showed a focus ring (desktop window not activated); now `requestActivate()` (also Search, SSH form, console). Picker lists desktopd's app index |
| Pin | ✅ | sc-10-pinned | |
| Launch tile | 🔧 | sc-11-launch | launched only from /usr/share/applications; now by desktop id via gtk-launch, own app scope |
| Right-click unpin | ✅ | sc-12-unpin | |
| Grid copy vs full-screen copy | 🔧 | ai-02 | two instances, the grid kept an unpinned app; both re-read the store file (no process) |

## Add widget / AI tool widgets

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| All widgets… chooser | 🔧 | ai-01 → ai-02, ai-03 | list ran out of the dialog; scrolls inside. Hover border used an undefined colour (QML warning) |
| Add Codex | ✅ | ai-05 | version from the machine |
| Open | ✅ | ai-08-open | starts codex in a console tab |
| Refresh | ✅ | ai-07 | |

## Summary

Every widget clicked through on the laptop: Search, Monitor, Console, Sandbox, Gaming, Clock,
Messaging, Media, Services, Logs, SSH hosts, Shortcuts, AI tools, plus the frame (settings,
resize, scroll, full screen enter/exit), the strip menus and the chooser. 41 broken things
found and fixed (🔧), each re-clicked; open (⚠️): console tabs are not restored after a shell
restart (queued: persistent terminals), Play with a real game (none installed).

## Gaming → Controllers (gamepad slice)

Repo facts checked on the laptop's sync DBs (2026-12-06): in-kernel xpad, hid-playstation,
hid-nintendo, uinput (7.3.7-cachyos); cachyos repo: xone-dkms 0.5.8, xone-dongle-firmware
2.0.0 (a package: works offline), xpadneo-dkms 0.10.5; no prebuilt kernel modules for
either; steam-devices (multilib, a steam dependency); game-devices-udev only in
chaotic-aur and joycond in no enabled repo (both not shipped); bluez 5.88.

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| No pad | ✅ | — | "No controller connected…" |
| QA pointer listed as a pad | 🔧 | — | the kernel gives any absolute-axis device a js node; pads need joystick/gamepad buttons in their key bitmap |
| Virtual Xbox 360 pad (uinput, 045e:028e) | ✅ | pad-01 | "Microsoft X-Box 360 pad · USB", kind xbox |
| Test → live input | ✅ | pad-02-test | A pressed → "buttons: A"; pad_test.json `{"axes":{"0":20000},"buttons":[304]}` |
| Pair | ✅ | pad-03-pair | KDE Bluetooth wizard, scanning |
| Dongle without xone → install offer; BT Xbox pad without xpadneo → offer | ⚠️ | — | logic unit-tested (desktopd + `samurai health hardware.gamepads`); no dongle or Bluetooth Xbox pad on hand |
| `samurai apps install xbox-wireless/xbox-bluetooth` adds `<kernel>-headers` | ✅ unit | — | fixes every DKMS catalog app (v4l2loopback, VirtualBox built nothing on our kernels) |
| Real pads: xpad rumble/LEDs, DualSense, Switch Pro, SDL / Gamescope | ⚠️ | — | **not tested on hardware**: no physical controller on the laptop |

## AI tool widgets → sessions (samurai-desktopd `aisessions`)

Formats read from the installed versions (2026-12-07): Claude Code 2.1.337 (`~/.claude/projects/<cwd
non-alphanumerics → '-'>/<uuid>.jsonl`, titles custom-title > ai-title > summary > first prompt),
Codex 0.174.0 (`~/.codex/sessions/Y/M/D/rollout-*.jsonl`, `session_meta`/`response_item`/
`turn_context`), OpenCode 2.4.5 (SQLite `opencode.db`, `session_v2` + `session_message`; schema from
the db it created). Gemini CLI: not installed. Only an 80-char title snippet leaves the indexer.

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Fixture sessions in the real paths | ✅ | ai-10, ai-14-claude | one per tool, indexed within 5 s (mtime-driven, no processes); removed again → index empty |
| OpenCode db read from the sandboxed daemon | 🔧 | — | WAL db, read-only home: plain ro open needs to create -shm; immutable open when no WAL is live |
| Grouped by project, title, ago, messages, model | ✅ | ai-14-claude | |
| Click → Codex | ✅ | ai-11-resume | tab "Codex · ~/qa/proj-beta"; process cwd /home/samurai/qa/proj-beta, `codex resume <id>`; stops at Codex's login |
| Click → Claude Code | ✅ | ai-15-claude-resume | cwd ~/qa/proj-alpha, `claude --resume <id>`; stops at first-run onboarding |
| Click → OpenCode | ⚠️ | ai-16-opencode | `opencode --session <id>` in ~/qa/proj-alpha; OpenCode refused the hand-inserted fixture (HTTP 500: message data was `{}`) |
| "+" new session in project, filter | ✅ built | — | filter shows above 3 sessions |
| Live sessions | ⚠️ | — | **live-session test pending Genor's login** (none of the three is logged in on the laptop) |

## Console → persistent tabs (desktopd `terminals` + console.sh)

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Tab list saved on change | ✅ | — | `~/.local/state/samurai/console/tabs.json` (id, label, command, kind, order, active) |
| cwd per tab | 🔧 | — | tmux `pane_current_path`, no shell hook needed; the daemon's PrivateTmp hid tmux's socket |
| Scrollback snapshot (every minute + unit ExecStop) | ✅ | — | 3000 lines, secret-looking lines replaced ("export TOKEN=…" hidden) |
| Restore after tmux + shell were killed (= logout) | ✅ | pt-03 → pt-04-restored | both tabs back, active tab kept, old output dimmed + "nothing was run again", fresh prompt in ~/qa/proj-beta |
| Per-tab history | ✅ | pt-05-history | Up recalls the tab's own last command; secret entries dropped from the history file |
| Command/ssh tab restore | ✅ unit | — | waits for Enter before reconnecting (stub-tmux test); never re-runs by itself |
| Closed tab leaves nothing | ✅ | — | scrollback, cwd, launcher and history removed |
| Real reboot | ⚠️ | — | pending the controlled reboot (Genor's go) |
| Pinned sessions + quick switcher, remote cwd via OSC 7 | ✅ | — | built 2026-12-07, see the section below |

## Console → Record → script / service / timer (desktopd `rec`, fish `fish_postexec` hook)

tmux does not keep OSC 133 marks, so commands come from a fish hook (vendor_conf.d) that is
active only in desktop tabs: command, cwd, exit status; leading-space commands and
secret-looking lines are never recorded. bash and zsh tabs record too since 2026-12-07 (below).

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Record → commands → Stop | ✅ | rec-02-stop | 4 steps with cwd and status; the failed `ls nosuchfile` unticked by default |
| Edit a step, {{dir}} parameter | ✅ | rec-04-edit | |
| Save as script | 🔧 | rec-05 → rec-06-saved | "nothing to save": `-` (keep all) was parsed as an empty keep list. Script: bash, `set -euo pipefail`, cd kept, `dir="${1:?usage}"`, failed step dropped |
| shellcheck | ⚠️ | rec-06-saved | not installed on the laptop ("shellcheck: not installed" shown); optdepend |
| Run now | 🔧 | rec-07-run | ran without the argument (usage error); now asks for each parameter first |
| Timer: systemd-analyze verify | ✅ | — | "systemd-analyze: ok" (`samurai-desktopd rec save … timer daily`) |
| Recordings menu → run service | ✅ | rec-08-menu, rec-09-timer-run | service started, journal shown, report written |
| "NOT a session on the remote machine" on every ended command | 🔧 | rec-09 | now only for ssh commands |
| `samurai rec` | ✅ unit | — | dispatcher → samurai-desktopd rec (resolved in /usr/bin) |

## Console → pop-out windows

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Pop out | ✅ | po-01 → po-02-out | a real Konsole window ("Local — Konsola", own taskbar entry, alt-tab), attached to the same tmux session: `top` PID 228526 kept running |
| Placeholder in the widget | ✅ | po-03-placeholder | "Bring it back here" / "Show the window again" |
| Bring it back | 🔧 | po-04-back | same process back in the widget; the window stayed open: KDE moves Konsole into its own `app-org.kde.konsole-<pid>.scope`, so it is now closed by command line (`samurai-desktopd popin`) |
| Popped state over a shell restart | ✅ | — | 1 window before, 1 after (no duplicate), 0 after bring-back |
| Popped tab after reboot | ⚠️ | — | reopens its window through console.sh (create + restore); pending the controlled reboot |

## Console → tabs survive a plasmashell restart

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| Running command across a shell restart | 🔧 | pt-06-live | the tmux server lived in plasmashell's cgroup: every shell restart killed every tab. Now its own systemd scope + keeper session: `sleep 999` PID 232675 survived, tab reattached live |
| Stacked restore banners | 🔧 | po-05 | a restore of a restore repeated the banner; the snapshot drops our own banner lines |

## Console → bash / zsh tabs, ssh remote folder, pins, switcher (2026-12-07)

Shots: `~/.openclaw/workspace/samurai-shots/s1207/`. bash and zsh tabs start with
`/usr/lib/samurai/console/{bashrc,zsh/}` after the user's own startup files: recording,
OSC 7 (folder) and OSC 133 (prompt marks), as the fish hook does. ssh tabs keep the remote
folder the remote shell reports (OSC 7 → tmux `pane_path` → desktopd `<id>.rcwd`).

| Control / state | Result | Shot | Notes |
|---|---|---|---|
| + → "Local console: bash" / "zsh" (only shells that are installed) | ✅ | a1c, a8 | |
| bash tab: user prompt (starship), cd, `$0` | ✅ | a6c | `/usr/bin/bash /etc` |
| bash tab: Record → Stop | ✅ | a7 | steps with exit status and folder; the leading-space command absent. The first step lost "mk": ydotool dropped keys right after the click, not the hook |
| zsh tab: user ZDOTDIR restored, cd | ✅ | a9 | `zsh /usr/share /home/samurai` |
| zsh tab: recording, quotes, exit 1, private command | ✅ | — | tmux send-keys: 3 JSON lines, `printf 'a"b\n'` escaped right; OSC 7 in `pane_path` |
| ssh tab: "Remote folder" button + menu status over ssh | ✅ | b0, b1c | "Remote: not installed" (BatchMode, key login) |
| Report the folder from this host (install hook) | ✅ | b2c | "installed for: bash zsh fish"; idempotent (one block after two installs) |
| Remote folder shown, reconnect lands in it | 🔧 → ✅ | b4c | was never stored: tmux names the login shell, not ssh, as the pane's program. Now the OSC 7 host decides. `qa-remote:/home/qa/proj/my dir`, Enter → `pwd` = `/home/qa/proj/my dir` (space in the path) |
| Remove the hook | ✅ | b6c, b7c | "Remote: removed"; 0 lines left in .bashrc/.zshrc, fish file gone |
| ssh tab with its own remote command / shell syntax | ✅ unit | — | left alone (no reconnect folder) |
| Right-click tab → Pin | ✅ | c0c, c1c | moved first, 📌, no ✕, `pinned: true` in tabs.json |
| Unpin | ✅ | c5c, c6c | ✕ back |
| ⌕ → type → Enter | ✅ | c2, c3 | filter on name, command, folder; Enter switched to "Local zsh" |
| Ctrl+Shift+K with the terminal focused | ✅ | c4c | opens the switcher; shows the pinned tab's remote folder |

## Controlled reboot on the laptop (2026-12-07 08:33, Genor typed the passphrase)

State before: tabs Pinned (📌) / Local / qa-stamp (popped out) / qa-remote (ssh, remote folder
`/home/qa/proj/my dir`), recording `reboot-proof` saved, chess game 1.d4 d5 unfinished
(`r3-before-reboot`).

| Check | Result | Shot | Notes |
|---|---|---|---|
| Kernel command line | ✅ | — | `root=/dev/mapper/luks-3ce1cc81-…`, `splash` (the boot before still had `root=UUID=`) |
| Journal: "Timed out waiting for device", emergency | ✅ | — | none; LUKS unlocked at 15 s |
| Boot splash at the prompt | not observed | — | Genor did not see it on the laptop; covered by the VM screenshot check (`test_boot_installed`, themed prompt asserted) |
| samurai-desktopd | ✅ | — | active |
| Tabs, order, pin | ✅ | r5-after-min | Pinned first with 📌, all four tabs, cwd `/tmp` kept |
| Popped tab | ✅ | r4-after | Konsole "qa-stamp" reopened by itself |
| ssh tab | ✅ | r6c, r7c | waited for Enter ("nothing was run again"), Enter → `pwd` = `/home/qa/proj/my dir` |
| Recordings | ✅ | r5-after-min | "Recordings" button, `reboot-proof` listed |
| Chess | ✅ | r10-chess | 1.d4 d5, White to move, vs Kenji (800) |

## Messengers on login (2026-12-07)

| Check | Result | Shot | Notes |
|---|---|---|---|
| Caprine + Whatsie windows on screen after every login | 🔧 | r4-after | Plasma session restore. Wayland's `plasma-fallback-session-save` stores `com.ktechpit.whatsie.desktop` (excludeApps needs the `.desktop` storage id); ksmserver restored Caprine on X11-style program name. Fix: `/etc/xdg/ksmserverrc` excludeApps + `/etc/xdg/autostart/{caprine,com.ktechpit.whatsie}.desktop` → `/usr/lib/samurai/messenger-tray` (`whatsie --minimized`; Caprine's "Launch minimized" set for that start only, then the user's value restored) |
| Login after the fix (Genor, 09:14) | ✅ | m3-login, m4 | started only by the samurai autostart ("Whatsie/Caprine (in the tray)"), no restore launch, no "raise"; KWin window list: only Konsole; Caprine's launchMinimized back to false |
| Messaging → open (desktopd Activate, the widget's click path) | ✅ | m6-raised, w5-click-messenger | real click on the Messenger row with every window minimized: only Caprine un-minimized and raised (KWin list) |
| Dashboard scroll with a real wheel | ✅ not a bug | w0–w4 | the earlier "couldn't scroll" was the QA pointer resting over the Console terminal: tmux takes the wheel for its scrollback while it is under the pointer (as any nested scroll area). Over the page or a pane without its own scrolling, 6 notches reach Messaging |
| Packaged in samurai-desktop-kde 0.1.0-15 | ✅ | — | files owned by the package, `pacman -Qkk` clean for every samurai package |

## 2026-12-07 default browser + passkeys (laptop, released packages)
Packages: samurai-tools 0.4.0-41, samurai-toolbox-gui 0.1.0-22, samurai-passkeys 0.1.0-2 (from the
published repo; replaced an unowned dev copy, `pacman -Qkk` clean). Shots: `samurai-shots/s1207/`.
| Check | Result |
|---|---|
| `samurai browser default` / xdg-settings / http,https,text/html handlers | firefox.desktop (your choice) |
| `samurai browser default chromium` then `firefox` | both switch; ends on firefox |
| link via `systemd-run --user xdg-open https://example.org/?samurai-default-check` | opens in Firefox (`default-browser-xdg-open.png`) |
| Chromium banner | "Chromium is not the default browser" |
| webauthn.io | unreachable from laptop and genorbox1 (curl timeout 15 s); demo.yubico.com used |
| Firefox 161: register + sign in with TPM passkey (password prompt) | Registration successful, Login successful (`pk-ff*.png`) |
| Chromium 158: register + sign in, phone QR offered beside it | Registration successful, Login successful (`pk-cr*.png`) |
| wrong password at the prompt | refused, "try again" (`pk-cr5-wrongpw.png`) |
| security keys: `60-fido-id.rules` present; catalog: keepassXc, bitwarden, pam-u2f | present |
| Toolbox → Web & sign-in | browser picker + passkeys status + Turn off (`pk-toolbox-web.png`) |
| webauthn.io retry 16:01/16:07 (laptop + genorbox1) | still down: DNS 54.184.242.104, TCP timeout (20 s) |
| `passkeys status --json` listed the TPM virtual key under `security_keys` | fixed in the probe (`VIRTUAL_KEY_HID_NAME`), unit test `a_real_key_is_listed_beside_the_virtual_one`; **pending laptop re-test** |

Pending laptop re-test (laptop offline from 2026-12-07 16:10, Genor travelling):
- `samurai passkeys status --json` shows `"security_keys":[]` with the TPM key on (samurai-tools fix).
- webauthn.io register + sign in, Firefox and Chromium, once the site answers.
- physical security key, phone QR scan; installer browser/passkeys step on hardware (unit tests only).

### Laptop re-test 2026-12-07 19:00 (laptop back online)
| Check | Result |
|---|---|
| upgrade (published repo) | samurai-tools 0.4.0-43, samurai-passkeys 0.1.0-4, samurai-toolbox-gui 0.1.0-24; `pacman -Qkk` 0 changed files |
| `passkeys status --json` on 0.4.0-42 | **failed**: still listed `linux-passkey FIDO2` (fixture had guessed `HID_NAME=linux-passkey`) |
| same on 0.4.0-43 (real HID_NAME, fixture copied from the laptop) | `"security_keys":[]`, text: "none plugged in" |
| webauthn.io (200 at 18:59), Firefox 161: register + sign in, user samuraiqa-ff1207 | "Success!", "You're logged in!" (`wa-ff5.png`, `wa-ff6.png`) |
| webauthn.io, Chromium 158: register + sign in (QR offered beside it), user samuraiqa-cr1207 | "Success!", "You're logged in!" (`wa-cr3.png`, `wa-cr4.png`) |
Still pending (needs hardware, not the laptop alone): physical security key, phone QR scan with a
phone, installer browser/passkeys step on real hardware (comes with the next ISO).

## 2026-12-08 real-input click audit (laptop, ~/qa tools), fixed in desktop-kde 0.1.0-17 / passkeys 0.1.0-6
Shots: `samurai-shots/s1208/`. Execute-type items (Sleep, Hibernate, Log out/Restart/Shut down) opened
and cancelled only; Game mode and Toolbox install/remove/run buttons not clicked (they change the system).
| Button | Result |
|---|---|
| Start menu: every item (Files, Terminal, Toolbox, System settings, Lock, Sleep, Log out, Restart, Shut down) | **fixed**: actions.sh was not installed beside the taskbar applet, so no item did anything. Now: Files/Terminal/Toolbox open, Lock locks, dialogs open + Cancel |
| Start menu / strip ≡: System settings | **fixed**: opened only kcmshell Quick Settings, then the new verb was shadowed by an existing `settings)` case. Now `systemsettings` opens the app |
| Start menu: Search | works (Dolphin found and launched) |
| Strip ≡: Network, Bluetooth, Sound, Displays, Samurai Toolbox | work |
| Strip power: Lock, Log out/Restart/Shut down dialogs | work (Cancel/Esc closes) |
| Strip power: Switch user | **fixed**: org.kde.screensaver.SwitchUser no longer exists in Plasma 6.8; now SDDM Seat.SwitchToGreeter (greeter shown, switched back) |
| Strip power: Hibernate | **fixed**: hidden because logind answers "challenge"; now shown (hibernate=true, 32 GiB swapfile). Not executed |
| Strip power: Sleep | same actions.sh suspend Genor verified 07:46; not executed |
| Strip clock | **fixed**: clockRequested had no handler; now zooms the Clock widget (first try showed a blank view: fixed with zoomToIndex) |
| Strip volume / + menu / Arrange | work (volume toggles mute) |
| Strip battery | display only (no click action) |
| Tray: Messenger, WhatsApp, clipboard, Bluetooth, volume, brightness, network, status | work |
| Passkey notifications | **fixed**: critical urgency kept every sign-in notification on screen forever; now normal + transient, expire 60 s/15 s |
| Gaming: Steam store, Big Picture, Friends, Downloads, Heroic (both), Proton, FPS overlay, Pair | work (earlier "nothing" = windows covering the widget) |
| Sandbox: Open (project picker -> bwrap shell), Run isolation check | work |
| Clock calendar arrows, Messaging rows (WhatsApp, Vesktop, Messenger, Thunderbird), Do not disturb | work |
| Services tabs + refresh, Logs tabs | work |
| Toolbox: all 11 pages | render |
| Lid close -> sleep (PowerDevil) | **pending**: needs Genor to close the lid |
Tests: `tests/unit/test_taskbar_actions.py` (actions.sh shipped for the taskbar, every verb handled, no
duplicate case labels, every strip signal has a handler, switch user + hibernate checks).
Reverted at the end: volume muted again, Caprine restarted, DND off, FPS overlay off, test apps closed.
