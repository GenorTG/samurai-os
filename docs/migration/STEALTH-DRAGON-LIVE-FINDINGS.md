# stealth-dragon: first real migration, findings (2026-12-17)

Real work + gaming laptop (MSI GS66, nvme1n1). Every item below is a bug or gap to fix in the OS,
the migrator, the installer or the ISO. Status: OPEN unless marked. Source: install.log
(`/var/log/samurai/install.log`), SSH probe over Tailscale, Genor's reports.

## Worked (observed)
- Install finished, Limine on new ESP (nvme1n1p3, old swap), boots; Firefox profile + tabs came over.
- Tailscale identity kept: same node, same IP 100.80.161.74.
- Applied: users/password, NetworkManager, ssh host keys, machine-id, custom services, OpenSnitch,
  /opt, /usr/local, udev, bluetooth, locale.

## Bugs
1. **Boot entries**: firmware keeps `Garuda` and `UEFI OS` entries on the OLD ESP (p1, 300M, GRUB).
   Both land in grub rescue (`@` renamed to `@old-garuda`). New `SamuraiOS` is first in BootOrder but
   the BIOS shows drive names, so Genor saw two identical-looking entries. Installer should remove or
   repair the dead GRUB entries and say which entry is new. Rescue-grub: also give Old system via Limine.
2. **packages.explicit FAILED**: pacman prompted for a provider (clap-host) and a conflict
   (goverlay-git vs goverlay) with no tty. Needs `--noconfirm`, explicit provider choice, conflict
   resolution (prefer one of `-git`/repo duplicates), and per-package retry so one conflict never
   blocks the other ~390 packages. Nothing was installed from the list.
3. **openssh not installed** (part of failed list): no sshd on a machine that was reachable. Base set
   must include openssh when the old system ran sshd.
4. **leftover.etc copied package-owned files before the package existed**
   (`/etc/ssh/sshd_config.d/99-archlinux.conf`) so pacman hit "conflicting files". Run /etc leftovers
   AFTER packages, or skip files owned by packages still to be installed (or move aside to .pre-migrate).
5. **firewalld zone `samurai-tailnet` had no ssh**: tailscale0 inbound rejected ("No route to host"),
   host unreachable over Tailscale after migration. Installer must allow ssh (and the old system's
   listening ports the user kept) in the tailnet zone. Fixed by hand: `--add-service=ssh`.
6. **services.system-enabled FAILED**: units missing because packages failed (avahi, docker,
   fancontrol, lm_sensors, ModemManager, nmb, smb, nvidia-persistenced, nvidia-powerd, plasmalogin,
   cups.socket, saned.socket). Run after packages, skip absent units, report per unit.
7. **leftover.var-lib.libvirt / .samba** fail on socket files (`msg.sock`, qemu) "No such device".
   Skip sockets and special files.
8. **Samurai desktop not default**: `samurai.desktop` and `samurai-your-kde.desktop` exist but Genor
   got plain Plasma. Log said "login screen preselects samurai" yet it did not. Investigate
   `/etc/plasmalogin.conf` and the user's last-session state in `/var/lib/plasmalogin`.
9. **Garuda leftovers in $HOME**: fish config has `fastfetch --config dr460nized.jsonc` (file not
   found on every prompt), `alias upd garuda-update`, `~/.config/garuda`, `garuda-toolbox`.
   `grep` is aliased to `ugrep` which is NOT installed (package list failed) so `grep` is broken in
   fish. Migrator should flag distro-specific references and offer to drop or rewrite them.
10. **smb.service / nmb.service failed** at boot (cause not yet read).
11. **Install log not retrievable**: Genor had to rename the log to .docx to share it. Copy the log to
    the SAMURAI-MIG partition (and `~`) on failure and on success.
12. **Live ISO graphics**: open-source entry unusably slow on this laptop (software rendering);
    proprietary NVIDIA entry works. Installer originally hid the validator reason. (partly fixed 0.1.0-23)
13. **Scan as normal user** returned empty PARTUUIDs (fixed 0.1.0-23).
14. Limine lists `linux-zen` entry though Garuda kernels were meant to be dropped. Check it exists.

## Next (with sudo from Genor)
Re-run the package import with the goverlay conflict resolved, then enable services, then fix the
desktop default and fish config. Flatpak: Genor does not care.

## Added 2026-12-17 (afternoon)
15. **ONE CONFLICT KILLED THE WHOLE PACKAGE LIST (critical).** pacman is all-or-nothing per transaction, so a
    single `-git` vs repo duplicate (goverlay-git/goverlay) threw out all ~300 packages. Real conflicts hit
    in order: goverlay-git, heroic-games-launcher-bin, protontricks-git, lsb-release (vs samurai-release).
    Required design: classify the list first (repo / AUR / distro-specific), pre-detect `-git`/`-bin` twins
    of repo or installed packages, dry-run with `--print`, then on a conflict drop the loser and retry, and
    if still failing fall back to batches, then one package at a time. Report each dropped package and why.
    Working fallback loop: `/tmp/p6.sh` on stealth-dragon (parse "A and B are in conflict", drop the -git/-bin).
16. **Always operate in the right order and have a fallback route** for every migration phase
    (packages, units, /etc, identity). No phase may depend on a later one, and none may abort the rest.
17. **Laptop hardware tooling lost**: MSI kernel/EC modules (msi-ec-dkms-git), `mcontrolcenter` (fan/EC
    control, tray) and the nvidia power services that let the GPU boost 80 W -> 95 W (nvidia-powerd Dynamic
    Boost, nvidia-persistenced). The scan sees only "enabled units"; it must also detect hardware vendor
    tooling (DMI vendor MSI/ASUS/Lenovo...) and keep its packages, DKMS modules, services and tray autostarts.
    samurai-hardware should offer them from the DMI vendor. Needs kernel headers for the DKMS build.
18. **Sunshine** (remote play) not installed, `sunshine-beta-bin` is AUR; its config/credentials/user unit
    came over but the package and firewall ports did not. Remote use is a daily need: scan must keep the
    package, enable the user unit and open its ports on the tailnet zone.
19. **Garuda meta packages must be mapped, not just dropped**: garuda-hardware-profile-nvidia,
    input-devices-support, powersave-tweaks, pipewire-support etc. carried real behaviour (udev rules,
    services). Check what each did and give the Samurai equivalent.
20. **Session default**: user wants the Samurai session as login default while keeping Firefox profile,
    open tabs and all apps.
21. **Repo install worked with the conflict loop** (246 pkgs; dropped protontricks-git, lsb-release which
    conflicts with samurai-release). AUR: 9/11 ok; wine-tkg-staging-ntsync-bin conflicts with wine-staging,
    pamtester build failed.
22. **/etc/samba/smb.conf not carried** (smb/nmb failed at boot); copied from @old-garuda by hand. Samba
    config item must be applied or the service must not be enabled.
