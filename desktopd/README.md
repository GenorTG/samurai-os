# samurai-desktopd

One sampler for the Samurai desktop instead of a shell script per widget per refresh.

- Writes `$XDG_RUNTIME_DIR/samurai-desktop/state.json` once a second (atomic rename):
  CPU, memory, swap, load, uptime, CPU temperature, battery, network bytes, volume, GPU
  (amdgpu sysfs; NVIDIA via `nvidia-smi` every 3 s, and never while the card is
  runtime-suspended), and messengers with unread counts.
- D-Bus `org.samurai.Desktop1` at `/org/samurai/Desktop`: `Snapshot() -> s` (JSON),
  `Activate(id) -> s`, `SetDnd(b) -> b`, signal `Changed(s topic)`.
- CLI: `samurai-desktopd ctl snapshot | activate ID | dnd on|off`.

Messenger counts come from each app's StatusNotifierItem title/tooltip (Whatsie writes
"Whatsie — N unread"); an app that only paints its icon reports `unread: null` plus
`attention`, never a made-up 0. Activate starts the desktop entry again (the known
messengers are single-instance) and then raises the window through a KWin script, since
Wayland refuses an app focusing itself without an activation token.
