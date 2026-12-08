# Moving an Arch-based machine to Samurai OS

Goal: nothing is lost and nothing is downloaded again. This means no bulk data is copied, ever.

## Assessment of what exists

`samurai adopt` (`updates/samurai-adopt`) brings an install made by an older Samurai release up to
the current defaults. Its preflight **refuses any system without `samurai-release`**, it reads
the stored install profile `/var/lib/samurai/install-profile.toml`, and it only adds packages.
So it is the right engine for the last step (planner, preview, snapshot, one `pacman -Syu`), but
on its own it cannot convert a Garuda/EndeavourOS/CachyOS/Arch system: that system has no
profile, the wrong repositories, the wrong boot loader and distro packages that Samurai has
to replace. The disk planner (`installer/disk/samurai_disk`) already has per-partition
`action = "keep"` with a mount point (manual mode). It cannot yet create a new btrfs root
subvolume beside an existing one.

## Three paths, chosen per machine

| Path | What happens | Copies | Way back | When |
|---|---|---|---|---|
| **A. Adopt in place** | `samurai migrate adopt`: preflight → snapshot → add Samurai repos and keyrings → install `samurai-release` + a synthesized install profile → map packages (pkgmap) → `samurai adopt` → switch boot loader and kernel last | nothing | snapshot rollback (btrfs/snapper; rsync fallback for ext4) | the source is Arch-based (not Manjaro or Artix), on btrfs, and its /etc is in good shape |
| **B1. Reinstall beside the old root (btrfs)** | the installer keeps the btrfs partition and creates `@samurai` next to `@`; it keeps `@home` and the user's data subvolumes and mounts them at the same paths; `migrate import` applies the small bundle | the bundle only (MBs) | the old `@` stays bootable until it is deleted | a clean system is wanted, or adopt preflight fails; btrfs root |
| **B2. Reinstall, format root only** | the installer formats only the root partition; the data partitions are kept and mounted at the same paths; bundle import | the bundle only | none on the root (the bundle is the backup) | ext4/xfs root, or a separate /home partition |