23. **DKMS built for linux-zen, not the running linux-cachyos** (headers 7.3.9 vs running 7.3.7): msi-ec,
    nvidia, xone, xpadneo need a reboot into the new kernel; installer should build DKMS for the booted kernel.
24. **Sunshine**: unit enabled by hand, ports opened on samurai-tailnet only. Installer must do it.

## Added 2026-12-17 (evening), each one must be caught by the migrator/installer from now on
25. **ComfyUI user service crash-looped (460 restarts)**: `comfy-env` venv built on /usr/bin/python3.12
    (AUR `python312`, never installed because the package step failed). Rule: for every migrated unit
    (system + user) resolve ExecStart and its interpreter (shebang, venv `pyvenv.cfg` home/executable,
    pyenv shims) BEFORE enabling; map missing files to a package or report "will not start: needs X";
    install the needed interpreter package; never enable a unit whose binary is missing; add a restart
    limit so a broken unit cannot loop forever.
26. **Wi-Fi soft-blocked (rfkill) and NM radio off after install**: laptop dropped to a phone-tether
    connection and changed IP; Moonlight/other machines saw it offline. Installer must clear rfkill
    soft blocks inherited from the live ISO and set the radio to the old state; post-install check:
    every NetworkManager device type that was up before must be up after.
27. **Firewall closed on the LAN (public zone empty)**: the old system had no firewall in practice, the new one
    blocks everything not listed. The scan must read listening ports/services of the old system and
    generate zone rules (LAN vs tailnet) for each, including Sunshine, Samba, Syncthing, KDE Connect,
    mDNS and ComfyUI. Post-install check: every port that listened before is reachable from where it was.
28. **Linger off**: user services (comfyui, sunshine, syncthing) stop at logout; the scan item exists but
    was not applied. Re-check install-time behaviour.
29. **`pacman -Sy` without `-u` caused a partial upgrade** (my mistake during repair): headers 7.3.9 vs kernel
    7.3.7. Never `-Sy` then `-S`; always `-Syu`, and build DKMS for the kernel that will boot (the headers
    of the installed kernel), before the reboot.
30. **DKMS built for linux-zen** (pulled in by something) but not for the booted linux-cachyos; check which
    kernels exist and build for each.
31. **MSI**: `msi-ec` reports firmware `16V4EMS1.116` unsupported; mcontrolcenter/fan control needs a closer
    look (GS66 11UH). Hardware vendor tooling must be detected from DMI.
32. **Rootless nmcli refused over SSH (polkit)**; maintenance tooling must use sudo, not the user session.
33. **Postcondition checks for the whole migration**: after import, run a checklist (units active, ports
    reachable, interpreters resolvable, packages present, wifi up, tailscale up, ssh reachable) and print
    a red/green report in the installer log and on the first boot, with the fix command for each red.
34. **Upgrading the kernel deletes the running kernel's /usr/lib/modules**: nothing (msi-ec, ec_sys) can be
    loaded until reboot. Installer/updater must keep the running kernel's modules or warn "reboot needed".
35. **Session default**: plasmalogin has no config for it here; wrote `/var/lib/plasmalogin/state.conf`
    ([Last] Session=samurai.desktop) by analogy with sddm. UNVERIFIED that the greeter honours it.
36. **Firefox profiles live in ~/.config/mozilla/firefox** (not ~/.mozilla); backup scripts must use that.
37. fish config carried Garuda calls (fastfetch dr460nized, garuda-update alias): rewritten, backups
    `config.fish.pre-migrate`. msi-ec: firmware 16V4EMS1.116 unsupported by the module (BIOS E16V4IMS.119).
38. **Orphaned compositor after forced session end**: `loginctl terminate-session` left kwin_wayland/plasmashell
    alive; frozen screen, then black login (`Failed to create wl_display`). Never kill a session that way;
    restarting the display manager does not clear the user's leftover kwin. Clean = log out, or kill the user's
    kwin/plasmashell before restarting sddm.
39. **"Samurai" login session is NOT the Samurai desktop**: it only swaps panel/theme files. The desktop itself
    (org.samurai.desktop containment, 8 panes) needs `samurai desktop enable`, never run by the installer
    for a migrated user. Rename the sessions ("Samurai (panels)" vs desktop) or make the Samurai session
    enable the containment. `samurai-session` also leaves active=samurai with no kept copy after migration.
40. **First-login layout build shows a black screen with no feedback** (~1 min). Needs a splash/progress, and a
    failed session start must return to the greeter.
41. **Sunshine config carried `encoder = vaapi`** (Garuda/AMD-era): no VAAPI on NVIDIA, sunshine abort-looped
    (Restart=always, no limit). Set encoder per detected GPU (nvenc), add StartLimit; sunshine must also
    start with the graphical session (user unit WantedBy=graphical-session.target).
42. **Desktop UI bugs (Genor, first live look)**: taskbar buttons not vertically centred; two Firefox windows
    grouped into one dead button (fixed: `groupMode: GroupDisabled`); top strip had a SAMURAI/hostname block
    plus a second S badge and a launcher (removed; left block is now CPU%, CPU freq, CPU temp, GPU%, GPU temp);
    show-desktop sliver was invisible (now a labelled "Desktop" button with icon); "S" letter start button
    replaced by a drawn ensō+blade mark. QML deployed by hand to stealth-dragon (backups in /root/amy-qml-backup),
    desktopd `cpu_freq_mhz` added in source but NOT built yet, so CPU FREQ stays hidden until it is.
43. **Desktop console pane blank**: `console.sh` called `tmux start-server` then `set -gw ...`; tmux 3.8 exits an
    empty server at once, `set -e` aborted the script before the shell started. Fixed: keeper session first
    (own systemd scope), `exit-empty off`, option commands `|| true`. Add a test that runs console.sh under a pty.
44. **Konsole opened two profiles / two fetch banners**: migrated `DefaultProfile=Garuda.profile` and my own
    fish-config edit (`fastfetch`) duplicated the Samurai greeting (fish_greeting from samurai-settings-shell).
    Garuda.profile moved to ~/.local/share/konsole/old, default now Samurai.profile, fastfetch block removed
    from config.fish. Migrator: map Garuda terminal profile/greeting to Samurai's, never leave both.
