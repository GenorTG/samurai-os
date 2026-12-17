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
