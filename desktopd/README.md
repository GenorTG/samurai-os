# samurai-desktopd

One sampler for the Samurai desktop instead of a shell script per widget per refresh.

- Writes `$XDG_RUNTIME_DIR/samurai-desktop/state.json` once a second (atomic rename):
  CPU, memory, swap, load, uptime, CPU temperature, battery, network bytes, volume, GPU
  (amdgpu sysfs; NVIDIA via `nvidia-smi` every 3 s, and never while the card is
  runtime-suspended), messengers with unread counts, the gaming switches (tools present,
  game mode unit, overlay, Steam running with MangoHud, power profile) and the MPRIS
  player (title, artist, state, position).
- GPU: NVML in-process, held while the card is busy and released after a minute idle (an
  open handle keeps it from runtime suspend; nvmlInit forks nvidia-modprobe, so it is not
  re-initialised every sample). `nvidia-smi` only when NVML is missing.
- Measurement aid: `SAMURAI_DESKTOPD_SKIP=media,gaming,messaging`.
- D-Bus `org.samurai.Desktop1` at `/org/samurai/Desktop`: `Snapshot() -> s` (JSON),
  `Activate(id) -> s`, `SetDnd(b) -> b`, signal `Changed(s topic)`.
- CLI: `samurai-desktopd ctl snapshot | activate ID | dnd on|off`.

Messenger counts come from each app's StatusNotifierItem title/tooltip (Whatsie writes
"Whatsie — N unread"); an app that only paints its icon reports `unread: null` plus
`attention`, never a made-up 0. Activate starts the desktop entry again (the known
messengers are single-instance) and then raises the window through a KWin script, since
Wayland refuses an app focusing itself without an activation token.

Console tabs (`terminals.rs`, `rec.rs`, `shell/`, `fish/`): per tab the folder (tmux
`pane_current_path`), for ssh tabs the remote folder (the remote shell's OSC 7 in tmux
`pane_path`, when it names another host: `<id>.rcwd`, used by console.sh to reconnect into
it), scrollback and history scrubbed of secrets. Recording, OSC 7 and OSC 133 come from the
fish hook (`vendor_conf.d`) and, for bash and zsh tabs, from `/usr/lib/samurai/console/`
(`bashrc` via `--rcfile`, `zsh/` via `ZDOTDIR`; the user's own startup files load first).
`remote-hook.sh` is piped to a remote host over ssh only from the tab menu (opt-in).
