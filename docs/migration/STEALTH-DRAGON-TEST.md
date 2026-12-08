# No-install migration test on a Garuda machine (stealth-dragon)

Goal: prove the prep chain on the real machine **without installing anything and without
changing its disks**: a static `samurai` binary in `~/.cache`, the wizard (CLI), release
fetch + signature check, writing the stick, booting it, reading the installer's pre-flight
summary, and **cancelling** at the confirmation. Only the USB stick is overwritten.

Built from branch `merge-migrate` (main + migrate, 2026-12-08). Commands for stealth-dragon
use fish syntax; the stick device must be read off `prep disks`, never guessed.

## What runs where, and why the CLI route

The toolbox GUI route ("Move to Samurai" page) does **not** run here without installing:

- the release binary has fixed paths: CLI `/usr/local/bin/samurai`, helper
  `/usr/lib/samurai/gui-helper` via `/usr/bin/pkexec` (`toolbox/gui/src/backend.hpp:30-32`);
  the `--cli`/`--pkexec` overrides exist only in `SAMURAI_GUI_DEVTOOLS` test builds
  (`toolbox/gui/src/main.cpp:68-90`);
- writing the stick goes through the polkit action `org.samurai.toolbox.migrate-usb`
  (`toolbox/gui/data/org.samurai.toolbox.policy`), which exists only once the package put the
  policy file in `/usr/share/polkit-1/actions`;
- the package depends on `samurai-tools`, which depends on `samurai-upstream`, `sbctl`, … from
  `[samurai]` (`pkgbuilds/samurai-toolbox-gui/PKGBUILD`, `pkgbuilds/samurai-tools/PKGBUILD`);
- the GUI click-through (`tests/vm/test_migrate_wizard.py`) was proven on an installed Samurai
  system, never on Garuda.

So the GUI needs `pacman -U` of two packages plus the `[samurai]` repo on Garuda, i.e. it is an
install. The CLI is the same code path (the GUI only calls `samurai … --json` and the helper
verbs `migrate-scan` / `migrate-usb` with the same arguments), so the no-install test uses it.

## Inputs (prepared on genorbox1)

| File | sha256 |
|------|--------|
| `.tmp/samurai-static-merge` (musl, static-pie, stripped, 1.6 MB) | `eaabdf4fd455a8c88b6a88365ea13566699bab97dc5dacba4cc0bec0fb96b4b2` |
| `build/iso-merge-online/samurai-os-*-online-x86_64.iso` | see `build/iso-merge-online/*.sha256` |

`prep fetch` downloads the **published** latest release. Until the merged ISO is released,
that ISO's installer has no migration mode (no `SAMURAI-MIG` detection), so step 4 checks the
download path but the stick in step 5 is written from the merged online ISO copied over.
After the release, use the fetched ISO for both.

## 1. Copy the binary and the ISO (genorbox1, bash)

```bash
cd ~/projects/samurai-os-migrate
ISO=$(ls build/iso-merge-online/*.iso)
ssh stealth-dragon 'mkdir -p ~/.cache/samurai-test/iso'
scp .tmp/samurai-static-merge stealth-dragon:.cache/samurai-test/samurai
scp "$ISO" stealth-dragon:.cache/samurai-test/iso/
```

## 2. Check them (stealth-dragon, fish)

```fish
cd ~/.cache/samurai-test
sha256sum samurai iso/*.iso      # compare with the table above
chmod 755 samurai
./samurai --version              # "samurai (unpackaged copy, not installed from samurai-tools)"
which dd sfdisk mkfs.fat mcopy gpg   # prep usb refuses before writing anything if one is missing
```

If `mkfs.fat` or `mcopy` is missing, that is a real finding for a stock Garuda: note it, then
`sudo pacman -S dosfstools mtools` is the only package change this test allows (ask Genor first).

## 3. Wizard: scan and answers (read-only on the system)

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

## 4. Fetch + verify the published release

```fish
cd ~/.cache/samurai-test
./samurai migrate prep fetch --dir fetch        # online ISO; --offline for the 4 GB one
ls -la fetch
```

Expected: exit 0, the verified ISO path printed, and the ISO, `SHA256SUMS`,
`SHA256SUMS.sig` in `fetch/`.
A bad signature or checksum deletes the download and says so; nothing is kept.

## 5. Write the stick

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

## 6. Boot it and read the pre-flight summary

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

## 7. CANCEL

At `Type the computer's name`: press **Enter** (empty answer). Expected:

```
aborted: the name did not match; nothing was changed
```

Then `sudo poweroff`, remove the stick, boot Garuda. Check it is untouched:
`findmnt /`, `sudo btrfs subvolume list /` (same list as before), `systemctl --failed`.

## Stop conditions

Stop and report (do not retry with other flags) if: `prep disks` offers a non-USB disk,
`prep usb` targets anything but the stick, the preview lists a LOST item the answers do not
name, or the installer asks for anything before the name prompt that would write a disk.
