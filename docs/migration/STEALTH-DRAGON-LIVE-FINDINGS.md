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