Recommendation: **B1 for btrfs machines** (that covers all of Genor's): it ends in the same
clean state as a new install, the old system stays one boot entry away, and it copies no more
than A does. **A** is for when even a reboot into the installer is unwanted, e.g. headless
nodes. **B2** is for everything else.

## Decided flow (Genor 2026-12-07): migration prep app → prepared USB → installer migration mode

1. **`samurai-migrate-prep`** runs on the old system (any Arch distro: a package in [samurai]
   and a static binary download). It is a Rust CLI first (`samurai migrate prep …`), plus a
   small Kirigami GUI (the toolbox-gui stack). The wizard:
   scan → choose per item (packages grouped native / Chaotic / AUR / Flatpak with keep/drop
   defaults and suggested swaps such as AUR `python3xx` → `/opt/samurai/python`; Docker
   containers, volumes and VMs one by one; browsers; identity; Steam/ComfyUI) → choose the
   disk plan (same-disk btrfs: new root subvolume, keep `@home`; or another disk) and
   encryption → choose the desktop (Samurai, "Your KDE", which one is the default) → download
   the ISO and check its signature and checksum → write the USB.
2. **The USB** holds the unmodified ISO image plus an extra partition labelled
   `SAMURAI-MIGRATE` with `answers.toml` (all choices, no secrets) and, only when the target is
   another disk or machine, the age-encrypted bundle.
3. **The installer** finds `SAMURAI-MIGRATE` and starts migration mode with those answers. On
   a same-disk btrfs migration it mounts the OLD root subvolume read-only and reads the live
   state from it at install time (`samurai migrate import --from-root <old @>`), so nothing
   goes stale between preparing the stick and installing. The bundle is used only for
   cross-disk and cross-machine moves.
4. **The desktop**: the user's KDE config is kept as a "Your KDE" session/profile next to the
   Samurai desktop. Both can be picked at login; the wizard sets which one is the default.
   Built as `samurai-session` (samurai-settings-kde 0.1.0-7): one Plasma, two login entries
   (`/usr/share/wayland-sessions/{samurai,samurai-your-kde}.desktop`). Each session keeps its
   own copy of the files that shape the desktop (appletsrc, plasmashellrc, plasmarc, kdeglobals,
   kwinrc, kwinrulesrc, kglobalshortcutsrc, khotkeysrc, kscreenlockerrc, ksplashrc, breezerc,
   kcminputrc, ksmserverrc, `samurai/theme-applied|wallpaper-asked`) under
   `~/.local/share/samurai/sessions/<name>/` (0700); the login entry swaps them in before Plasma
   starts. Application settings are shared. The first Samurai login of a migrated user starts
   from Samurai's defaults (first-login panel layout); `samurai-theme-once` and
   `samurai-plasma-layout` never touch the Your KDE session (`SAMURAI_SESSION=your-kde`).
   The installer's migration mode runs `samurai-session capture your-kde` as the user and
   `samurai-session default <answers desktop.default>` (SDDM `state.conf` preselection).

### The prep wizard (toolbox page "Move to Samurai")

A client of the CLI, nothing more: `migrate scan --json` (user, or `migrate-scan` through the
helper for root-only state) → item checkboxes, desktop default, encryption (in-place only with a
confirmed backup) → `migrate answers --out ~/samurai-migrate/answers.toml --desktop … --skip …
--add … [--encryption reencrypt-in-place --backup-confirmed]` → `migrate prep fetch --dir
~/samurai-migrate` (signature + checksum) → `migrate prep disks --json` (removable/USB disks
only, with the reason one is refused) → helper verb `migrate-usb` = `migrate prep usb --yes
--iso <*.iso> --answers <*.toml> --target </dev/disk>` (fixed field order, plain absolute
paths, never `--force-fixed-disk` or an image file; the CLI still refuses mounted, small or
fixed disks). Per-package keep/drop is CLI-only for now (`--drop-pkg/--keep-pkg`).

### Encryption during a migration (question 9)

- **"Shrink btrfs → new LUKS partition → btrfs send/receive → delete the old one → grow"** is
  not sound on a single-partition disk. A partition grows only into free space *after* it.
  The new LUKS partition sits after the shrunk btrfs, so once the old one is deleted the free
  space lies *before* the LUKS partition and it cannot grow into it. Moving it means a
  second full copy (or a slow, risky partition move). Both copies need ≥ used space free, so
  with 1.2 TiB used on 1.8 TiB it does not fit at all.
- **`cryptsetup reencrypt --encrypt --reduce-device-size 32M`** (LUKS2, in place) encrypts the
  existing partition where it is. It needs 32 MiB at the end of the partition: btrfs is shrunk
  by that first. It runs offline from the installer (the file system must not be mounted),
  is resumable after a power cut (LUKS2 keeps a checkpoint in its header), and takes roughly
  as long as reading and writing the used blocks once. It remains a whole-disk rewrite, so
  the wizard requires a confirmed backup of anything irreplaceable first. **This is the
  supported option.**
- **"New root only on LUKS"** cannot work on one shared btrfs partition: `@home` and the new
  root are on the same partition.
- Choices offered: keep the layout unencrypted (default), or encrypt the whole btrfs
  partition in place (reencrypt, backup confirmation required). stealth-dragon: no encryption.

### Per-machine answers (stealth-dragon)

Same-disk btrfs, new root subvolume, keep `@home`. nvme0n1 ignored. Absent Steam libraries
and the stale `qweqwe*` mounts dropped. No Docker containers or VMs. Chromium, Firefox and
Thunderbird kept. machine-id kept. Limine + Samurai snapshots + linux-cachyos. No
encryption. Packages kept with per-package choice; Chaotic-AUR on. Firewall: firewalld (Samurai's
default) AND OpenSnitch (`config.opensnitch`: package, `/etc/opensnitchd` rules/config, UI
autostart) — independent options; the VM rehearsal must prove they coexist on nftables
(OpenSnitch's own table/queue rules + firewalld zones, priorities, UI prompts still firing). Desktop: "Your KDE" + Samurai. No downtime now: the real run starts only when the prep app
is finished and the whole chain is VM-proven (prep app on a Garuda-like VM → custom USB
image → boot it → migrated Samurai, everything checked); then Genor picks a window.

## Data-safety audit: stealth-dragon (from the sudo scan, 2026-12-07)

Genor's first requirement: lose nothing, copy no bulk data. Every partition and subvolume, and
what the migration does with it (apparent sizes from `du -sxb`; btrfs "used" is compressed):

| Where | Size | Migration | Lost? |
|---|---|---|---|
| nvme1n1p1 ESP vfat (GRUB) | 300 MiB, <1 MiB used | **kept untouched** (too small for Samurai's kernels, GRUB stays) | no |
| nvme1n1p2 btrfs | 1.75 TiB, 1.26 TiB used | **kept, never formatted** | no |
| ├ `@` (Garuda root) | rest of the used space (incl. Docker 5.4 GiB, libvirt, snapper snapshots) | snapshot `@migrate-safety`, then **renamed** `@old-garuda`; bootable from Limine | no |
| ├ `@home` | 1.49 TiB (Steam 256 GiB, ComfyUI 326 GiB, Firefox 7.5 GiB, Thunderbird 5.7 GiB, dotfiles 62 GiB) | snapshot `@migrate-safety_home`, **kept** and mounted at /home | no |
| ├ `@root` | 1.4 GiB | snapshot, **kept** at /root | no |
| ├ `@srv` | 0 | snapshot, **kept** at /srv | no |
| ├ `@cache` | 19.8 GiB (pacman cache) | **renamed** `@old-garuda_cache` (Samurai gets a new `@cache`) | no |
| ├ `@log` | 142 MiB | **renamed** `@old-garuda_log` | no |
| ├ `@tmp` | 0 | **renamed** `@old-garuda_tmp` | no |
| nvme1n1p3 swap | 68.8 GiB | **deleted → new 2 GiB ESP** (zram replaces disk swap) | swap contents only |
| nvme0n1p1 ext4 (unmounted) | 232 GiB | **not touched** (Genor: ignore) | no |
| nvme0n1p5 swap, p2 extended | 1 GiB | not touched | no |
| sdd1 exfat (USB stick, 31 GiB) | — | not touched; unplug it before installing | no |

Guards in code, not only in this table:
- `disk.may_destroy` in the profile lists the partitions whose contents may go (here: the swap
  partition). The planner refuses any plan that would lose a partition not in that list, or
  format an existing partition (`plan.py`, tested in `tests/unit/test_disk_migrate.py`).
- Before the first write the engine takes read-only snapshots `@migrate-safety*` of `@` and of
  every kept subvolume (btrfs snapshots share extents: no space used until files change).
  It refuses to run if they already exist.
- The installer shows the plan and requires typing the computer's name.
- After the install `samurai migrate rollback` gives the old names back; the snapshots stay
  until the user deletes them.

## The bundle (`samurai migrate export`)

- A checklist of items (`samurai migrate scan`). Every item has an id, a size, a secret flag
  and a "how": `copy` (small state goes into the bundle), `keep-in-place` (bulk data that only
  gets registered again: Steam libraries, ComfyUI, Docker, VM disks) or `info`.
- `bundle.tar` = `manifest.json` + the files under `files/<absolute path>`, keeping owner, mode,
  xattrs and ACLs. It is encrypted with `age` (passphrase, or `-r` recipient), written 0600, and
  its contents are never logged. Files on a partition that is kept are listed, not copied.
- Before export: tailscaled is stopped (so the state file is consistent) and the browsers must
  be closed (the scan reports which are running).

## Import (`samurai migrate import <bundle> [--dry-run]`)

It is idempotent and reports item by item (`applied`, `already`, `skipped: why`). In order:
users/groups (same uids) → hostname/locale → fstab entries of kept drives (by UUID) → /etc
files → NetworkManager → identity (host keys, Tailscale, machine-id when chosen) → packages
(pkgmap: repos, Chaotic if needed, AUR through yay as the user) → units (re-enable) →
apps (Steam `libraryfolders.vdf`, ComfyUI venv check/rebuild, Docker/libvirt re-register).

## Identity notes (checked against vendor docs)

- **Tailscale**: the node keys are in `/var/lib/tailscale/tailscaled.state`. Tailscale's own
  docs on secure node state storage
  (<https://tailscale.com/docs/features/secure-node-state-storage>) describe copying that file
  as cloning the node, so a copied state is the same node: same IP, same name. Since 1.86,
  `--encrypt-state` seals the file to the TPM. It is on by default in 1.90.2–1.92.4 and opt-in
  from 1.92.5. A sealed state opens only on the same TPM. On the same PC after a reinstall it
  survives unless the TPM was cleared; on another PC the node has to log in again. The scan
  reports which case applies (it needs sudo for that). The old system must never run again
  with the same state: two nodes with one key fight over it.
- **Chromium family**: cookies and passwords are encrypted with a key held in the OS keyring
  (KWallet or GNOME keyring). Carry `identity.kwallet`/`identity.keyring` along with the
  profile, and keep the same login password, or the keyring will not unlock.
- **sshd host keys**: copied with their modes (0600 for private keys). The test asserts the
  fingerprints are identical.

## Scanner rules

The scanner is read-only. Secrets are listed by path, size and public fingerprint only.
ComfyUI's `user/ input/ output/ temp/` are never opened: the walker stops at the checkout root
and reads only `models/` (sizes) and `custom_nodes/` (names).

## Old system: the way back

The renamed old root stays bootable: `samurai migrate old-system` (run by the installer)
copies its kernels, microcode and initramfs images to `<new ESP>/old-<id>/` and appends a
Limine entry "Old system: <distro> (<kernel>)" LAST (Limine boots the first entry), with
`rootflags=subvol=@old-<id>`. Its fstab inside the old root is rewritten for the renamed
subvolumes (the original stays as `fstab.pre-migrate`); entries of devices that are gone
(the former swap) are commented out. `samurai boot` keeps entries it did not write.
`sudo samurai migrate rollback` (preview first, `--yes` to act) moves Samurai's subvolumes
aside as `@samurai-rolled-back*`, gives the old ones their names back, restores the old
fstab and makes the old entry the default with `rootflags=subvol=@`.

## Excluded installs

`[items] exclude` in the answers names installs on kept drives the new system must not take
over. `openclaw-node` (stealth-dragon): its user unit, the enable symlink and `~/.openclaw`
(identity) move to `~/.local/share/samurai-migrate/excluded/openclaw-node/`, never deleted.
A fresh node is set up later with `samurai openclaw node` (docs: `openclaw connect`,
`openclaw node install`, cli/node.md).

## Defaults and shared services

- The kept `/home` keeps `mimeapps.list` and `kdeglobals`; the installer never writes into an
  existing home (postinstall only adds unit symlinks). The old default browser pre-fills
  the installer's browser choice (`[apps] default_browser`).
- Samba: `/etc/samba` and `/var/lib/samba/private` (Samba users) are imported; shares on
  kept subvolumes keep working. Syncthing and Sunshine keep their config in the kept home;
  their packages come through the package mapping (Sunshine: AUR, after the first boot).

## Status

- [x] `samurai migrate scan` (Rust, `samurai-core::migrate`), package mapping, unit tests
- [x] sample run on stealth-dragon: `docs/migration/stealth-dragon-inventory.md`
- [x] `export --out F [--recipient K|--passphrase] [--keep PATH] [--only/--skip] [--dry-run]`:
      age-encrypted tar (`--numeric-owner --xattrs --acls`), created 0600, tailscaled stopped
      while it is read; only ids and counts are printed
- [x] `import BUNDLE [--identity F] [--root DIR] [--only/--skip] [--aur] [--dry-run]`: stage in
      `<root>/var/lib/samurai/migrate` (0700, removed after), ordered items, `applied/already/
      skipped/FAILED` per item, log `last-import.txt`. Merges: users (same uid + hash, groups
      by name), fstab (data mounts whose device is present), Steam `libraryfolders.vdf`; /etc
      takeover skips the old distro's boot/repo/PAM files; system files keep `.pre-migrate`
- [x] `tests/migrate/container_roundtrip.sh <bin>`: two fresh Arch containers, export → dry run
      changes nothing → import → second import all `already`; host key, tailscale state, NM
      mode, user, Firefox, dotfiles verified
- [x] VM source fixture `tests/vm/migrate_source.py` (Arch cloud image + cloud-init)
- [x] `tests/vm/test_migrate.py` (B2: new root disk + kept data disk) PASSED 2026-12-07 (run mig10):
      export on an Arch source → Samurai offline install → dry run changes nothing → import →
      second import all `already` → reboot: ed25519 host key + tailscaled.state identical,
      tailscaled active, custom unit active, uid 1000 + old password, /mnt/games mounted by
      UUID with identical game data, Steam library registered, NM file 0600, Firefox history
      canary present. It found and fixed 4 import bugs (core units enabled, Steam not
      idempotent, root-owned `~/.local`, parent dir ownership).
      Not covered offline: package installs (dead mirror) — needs an online run.
- [ ] installer: "Migrate from an existing system" (disk planner: btrfs new-root-subvolume
      layout + keep subvolumes; bundle picker; import with `--root /mnt`)
- [x] prep app (wizard CLI+GUI, ISO download + signature check, USB writer with the
      `SAMURAI-MIGRATE` partition), `answers.toml` → installer migration mode (`--from-root`)
- [ ] B1 VM scenario (same-disk btrfs, keep `@home`, ComfyUI unit + port), Garuda-like source
- [x] OpenSnitch + firewalld coexistence check in the rehearsal (Garuda chain VM 2026-12-07)
- [x] "Your KDE" session/profile copy (`samurai-session`, settings-kde 0.1.0-7; chain VM logs in to both)
- [ ] `migrate adopt` (path A) + VM test on a source snapshot
- [ ] packaging: samurai-tools depends on `age` (parent)
