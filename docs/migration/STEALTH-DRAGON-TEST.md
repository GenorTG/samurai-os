# Migration test on stealth-dragon: the GUI route (and the CLI route)

Goal: prove the whole prep chain on the real machine **without changing its disks**: Samurai
Migrate (the app) scans, takes the choices, downloads and verifies the release, writes the
stick; the stick boots; the installer's migration screen shows the summary; **Cancel**.
Only the USB stick (`/dev/sdd`, 31 GiB) is overwritten. Commands on stealth-dragon are fish.

## GUI route (Samurai Migrate)

Release: **v0.0.1.326** <https://github.com/GenorTG/samurai-os/releases/tag/v0.0.1.326>, the first
release whose installer has the migration mode (v0.0.1.272 and older have none). Its assets:

| File | sha256 |
|------|--------|
| [`samurai-os-2026.12.09-online-x86_64.iso`](https://github.com/GenorTG/samurai-os/releases/download/v0.0.1.326/samurai-os-2026.12.09-online-x86_64.iso) | `64486c7700c958af2bb8022efec7ae423381af2ff606b38e72707931b93d1057` |
| [`samurai-migrate-0.1.0-5-x86_64.tar.gz`](https://github.com/GenorTG/samurai-os/releases/download/v0.0.1.326/samurai-migrate-0.1.0-5-x86_64.tar.gz) | `647e4c62b14e0147af68339553b0710be6b7a60c98145db857d46c10de1c1188` |
| `samurai-os-2026.12.09-offline-x86_64.iso` (joined from `.001`…`.005`, 7.8 GB) | `469817dadef72fae36698d08d548ebd0e30173522581ccd8f9163a15819348f0` |

`SHA256SUMS` and `SHA256SUMS.sig` are on the same page; the app's **Download and verify** takes
the latest release's online ISO and refuses it unless the signature and checksum match.

### 1. Get the app: either way works

**A. No install** (nothing on the system changes):

```fish
cd ~/Downloads
set R https://github.com/GenorTG/samurai-os/releases/download/v0.0.1.326
curl -fLO $R/SHA256SUMS; curl -fLO $R/SHA256SUMS.sig
curl -fLO $R/(curl -fsL $R/SHA256SUMS | string match -r 'samurai-migrate-\S+\.tar\.gz' | head -1)
sha256sum -c --ignore-missing SHA256SUMS           # the tarball line must say OK
gpg --verify SHA256SUMS.sig SHA256SUMS              # Samurai OS build key (docs/KEYS.md)
tar -xzf samurai-migrate-*-x86_64.tar.gz
./samurai-migrate/run                                # or: sudo ./samurai-migrate/run
```

**B. The package** (pulls only Qt6/Kirigami from Arch, no `[samurai]` repository):

```fish
curl -fLO https://repo.smart-samurai.pl/samurai/x86_64/(curl -fsL https://repo.smart-samurai.pl/samurai/x86_64/ | string match -r 'samurai-migrate-[0-9][^"]*-x86_64\.pkg\.tar\.zst' | tail -1)
sudo pacman -U samurai-migrate-*.pkg.tar.zst
samurai-migrate                                       # also in the app menu: "Samurai Migrate"
```

### 2. Click through (nothing on this PC changes)

1. **This system**: "Garuda Linux on stealth-dragon · btrfs · grub". Press **Scan as
   administrator** (password dialog): Tailscale, Docker, /var/lib/bluetooth etc. become visible.
2. **What comes along**: untick `services.docker` and `services.libvirt` (no containers, no VMs);
   tick `config.opensnitch`. The `leftover.*` rows are the state only `@` holds (see
   stealth-dragon-inventory.md "Nothing left behind").
3. **Packages**: 394 of 432 kept. GRUB, linux-garuda/zen, snapper-support, ufw and Garuda's own
   packages are unticked; Docker/libvirt packages follow step 2.
4. **Desktop and encryption**: **Your KDE**, keep the disk unencrypted.
5. **Left behind**: read it; everything listed stays in `@old-garuda` (nothing is deleted).
6. **Save the answers**: `~/samurai-migrate/answers.toml`.
7. **Samurai OS image**: **Download and verify** (newest GitHub release, signature + checksum).
8. **USB stick**: pick `/dev/sdd` (the 31 GiB stick; disks inside the PC are never offered),
   **Write the stick…** → **Erase and write** → password → "The stick is ready".

### 3. Boot the stick, read the summary, cancel

1. Reboot, pick the stick in the firmware boot menu. The live Plasma desktop starts; connect
   the network.
2. Start **Install Samurai OS** from the desktop. The installer finds `SAMURAI-MIG` and opens
   on **Move stealth-dragon to Samurai OS**: the disk now/after, the subvolumes (`@home`,
   `@root`, `@srv` KEPT; `@` RENAMED to `@old-garuda`; `@samurai` NEW), the safety snapshots
   (`@migrate-safety*`), your answers and the packages left out. Photograph it.
   Check: nvme0n1 absent; the swap partition is the only thing that becomes the new ESP.
3. Press **Cancel**. The welcome page says "Migration cancelled: nothing was written to any
   disk". Close the installer, `sudo poweroff`, remove the stick, boot Garuda, check
   `sudo btrfs subvolume list /` and `systemctl --failed` are as before.

Proven in VMs first: `tests/vm/test_migrate_app.py` (app on the Garuda-shaped VM, tarball +
package + root run + click-through) and `tests/vm/test_migrate_installer_gui.py` (cancel: the
disk image is byte-identical afterwards; confirm: the full chain checks pass).

## CLI route (no GUI)


Goal: prove the prep chain on the real machine **without installing anything and without
changing its disks**: a static `samurai` binary in `~/.cache`, the wizard (CLI), release
fetch + signature check, writing the stick, booting it, reading the installer's pre-flight
summary, and **cancelling** at the confirmation. Only the USB stick is overwritten.

Built from branch `merge-migrate` (main + migrate, 2026-12-08). Commands for stealth-dragon
use fish syntax; the stick device must be read off `prep disks`, never guessed.

### What runs where

The CLI route is the same backend the app uses (the app only calls `samurai … --json` and the
helper verbs `migrate-scan` / `migrate-usb`): use it when no display is available, or to
compare. The terminal installer (`sudo samurai-install` on the live medium) shows the same
summary as text and asks for the computer's name.

### Inputs (prepared on genorbox1)

| File | sha256 |
|------|--------|
| `.tmp/samurai-static-merge` (musl, static-pie, stripped, 1.6 MB) | `eaabdf4fd455a8c88b6a88365ea13566699bab97dc5dacba4cc0bec0fb96b4b2` |
| `build/iso-merge-online/samurai-os-*-online-x86_64.iso` | see `build/iso-merge-online/*.sha256` |

`prep fetch` downloads the **published** latest release. Until the merged ISO is released,
that ISO's installer has no migration mode (no `SAMURAI-MIG` detection), so step 4 checks the
download path but the stick in step 5 is written from the merged online ISO copied over.
After the release, use the fetched ISO for both.

### 1. Copy the binary and the ISO (genorbox1, bash)

```bash
cd ~/projects/samurai-os-migrate
ISO=$(ls build/iso-merge-online/*.iso)
ssh stealth-dragon 'mkdir -p ~/.cache/samurai-test/iso'
scp .tmp/samurai-static-merge stealth-dragon:.cache/samurai-test/samurai
scp "$ISO" stealth-dragon:.cache/samurai-test/iso/
```

### 2. Check them (stealth-dragon, fish)

```fish
cd ~/.cache/samurai-test
sha256sum samurai iso/*.iso      # compare with the table above
chmod 755 samurai
./samurai --version              # "samurai (unpackaged copy, not installed from samurai-tools)"
which dd sfdisk mkfs.fat mcopy gpg   # prep usb refuses before writing anything if one is missing
```

If `mkfs.fat` or `mcopy` is missing, that is a real finding for a stock Garuda: note it, then
`sudo pacman -S dosfstools mtools` is the only package change this test allows (ask Genor first).

### 3. Wizard: scan and answers (read-only on the system)

```fish
cd ~/.cache/samurai-test
sudo ./samurai migrate scan --out scan.json        # root: sees Tailscale, NM secrets, Docker
./samurai migrate scan --json --no-sizes | head -c 2000
# stealth-dragon's choices (docs/MIGRATION.md "Per-machine answers"): Your KDE kept as a
# session, Chaotic-AUR on, OpenSnitch config kept beside firewalld, no encryption
sudo env SUDO_USER=$USER ./samurai migrate answers --out answers.toml \
    --desktop your-kde --encryption none --chaotic --add config.opensnitch
less answers.toml
```

Check in `answers.toml`: `format = "samurai-migrate-answers/1"`, `host = "stealth-dragon"`,
`[disk] device` = the Garuda disk (not `nvme0n1`), `btrfs_uuid` = `5ad44895-…`,
`old_root = "@"`. No secret values anywhere (`grep -i -E 'key|pass|token' answers.toml`
shows only names/paths).

### 4. Fetch + verify the published release

```fish
cd ~/.cache/samurai-test
./samurai migrate prep fetch --dir fetch        # online ISO; --offline for the 4 GB one
ls -la fetch
```

Expected: exit 0, the verified ISO path printed, and the ISO, `SHA256SUMS`,
`SHA256SUMS.sig` in `fetch/`.
A bad signature or checksum deletes the download and says so; nothing is kept.

### 5. Write the stick

```fish
cd ~/.cache/samurai-test
./samurai migrate prep disks --json      # the stick, with any reason it is refused
lsblk -lno NAME,SIZE,TRAN,MODEL,MOUNTPOINTS
# set DEV to the stick from both outputs above (e.g. /dev/sdd), never a disk of the PC
set DEV /dev/sdX
sudo ./samurai migrate prep usb --iso (ls iso/*.iso) --answers answers.toml --target $DEV
# it prints the erase plan and asks; answer yes only if $DEV is the stick
sync
lsblk -o NAME,SIZE,LABEL,FSTYPE $DEV     # ISO partitions + a FAT partition labelled SAMURAI-MIG
```

### 6. Boot it and read the pre-flight summary

1. Reboot, pick the stick in the firmware boot menu. The live Plasma desktop starts.
2. Connect the network (the online installer checks a package server before the summary).
3. Open Konsole and run the terminal installer (the GUI installer has no migration mode):

   ```bash
   sudo samurai-install
   ```

   It finds `SAMURAI-MIG` itself, mounts the old root **read-only**, builds the profile from
   it (`samurai-migrate-profile`), validates it, runs the disk check (`samurai-disk check`,
   writes nothing) and prints the preview: every partition and subvolume as KEPT / RENAMED /
   LOST, then:

   ```
   Your files stay where they are. Read-only snapshots of the old system and of every
   kept subvolume are taken before anything else; only the partitions listed as LOST change.
   Type the computer's name (stealth-dragon) to migrate it:
   ```

4. Photograph or copy the preview. Check: `@home` and the data subvolumes KEPT, `@` RENAMED
   (old system stays bootable), nothing LOST except what the answers say, `nvme0n1` absent.
   Also `cat /var/log/samurai/install.log` (`migration: stealth-dragon, btrfs …` line).

### 7. CANCEL

At `Type the computer's name`: press **Enter** (empty answer). Expected:

```
aborted: the name did not match; nothing was changed
```

Then `sudo poweroff`, remove the stick, boot Garuda. Check it is untouched:
`findmnt /`, `sudo btrfs subvolume list /` (same list as before), `systemctl --failed`.

### Stop conditions

Stop and report (do not retry with other flags) if: `prep disks` offers a non-USB disk,
`prep usb` targets anything but the stick, the preview lists a LOST item the answers do not
name, or the installer asks for anything before the name prompt that would write a disk.