45. **User's own app lost: CPU Speed Cap** (`~/Projects/cpucap`, Plasma panel widget + polkit-guarded root helper, auto
    step-down on thermal limit). The widget was in ~/.local/share/plasma/plasmoids but the Samurai desktop has no panel,
    and the polkit policy (/usr/share) was not carried (the helper in /usr/local/bin was). Rebuilt as a strip button
    (CpuCapButton.qml, logic reused), helper moved to /usr/lib/samurai/cpucap-set with its policy, shipped in
    samurai-desktop-kde. Migrator rule: a user plasmoid whose host panel is gone must be flagged and offered as a strip
    item; files outside the carried trees (/usr/share/polkit-1/actions/*) that a carried helper depends on must be found.
46. Start button is now the hex-S mark (choice 5) with a hover fill animation from the middle in the accent orange.

47. Health showed problems with no way to act. Now: `samurai pacnew` (list/diff/keep/take/auto, /etc only, yours saved as `.samurai-bak`), health fixes for `pacman.pacnew` (drops identical files) and `services.failed` (restart, log lines when it fails again), buttons on the Health page (Show changes / Keep mine / Use new / Remove identical / Restart failed units), polkit verbs `pacnew-*`.
48. CPU speed cap is now its own package `samurai-cpucap` (helper + polkit), default-on installer toggle and a toolbox app `cpucap`; the strip button shows only while the helper is installed.
49. Start menu is a docked Plasma dialog with two looks (icons and text / icons only, saved in `~/.config/samurai/startmenu.json`); Add widget / Arrange moved from the top bar onto the desktop; strip borders removed; Desktop button restores windows in their old stacking order.
50. Monitor widget rebuilt: tiles (CPU, memory, GPU, network, disk, battery), per-thread bars, busiest processes, sensors, history graphs as the cell grows; it never scrolls (what does not fit is not shown). New sampler `monitor-extra.sh` (POSIX sh: a failing `$(( ))` on an unreadable sysfs file killed it silently, so values are read through awk).
51. Scroll bars: one thin `SlimScrollBar` (no track, shows on scroll/hover) with a 10 px gutter on every ScrollView; the stock Plasma bar sat on top of widget content.
52. Console: default 3 rows tall; Konsole tabs of the Samurai profile run inside the desktop tmux server (`konsole-shell`) and move into the Console widget from its "+" menu (`console.sh adopt`), pop out again with the existing Pop out button.
53. Edit controls: floating Add/Arrange pill removed; a slim 28 px edit bar at the top of the desktop (own row, never over a widget): dim Edit toggle, in edit mode also Add widget plus a hint; right-click on the bar or empty desktop opens the desktop menu.
54. Start menu: Super key opens it (taskbar metadata X-Plasma-Provides launchermenu + Plasmoid.activated), with a search field, category chips and every installed application (apps-list.py reads the XDG .desktop files), Enter starts the first hit; system entries stay on the left in two looks.
55. SSH hosts widget rebuilt as a terminal-first manager: type user@host[:port] + Enter to connect, online dots (parallel probe), favourites/groups, Run menu (htop, btop, tmux, logs, saved per-host commands, one-off command), sftp files, key picker from ~/.ssh, jump host, agent forwarding, post-login command, Discover (tailnet, known_hosts without git forges, ~/.ssh/config with Include). ssh.sh: keys/known/tailscale/probe-many.
56. Taskbar order: default is now the user's own order (new windows join on the right, nothing reshuffles); drag a button or right-click -> Move left/right; right-click also switches to 'Order by recent activity' (saved in ~/.config/samurai/taskbar.json). Show Desktop keeps its own recency model so its restore order is unaffected.
57. Start menu is solid by default (own surface, no Plasma see-through frame, only a shadow); gear button opens a Style panel: transparency 0-40%, corner radius, accent colour, size, descriptions on/off, reset (saved in ~/.config/samurai/startmenu.json). Explicit palette so controls stay readable on the dark surface.
58. Top bar background: panels were floating (a gap of the theme colour around the bar) and the strip painted its own lighter fill, so strip, tray and gaps differed. Panels are now non-floating (existing: plasmashellrc floating=0; new: updates/samurai-desktop) and the strip has no fill, so the whole bar is the panel's one colour, the same as the bottom bar.
59. Taskbar drag moved the whole row: the window list is a ListView (a Flickable) and panned on drag. Now non-interactive (wheel scrolls an overflowing row), the button's mouse area keeps the drag, and moves animate.
60. Borders: one 2 px edge (pal.edge, clearly lighter than the surface) on containers only (widget cards, overlays, start menu); inner rows/tiles use a darker fill instead of a second 1 px border.
61. Desktop scroll: the grid scrolled the instant a widget list hit its end. Now a wheel handler on the grid gates it: over a widget the desktop waits ~0.7 s of continued scrolling (default), or never scrolls over widgets (Shift overrides), or scrolls at once; right-click menu -> Scrolling over widgets, saved in ~/.config/samurai/desktop-ui.json.
62. Editing only in edit mode: the edit bar is gone; right-click on empty desktop or a widget's title strip opens the menu (Edit the desktop / Done editing, Add a widget while editing, Scrolling, settings); remove, widget settings, move, resize, add exist only in edit mode; Esc leaves edit mode.
63. Scroll rule simplified (replaces 61): no grace or modes. A wheel event that reaches the desktop is dropped only when the pointer is over a list that can scroll (found by walking the items under the pointer for a Flickable with content taller than itself); anywhere else the desktop scrolls normally.
Lesson: qmllint is not installed on genorbox1 (lint calls printed nothing); verify QML on stealth-dragon (qmllint there + plasmashell log) before committing.
64. Context menus were cut off at the screen edge (Controls.Menu opens at the pointer without fitting). New SmartMenu (margins 8, height capped to the window, scrolls) replaces Controls.Menu in the desktop panes (SSH Run/more, console, services, gaming, desktop menu). Panel/taskbar menus are native Plasma menus and already fit.
65. Widgets are moved by dragging the title strip in edit mode (others flow around the held one with animation, placeholder slot, autoscroll at the edges); the left/right arrows are gone. Layout is computed in JS (computeLayout) instead of nested RowLayouts. An 'Add a widget' button sits below the last widget in edit mode; right-click add stays.
66. Start menu: Plasma's own dialog frame was drawn under ours (two borders) and the dialog kept a margin to the bar/screen; now NoBackground (one 2 px border, ours), square corners (radius option removed).
67. Console widget could only take Konsole tabs started from the Samurai profile (tmux-backed). Plain Konsole tabs (older windows, other launchers) are now listed too (Konsole D-Bus) and 'Reopen Konsole tab here' opens the same folder or ssh login in a widget tab and closes the old tab. A running process cannot change terminals without ptrace (reptyr needs CAP_SYS_PTRACE; not enabled on purpose).
68. Taskbar drag-reorder stuttered: the held button only moved in whole-button steps after a 55% threshold. It now follows the pointer every frame (Translate bound to pointer minus layout x) and neighbours give way when its centre passes theirs, with 160 ms eased displacement; release glides into the slot.
69. Appearance: corners are sharp by default across the desktop widgets, panels, taskbar and start menu (`pal.r(n)` in DesktopPalette; circles and status dots stay round); "Appearance…" in the desktop menu switches to rounded and sets text size for the bars/start menu and for the widgets (`~/.config/samurai/ui.json`, read by every palette via theme.sh every 5 s). The native Plasma tray, Breeze window frames and Qt widget styling are not ours and keep their own radius/fonts.
70. Resizing a widget is live: the grid reflows around it while the corner is dragged (resizeIndex/Span/Rows feed computeLayout), instead of a ghost and a jump on release.
71. A Konsole window can be dropped on the console widget: KWin script `samurai-dock` reports Konsole moves as D-Bus calls (a KWin script cannot write files or own a name), `dock-watch` (user service) writes the latest to /tmp/samurai-dock.json, the desktop reads it at 10 Hz, the widget shows a "Release to move this terminal" frame (PlasmaCore.Dialog, input-transparent, above windows) while the pointer is over it and takes the window's current tab in on release (tmux-backed tab: moved; plain tab: reopened, old tab closed). Only the first window of a Konsole process is read.
72. Tooltips on the bottom bar buttons are gone (they opened under the pointer and blocked the click); start-menu button tips open beside the button, top-bar tips below the item.
73. The console drop highlight stayed on screen: it was lit by a stale event file (my own test event) and never cleared. Events now carry a timestamp and are ignored after 3 s, the highlight expires 1.5 s after the last movement, and a drop re-checks the pointer itself.
74. The console drop highlight sat too high after the desktop was scrolled: its position came from a non-reactive mapToGlobal binding. It is now read again on every drag event.
75. Docking never clones: a Konsole tab not running in the console's tmux session (opened before the profile) is refused with a note and left alone instead of being reopened as a copy; the menu lists it greyed out. The drop target is also off while a non-terminal window is fullscreen (KWin script). Moving a live plain process would need reptyr + CAP_SYS_PTRACE (a privileged helper): not enabled, awaiting Genor's decision.
76. Desktop scrolling rewritten around ownership: one wheel gate above the grid picks the owner when a scroll starts (the list under the pointer, or the desktop) and keeps it until the wheel is quiet for 350 ms, so lists never leak to the desktop at their end and the desktop never gets caught by a list it passes over. Replaces the per-event 'is it over a scrollable' test (findings 63 and earlier).
77. Scroll chaining: a list only owns a wheel gesture when it can still move in that direction; at its end the gesture goes to the next list out and finally the desktop (browser-style chaining + latching for the rest of the gesture). The old rule gave the wheel to any list under the pointer even at its end, and nearly every widget has one, so the desktop barely scrolled. Desktop step 110 px per notch.
78. Wheel step doubled (desktop 200 px, lists 100 px per notch). Measured while it felt sluggish: the RTX 3080 was at 100% (ComfyUI python 77% SM, Sunshine encoding 22%) with kwin_wayland sharing the same GPU, so compositor frames were being starved; plasmashell itself used ~6% CPU.
79. The console drop frame was a separate always-on-top PlasmaCore.Dialog: Wayland ignored its position, it covered the screen and stayed up. Removed; the frame is now an item inside the console widget (follows scrolling, never over other windows).
80. Popup menus (Add a widget etc.) were laid out against the full-screen desktop window and ran under the bottom bar. SmartMenu now limits itself to the area the desktop shows (between the bars).
81. Desktop scroll simplified (Genor's rule): the wheel always scrolls the desktop; it scrolls a widget's own lists only after clicking into that widget (clicking the desktop or another widget moves/clears the focus).
82. Start menu still looked rounded: its Breeze-style buttons, search field and list rows drew their own rounded backgrounds. They now have square backgrounds (radius 0) in the menu's accent.
83. Console tabs: the close mark only showed on the current tab when more than one tab existed, with a tiny hit area; it now shows on hover too, is larger, works on the last tab, and middle-click closes. Wheel over the console you clicked into is passed to the terminal (scrollback) instead of being taken by the desktop's wheel gate.
84. Console tabs showed tmux's status line with the session name at the bottom; it is off globally and for every session (the tab already carries the name).
85. Widgets got no focus: the scroll layer's TapHandler took the click exclusively on release. Replaced by a PointHandler, which only observes.
86. Search widget field lost its left border (1 px border on a fractional edge, anti-aliased away). Now 2 px like the other containers, one pixel of room around it, no anti-aliasing.
87. The CPU cap button in the top bar kept its rounded look because the panel copy of CpuCapButton.qml was never redeployed after the corner setting (code already used pal.r). Redeployed; its dropdown is a native Plasma menu and keeps Plasma's style.
88. Start menu, verified by live screenshot this time (spectacle works over ssh with WAYLAND_DISPLAY=wayland-1): the dialog was a Normal-type window, which Plasma 6.8 rounds and floats ~15 px off the bar; type Dock + floating 0 gives a square, bar-flush window. The left column (system entries) had vanished because replacing a ToolButton's background hides it in the desktop style: new SqButton (bare AbstractButton) replaces all menu ToolButtons.
89. Right-click on the CPU cap button fell through to Plasma's 'Configure Samurai strip'; the button now takes right-click and opens its own cap menu.
90. Taskbar buttons are a fixed 180 px wide: a changing title (chat notification) no longer resizes and shifts the row.
91. Start menu buttons centre their content (tabs, chips, icon buttons; list entries stay left-aligned), verified by screenshot. 92. Widgets can ask for a taskbar entry (widget settings: 'Show in the taskbar'): the taskbar reads ~/.config/samurai/dashboard.json every 2.5 s, shows a fixed-width entry per flagged widget, and a click shows the desktop and expands that widget (request file 'show'). Alt+Tab for those entries is NOT done: the desktop is not a window, so KWin's switcher cannot list it; it needs our own switcher (see Genor decision).
93. Start menu padding: app rows 56 px (42 without descriptions) with 8/12 px padding so the highlight clears the text; menu buttons 38 px, chips 30 px. Verified by screenshot.
94. Start menu border is the Samurai orange (accent) and the surface is lifted 5.6 px so its bottom border rests exactly on the bar (measured on a live screenshot: border rows 1380-1382, bar from 1383 at 1.25 scale). Screenshot method: toggle the menu once with activateLauncherMenu, spectacle -b -n -f, toggle again; capture again if the first toggle closed an open menu.

95. Alt+Tab to pinned desktop widgets + Desktop button collapse (2026-12-18). The desktop is not a window, so KWin's Alt+Tab could not reach a widget flagged "Show in the taskbar". The taskbar now spawns a minimized stand-in window (`org.samurai.taskbar/contents/code/widget-proxy.qml`, title "<widget> (desktop widget)") per flagged widget; activating it asks the taskbar to open the widget expanded and re-minimizes. Clicking "Desktop" now also collapses any expanded widget to the default grid. Spawn bugs fixed: `pgrep -f` matched its own parent shell (anchor with `^qml6 `); the spawn must use the `runner` data source (widgetStore ignores non-read sources). Verified: proxy process starts from the taskbar. NOT verified on screen: Alt+Tab listing, activation round trip, Desktop collapse.

96. Start menu scrollbar showed a track line; now only an orange pill (no background), fades when idle.

97. Alt+Tab proxy windows were never listed because they started minimized (KWin never saw them). They now map normally for ~1 s, then minimize; a "Samurai Desktop" proxy was added next to the pinned-widget ones. The Desktop button no longer collapses an expanded widget (the desktop keeps its last mode). Request files (`/tmp/samurai-desktop-request.json`, `/tmp/samurai-taskbar-request.json`) are no longer polled: one `inotifywait` per file sleeps in the kernel and re-arms on each event (3 s retry if it fails at once). Remaining polls: pinned-widget list 2.5 s, theme 5 s. Verified: proxies + watchers run, no load errors. NOT verified on screen: Alt+Tab listing and activation.

98. Alt+Tab shows an icon for the desktop proxy (KWin draws live thumbnails only of mapped, non-minimized windows). Reworked: ONE proxy "Desktop" (no per-widget entries), titled after the widget open full-size ("Desktop" when none). The desktop writes a 640 px snapshot (`/tmp/samurai-desktop-snap.png`) and `/tmp/samurai-desktop-title.json` on expand/collapse/pane/edit changes; the proxy shows both (title watched by inotifywait). The samurai-dock KWin script parks the proxy (found by an invisible U+2063 in its caption) off-screen, skipTaskbar/skipPager/keepBelow, so it stays mapped. Bug fixed: QML id `watch` clashed (null object). Verified: snapshot+title files written, proxy runs, screenshot shows no stray window or taskbar button. NOT verified: Alt+Tab thumbnail actually renders.

99. Alt+Tab thumbnail of the Desktop proxy stayed an icon: the proxy was parked at x=-3000 (wholly off-screen), so it likely never rendered. samurai-dock now parks it with a 2 px column still on the screen (x = screen right edge - 2). NOT verified: thumbnail renders; no visible sliver at the screen edge.

100. Desktop proxy showed only the word "Desktop" on grey: (a) it never read the title/snapshot file at start; (b) `?seq` on a file:// URL is not usable, snapshots now alternate `/tmp/samurai-desktop-snap-{a,b}.png` and the title JSON names the file; (c) bare `arm()` in a handler resolved to the window's `arm` Timer (id clash), so the watcher died on its first event; Timer renamed `armTimer`, calls are `titleWatch.arm()`. Verified: no QML errors, proxy runs, snapshot + title files written. NOT verified: thumbnail renders in Alt+Tab.

101. Alt+Tab Desktop proxy: the thumbnail now draws the live proxy window, but it showed the fallback text because standalone `qml6` blocks synchronous file XHR (plasmashell sets `QML_XHR_ALLOW_FILE_READ`); the taskbar now spawns it with `QML_XHR_ALLOW_FILE_READ=1`. Icon: added `session/samurai-desktop-proxy.desktop` (Icon=user-desktop, NoDisplay) plus a KWin window rule (`kwinrulesrc` group `samurai-desktop-proxy`, wmclass org.qt-project.qml, desktopfile forced). Verified: KWin reports desktopFileName=samurai-desktop-proxy, title follows the open widget ("Console"). TODO: install the .desktop file and the rule from the samurai-desktop-kde package (hand-installed on stealth-dragon only). NOT verified: snapshot visible in the thumbnail.

102. Console tab ✕ appeared only on hover/current, so every tab resized as the pointer moved. It now always reserves its room (opacity 0 when idle; click area disabled while hidden). Alt+Tab proxy icon is now the Samurai sword-and-ring mark (`dashboard/session/samurai-desktop.png`, cropped from the settings logo; hicolor name `samurai-desktop-proxy`). TODO: package the icon, `samurai-desktop-proxy.desktop` and the kwinrulesrc rule in samurai-desktop-kde (hand-installed on stealth-dragon). NOT verified on screen: tab widths, new icon.

103. Console widget could not paste text at all (QMLTermWidget binds no paste key; plain Ctrl+V reaches the ssh'd program, which only knows images). NativeTerminal.qml now has Shortcuts: Ctrl+Shift+V / Shift+Insert -> `pasteClipboard()`, Ctrl+Shift+C / Ctrl+Insert -> `copyClipboard()` (only while the terminal has focus). Plain Ctrl+C/Ctrl+V stay with the program. Verified: loads without errors. NOT verified: an actual paste (needs a real clipboard test by hand).

104. Bringing the desktop forward (Alt+Tab proxy, taskbar Desktop/widget button) left the keyboard with no widget, so typing into the open console needed a click. NativeTerminal now grabs the keyboard (requestActivate + forceActiveFocus, 120 ms debounce) when (a) the desktop window becomes active, or (b) Dashboard's new `focusSeq` is bumped by a "show" request; only if that console is the visible full-size one. Verified: loads without errors. NOT verified: typing works right after Alt+Tab / Desktop click (focus-stealing rules on Wayland may still need the activation token).

105. Alt+Tab left the keyboard on the parked proxy window (it is the activated window, and it is no longer minimized), so typing needed a click. The samurai-dock KWin script now activates the real desktop window (`desktopWindow == true`) whenever the proxy is activated; NativeTerminal then takes the keyboard (finding 104). Verified: activating the proxy leaves the desktop window active. NOT verified by hand: typing right after a real Alt+Tab.

106. Console pane header buttons were bare toolbar buttons (no border, mixed 26/28 heights, text off-centre). New `HeaderButton.qml` (1 px border, hover fill, centred and elided text, height 28) is used for switch/pop out/record/recordings/remote folder/+; tabs are 28 high so the row is one line. Verified on a live screenshot: buttons evenly bordered on one line.

107. Alt+Tab to Desktop popped up another window: finding 105 activated the desktop at the instant the proxy was activated, so the proxy never saw itself active and never sent the show-desktop request. Now the proxy sends the request, and 450 ms later invokes the samurai-dock KWin shortcut `SamuraiFocusDesktop` (kglobalaccel `invokeShortcut`), which activates the desktop window. Verified by a scripted activation: windows minimized, desktop window active. NOT verified by hand: typing right after a real Alt+Tab.

108. Tooltips opened at the pointer, on top of the item they describe (CPU cap in the top bar could not be clicked); ~28 attached `ToolTip.visible/text` uses across the dashboard had the same flaw. New `dashboard/plasmoid/contents/ui/Tip.qml` (below its item with an 8 px gap, clamped to the window, flips above in tall windows when the item sits low) replaces all of them; `Tip.qml` added to the strip package. Rule added to AGENTS.md Gotchas. Gotcha hit while converting: in a child `Tip`, bare `hovered`/`containsMouse` no longer reach the item, use `parent.hovered`. Verified: loads with no QML errors. NOT verified by hand: tooltip placement on screen.

109. Top bar clicks (clock, volume, battery) felt dead or very slow. (a) The inotify request watchers (findings 97) paused 3 s after any event that came within 400 ms of re-arming, and the desktop's own "consume the request" write is exactly such an event, so the next request was dropped for 3 s; now a retry happens only when inotifywait exits non-zero (Dashboard, taskbar, proxy). (b) Mute/volume only changed the indicator on the next status read; the strip now updates `muted`/`vol` at once. (c) The battery readout had no click handler; it opens the Energy/battery KCM. (d) The console widget read /tmp/samurai-dock.json synchronously 10 times a second; replaced by an inotifywait watcher (zero idle work). Measured on stealth-dragon: plasmashell main thread 127 -> 11 CPU ticks per 5 s idle; request file consumed 26 ms after `actions.sh show clock`. Rule: no polling timers under 1 s in dashboard QML; use inotifywait. NOT verified by hand: battery KCM id (kcm_energyinfo) and the felt click latency.

110. Switching windows <-> desktop widgets, and zooming a widget full-size, lagged. Measured on stealth-dragon (plasmashell CPU ticks, 100 = 1 core-second): opening the console full-size cost ~47-67 ticks (0.5-0.7 s), collapsing ~25. Causes: the 280 ms zoom animation resized the whole widget every frame (~17 relayouts, for the console a terminal resize + tmux redraw each time); the Alt+Tab snapshot (full-scene grabToImage + PNG) ran after every change. Fixes: zoom in/out are instant (`ms: 0`); the console's enlarged instance stays alive when collapsed (`lastEnlargedType`); the snapshot is taken once, when the desktop gets covered (window deactivation), the title is a tiny separate write. Result: open ~13-21 ticks, collapse ~12, idle ~5/s. Rule: no per-frame relayout of heavy widgets; instant beats animated. NOT verified by hand: felt smoothness.

111. Mouse wheel did nothing in the console widget (worked full-size). The wheel gate over the grid takes every wheel event, and a WheelHandler that declines an event does not pass it to items below. The gate now has a `containmentMask` that excludes the console you clicked into, so wheel events there reach the terminal scrollback. NOT verified by hand.

112. Console header in the narrow widget could squeeze its buttons below their natural size (borders overlapping, uneven). HeaderButton has `Layout.minimumWidth: implicitWidth`; the tab strip (min 60) and the remote-folder button (min 96) give way first. Verified on a live screenshot of the widget: bordered, one line, same as full-size.

113. Console tab switching lagged: every session had TWO tmux clients (grid widget 187x20 + the hidden full-size copy 284x55), and each tab switch started both (the hidden copy was never gated on visibility; finding 110 even kept it alive). Terminals now start only while their pane is visible (`active: ... && root.visible`). Verified on stealth-dragon after restart: one client per session (185x19). Also: terminal text had no padding (NativeTerminal margins 12/8/8/6) and the first tab's border was cut by the tab strip's clip (ListView left/right margin 2). The default tab is named "Local" (local shell), not "live". NOT verified by hand: tab switch feel, padding look.

114. Performance audit of the desktop and OS (measured on stealth-dragon). Findings and fixes:
 (a) EVERY `DesktopPalette` (every pane, button, dialog; dozens) ran its own timer spawning `sh theme.sh` + awk every 5 s. Now one shared cache (`theme-cache.js`, `.pragma library`): the first palette reads once, the rest apply it; `ThemeWatch.qml` (one per applet root: containment, strip, taskbar) re-publishes only when `kdeglobals` or `samurai/ui.json` is rewritten (inotifywait with an `--include` filter).
 (b) Widgets kept polling while not on screen (another widget open full-size hides the grid): `DesktopState.awake` and `running: root.visible` gates on Monitor, Services, Logs, Shortcuts, Ssh, Media, Messaging, Clock; they read once when they wake.
 (c) Taskbar re-read dashboard.json every 2.5 s -> inotifywait. Strip clock woke every second for an HH:mm display -> wakes on the minute. CPU-cap reader 10 s/2 s -> 30 s/3 s.
 (d) Packaging gaps that would have broken a fresh install: `inotify-tools` was not a dependency (all request/theme/dock watchers need it); ThemeWatch.qml + theme-cache.js not in the strip/taskbar packages; the Alt+Tab proxy's desktop entry, icon and KWin rule (now `kwinrulesrc` in samurai-kde-defaults) were hand-installed only.
 (e) OS defaults (samurai-settings-system): `man-db` and `plocate-updatedb` (8.8 s + 3.7 s of boot-time disk/CPU) now run at idle priority (drop-ins); `NetworkManager-wait-online` (3 s) disabled on first install; sysctl `vm.swappiness 180`, `vm.page-cluster 0`, `vm.watermark_boost_factor 0`, `vm.watermark_scale_factor 125` (Arch wiki zram values), `kernel.nmi_watchdog 0`. samurai-settings-kde: Hidden autostart overrides in /etc/skel for kup-daemon, print-applet, discover notifier, kaccess.
 Measured on stealth-dragon: plasmashell idle CPU 35 -> 5 ticks per 10 s. Rule: no per-instance timers in shared components; one cache + one watcher.

115. Tooltips in the PANEL strip (CPU cap button, battery/volume/clock buttons) opened in the wrong place and blinked on/off. Cause: the panel is a 46 px window; a QtQuick `ToolTip`/`Tip` popup opens outside that window, so it is clipped/re-placed and flickers as the hover state flips. Fix: panel applets use the native `PlasmaCore.ToolTipArea` (placed by the shell, clear of the pointer). `Tip.qml` stays for tall windows (dashboard panes) only. Also: `SqButton.lit` used `checked || highlighted` (undefined at startup, 14 "Unable to assign [undefined] to bool" warnings); now `=== true`. Not verified by hand: needs a real pointer hover on the live panel (no ydotool on the laptop).

116. Wheel over the small (grid) console widget did not scroll its scrollback; only the full-size console did. Cause: the wheel gate (z:10, takes every wheel event for the desktop/list ownership) only stepped aside for the console you had CLICKED into (`focusedPane`), so hover-and-scroll went to the desktop. Now the gate is absent (containmentMask) over every visible console cell, cached cell lookup, no click needed. Not verified by hand: needs a wheel turn over the live widget.

117. CPU cap button showed random values (2.93 GHz), and no menu entry was ticked. Cause: the badge was derived from sysfs `scaling_max_freq`, which also drops when the kernel throttles for heat (and differs per core), so a thermal clamp looked like "a cap of 2.93 / mixed"; the checkable menu items also lost their `checked` binding on first click. Fix: the app stores the cap the user CHOSE in `~/.config/samurai/cpucap.json` (`cap`), the badge/tooltip/ticks show that (`Logic.shownCap`; a reboot reset or an external raise is detected because the hardware limit is above the stored cap, then reality is shown); auto step-down steps down from the stored cap; menu ticks re-bind after click. Test: tests/unit/test_cpucap_shown_cap.py (node). Not verified by hand: clicking a cap in the live menu.

118. Top-bar volume/mute showed a CACHED state, lagged, and desynced on click. Cause: volume came from samurai-desktopd's snapshot (up to two polling intervals old), which overwrote the optimistic click result and missed changes made elsewhere (media keys, apps). Fix: the strip ignores the daemon's volume and waits on the audio server itself: `code/volume-wait.sh` blocks on `pactl subscribe` until the next sink/server event, prints `wpctl get-volume`, exits at once (no leftover process); the strip re-arms and reads once more. No timer while nothing changes; 5 s back-off only if pactl fails. Gotchas found: (a) `pactl subscribe | grep -m1; wpctl` does not return until pactl dies, so the read waited for the NEXT event (that was the "lag"): the script uses process substitution and kills pactl; (b) Plasma's executable engine will not re-run a source string it just finished: each arm adds a counter to the command. Also: the CPU cap button waited a full timer interval ("?") after a shell start for its first reading; it now reads as soon as detection answers. Verified by screenshot: external mute/unmute and 35 % reflect in the bar within 0.5 s, three cycles in a row, and one waiter stays armed. Not verified by hand: clicking mute on the bar (same code path, optimistic then confirmed). Packaging: volume-wait.sh added to the samurai-desktop-kde PKGBUILD.

119. Console widget wheel (follow-up to 116): the gate's `containmentMask` never worked because `function contains(point)` was untyped; Qt only calls the QML mask when the signature is `contains(point: point) : bool` and otherwise ignores it silently (diagnostic log: zero calls). Typed now; confirmed by Genor: wheel over the small console scrolls its scrollback. The earlier "click scrolls the console" came from the same missing mask and is gone with it.

120. CPU cap kept changing under the user. Live: stored cap 3.8 but every core's `scaling_max_freq` read 4.6 GHz again: something resets the limit (reboot, power-profile/AC change, another tool), and the app (finding 117) then showed reality instead of the setting. Fix: the cap is a setting. `CpuCapButton.enforce()` re-applies the stored cap whenever the hardware limit is above it (3 tries, 10 s apart, then it stops and shows reality; `lastAction` says what happened); reads every 10 s while a cap is set. Verified live: raised all cores to 4.6 GHz behind the app's back, 14 s later sysfs was back at 3.8 GHz and the bar showed 3.8 GHz in both screenshots. The culprit that resets it was not identified. Test: tests/unit/test_cpucap_shown_cap.py (9 cases).

121. Could not copy FROM the console widgets (paste INTO them worked). Cause: with tmux `mouse on` a drag selects inside tmux and tmux copies through its `copy-command`; that was EMPTY on stealth-dragon because (a) `wl-clipboard` was not installed (console.sh only sets the command if `wl-copy` exists) and (b) even with it, the tmux server runs without WAYLAND_DISPLAY (started from plasmashell), so a bare wl-copy finds no compositor. tmux's OSC 52 fallback goes to the widget, which ignores it. Fix: `code/clip-copy.sh` finds the wayland socket itself (falls back to xsel), console.sh sets `copy-command "sh <dir>/clip-copy.sh"`, `wl-clipboard` is a dependency of samurai-desktop-kde (the migrator/installer get it through that package). Verified live: wl-clipboard installed, copy-command set on the running server, a real `copy-mode` selection + `copy-pipe-and-cancel` in a throw-away tmux session landed in the Wayland clipboard (wl-paste showed the line), also with WAYLAND_DISPLAY unset. Not verified by hand: the mouse drag itself in the widget. Shift+drag then Ctrl+Shift+C (widget's own selection) is a second route.

122. Copy FROM a console still failed inside Claude Code over ssh (finding 121 only covered tmux's own mouse selection). A program with its own mouse handling (Claude Code, vim) copies with the OSC 52 escape; tmux (`set-clipboard on`) turns it into a paste buffer and forwards the escape to the client, which is the QMLTermWidget, and the widget ignores OSC 52. Fix: `code/clip-watch.sh`, one per desktop session (started from console.sh, guarded by pgrep): a tmux control-mode client (`-C attach -f read-only,ignore-size` on the keeper session) is told `%paste-buffer-changed` for every new buffer, saves it and pipes it through clip-copy.sh. Event-driven, no polling. Verified live: an OSC 52 escape printed in a throw-away tmux pane landed in the Wayland clipboard within 1.5 s, the watcher stayed up, one control client. No terminal restart is needed (watcher started by hand on the running server; console.sh starts it for new sessions). Not verified by hand: selecting text inside Claude Code in the widget. Fallback: Shift+drag, Ctrl+Shift+C.

123. The migrated fish profile (history, autosuggestions, completions) was "lost" in the console. Cause: every console tab ran fish with `fish_history=samurai_<tab>` (and bash/zsh with a per-tab HISTFILE), a private empty history, so the 8 900 entries of the migrated `~/.local/share/fish/fish_history` were invisible there (the data was never lost). Fix: tabs use the user's own history, shared like in any terminal; the fish tab integration (recording, OSC 7 cwd) now keys on `SAMURAI_TAB` (bash/zsh already did) instead of the history name. The few per-tab entries made in the meantime were appended to the shared file (backup `fish_history.bak-amy-20261218`). Verified: a fresh tab sees 5 031 history entries (fish de-duplicates), integration active, `fish_history` unset.
124. ssh from a console tab showed a garbled screen. Likely cause (not seen by me, no screenshot): TERM was `tmux-256color`, which many remote machines lack or have in an incompatible form. The private tmux server now sets `default-terminal xterm-256color` (in every terminfo database); applies to new shells and new ssh connections, not to ones already open. Not verified on the user's own remote machines.
125. The widget font is now `JetBrainsMono Nerd Font Mono` (fallback Noto Sans Mono; package already a dependency via samurai-desktop-base): Noto Sans Mono has no Nerd/powerline glyphs, so prompt symbols and ASCII-art logos fell back to other fonts with a different cell width and overlapped. Not verified visually.
Open: "Connection to myself closed" in the Local tab after restarting tailscale: the Local tab is plain `fish` inside tmux (tabs.json: kind local, command fish); no ssh to itself found in its config. Needs the exact message/screenshot.

126. Text in the console widget was blurry and "squished" (screen scale 1.25). QMLTermWidget paints in whole LOGICAL pixels: at 1.25x each glyph was resampled (blur) and a 7.2 px cell (JetBrains Mono 12 px) was squeezed to 7 px (narrow glyphs). Test (qml6 window + `grabToImage`, no desktop screenshot): the same terminal drawn dpr times larger with a dpr-times larger font and shown at scale 1/dpr is sharp and evenly spaced (a 15 device-px font gives an exact 9 px cell). NativeTerminal.qml now does that; the real dpr is measured with a grab of a 100 px item (width/100), because `Screen.devicePixelRatio` read 2 in the test while the window renders at 1.25. Deployed, loads without QML errors. Not verified by eye in the live widget. Lesson: do not take full-screen screenshots to check UI (one showed the user's private browser tab); grab the item/window from inside QML instead.

127. Closing a console tab never asked, even with an ssh login or a running job in it (the ✕ and middle-click closed at once and killed the tmux session). Now `console.sh busy <id>` lists what runs under the tab's shell (descendants of the tmux pane's process; the tab's own launcher `sh` is ignored) and TerminalPane asks "Close <tab>? Still running in this tab: ssh. Closing the tab ends it." with Keep it open / Close the tab; an idle prompt closes at once. Verified: the verb on live tabs (ssh tabs -> `ssh`, the idle local tab -> empty, a tab running `sleep` -> `sleep`) and the QML loads clean. Not verified by hand: the dialog itself (a click on a busy tab's ✕). Also deployed the SqButton `lit` fix (the 14 startup warnings are gone). Not covered: closing the whole console WIDGET with busy tabs, Ctrl+D inside the shell.

128. Multi-display: a second screen got Plasma's stock folder desktop instead of the widget desktop. Fix: lnf-defaults `[Desktop][org.kde.plasma.desktop] Containment=org.samurai.desktop`. Verified in the VM. Existing folder containments are not converted (docs/MULTI-DISPLAY.md).

129. Multi-display: non-primary screens were inset wrongly (global vs screen-local rect) and every screen showed the same desktop with duplicated duties. Added per-screen modes (main / own / off) remembered per monitor set, one leader instance, width-based columns. Verified in the VM with virtual outputs only.

130. TerminalPane's drop highlight and short message were rows of the ColumnLayout, not overlays ("anchors on an item managed by a layout"). They are now parented to the terminal area. The warning is gone; the drop highlight itself was not exercised.

131. Every Konsole window closed at once (Samurai profile): in `konsole-shell` the shell argument sat after `set -s set-clipboard on`, so tmux rejected the whole command line. Found by the daily-driver VM test on the 2026-12-19 ISO (which has the bug, as does beta-0.0.1.445). Fixed with a unit test; verified in the VM. Stable packages were built before the script existed in this form.

132. `samurai update` stopped at interventions-pre on ISO-installed systems: 0002-snapper-wheel was copied by the installer but owned by no package. Now shipped by samurai-tools 58. Found in the beta upgrade VM test.

133. A clean install has no `ssh` client, so every host in the console's SSH list ended with "ssh: command not found". `samurai-desktop-kde` 24 depends on `openssh` (client use; no server is enabled). Found by clicking through the merged console in the VM.

134. After clicking a tab, new tabs were no longer shown: the pane assigned its own `activeId`, cutting the binding. Selection now goes through the desktop; closing returns to the tab used before.

135. Ctrl+D did not close a tab (the widget restarted the ended shell). `console.sh ended` now tells an ended program from a lost client.

136. After a reboot, `s` at the restored-tab prompt read as "ssh" but opened a local shell, and a hand-typed ssh was not remembered. The key is now `l`; desktopd 17 keeps the ssh command line per tab.

137. The console's Connect button lost its left border; the panel read as SSH-only. Now "Open": Saved (profiles, scripts), SSH, AI agents, Settings.

138. The taskbar's Desktop button left an enlarged widget open.

139. Telegram could not be started from the Messaging widget: its id `org.telegram.desktop.desktop` was trimmed to `org.telegram`. desktopd 17.

140. Messaging widget: enlarged, the apps are tabs and the chosen app's window is held over the widget (`code/embed.sh`, a one-shot KWin script). Checked in the VM with Telegram only.

141. .pacnew/.pacsave files had to be merged by hand in a terminal. New "Merge config files" app (Meld).

142. AI agents panel kept the previous tool's sessions after switching. It now clears, says it is refreshing and loads the chosen tool's list.

143. Do Not Disturb (and the gaming power profile) showed the daemon's sample, seconds late. Both now follow the system over D-Bus (`ui/LiveSwitch.qml`). DND checked in the VM; the power profile was not (no UPower profiles there). Media play state still comes from the daemon.

144. First visual sweep: endless "Opening" in Messaging, lone Downloads button, unseparated service rows, stock rounded buttons in the AI panel.

145. Desktop too small at 100% on the 16" 1440p panel (text 9-12 px, bars 46 px). The palette now has a 1.25 base density for text and geometry; both bars follow the bar slider. Tuned on the laptop.

146. Dialog subtitle drawn over its title (OverlayCard) once text grew; now stacked.

147. plasmashell aborted once at start (std::bad_alloc in QQuickItemGrabResult::render, the console's scale probe racing item teardown, NativeTerminal.qml `dprProbe`). 1 of about 25 restarts on 2026-12-19; NOT fixed.

148. plasmashell at 99% CPU when idle, laptop hot (predates the sizing work, desktop-kde 29): Homebrew `gdbus` first in PATH cannot reach the system bus, `dbus-wait.sh power wait` exited 0 at once and was re-armed in a loop, each round adding new executable DataSource names. Fixed: `/usr/bin/gdbus`, fail when the monitor ends, names reused.

149. The S on the start button sat off-centre after the 100% sizing (finding 145): the Canvas grew, its drawing stayed in a fixed 30 px grid. Now `StartMark.qml`, scaled to its size; rendered at bar sizes 70-200% at 125%.

150. Steam toasts cover the taskbar. The panels do reserve their space (`_NET_WORKAREA` 0,58 2560x1324); Steam places its own toast windows from a usable area it keeps itself, and a KWin script cannot move override-redirect windows. `samurai-toast-place` moves them inside the work area. Not yet seen on a real Steam toast.

151. plasmashell SIGSEGV 37 s after boot (2026-12-20 10:54:07, desktop-kde 38): `QQuickItemGrabResult::render` -> `postEvent` on the render thread while the main thread ran deferred deletes and the terminals had just been made; same probe as 147 (likely: the stack does not name the caller; the restarted shell logged `grabToImage: item has no QML engine` from it). Fixed in desktop-kde 41: the console reads `Window.devicePixelRatio` (Qt 6.11+) and grabs nothing; the Alt+Tab snapshot waits 10 s, needs a shown window and runs one at a time. Messengers come back after a shell restart (journal 09:32:42 exit, 09:32:48 started again; after this crash all three connected to the new shell): no change.
