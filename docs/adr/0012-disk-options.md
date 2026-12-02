# ADR-0012 — Disk options: one planner, a declarative layout, a root-side engine that re-checks

**Status:** proposed (branch `feat/disk-options`). Extends ADR-0009 and the disk part of spec 08.
Number 0011 is taken by `feat/upstream-sources`.

## Problem
Up to v0.0.1.149 the installers offered one thing: pick a disk and erase it (Genor, real laptop
test, 2026-12-01). Mainstream installers offer erase with choices, install beside another system and
manual partitioning.

## Research (2026-12-01)
| Source | What we take from it |
|--------|----------------------|
| Calamares `partition.conf` | modes erase / alongside / manual; swap choices none / suspend / file; no pre-selected destructive choice; per-mountpoint filesystem rules; warning when `/boot` is not encrypted |
| ArchWiki "Dual boot with Windows" | Windows Setup creates a 100 MiB ESP (300 MiB on 4Kn); Fast Startup/hibernation makes writing NTFS unsafe; BitLocker asks for its recovery key after Secure Boot key changes and refuses PCR 7 when chainloaded from a Linux boot manager |
| Limine `CONFIG.md` | config search order is the EFI program's directory, then `/boot/limine/limine.conf`, `/boot/limine.conf`, `/limine/limine.conf`, `/limine.conf`; `efi_chainload` plus `guid(<PARTUUID>):` starts a loader on another partition |
| ArchWiki "Suspend and hibernate" | the systemd initramfs resumes by itself; on UEFI systemd stores `HibernateLocation`, so no `resume=`; zram cannot hold a hibernation image; Btrfs swap files need `btrfs filesystem mkswapfile` |
| `sfdisk(8)` | `-N` changes only the given fields of one entry; `--no-reread`, `--wipe never`; JSON dump to verify |
| `ntfsresize(8)` | shrink the filesystem first, then the entry with the same start and type; `--info` gives the minimum, `--no-action` is a dry run |
| archinstall | disk choices are a data structure separate from the code that applies them |

## Options for the partition editor
| | Calamares partition module / KPMcore | Launch KDE Partition Manager from the wizard | **Own page producing a declarative plan** |
|--|--|--|--|
| One confirmation of every destructive step | jobs of its own, outside our engine | no: it writes when *it* is told to, before our summary | yes |
| Root-side validation of exactly what runs | would live in C++ jobs run by a root GUI | none of ours | yes, the engine plans again from the profile |
| Unattended and terminal installs identical | no | no | yes, same TOML |
| ESP and Samurai rules (ESP at `/boot`, shared-ESP safety) | would need patches | cannot enforce | planner rules |
| Cost | new packages to build (ADR-0009) | ~1 package, little code | planner, executor, one QML page |

## Decision
1. `installer/disk/samurai_disk` (Python, live medium only) is the single owner of disk behaviour:
   probe, plan, check, apply. The graphical wizard, the terminal wizard, the summary pages and
   `samurai-install` all call it. The GUI never runs it as root.
2. A profile states **intent** in `[disk]`. The planner turns intent plus the probed disks into an
   explicit operation list. Erase and alongside are shorthands that become the same operations as
   manual mode.
3. **Only listed partitions are touched.** Any partition the profile does not name keeps its entry
   and its contents.
4. **The plan is bound to the disk that was reviewed.** `[disk] table` is a fingerprint of the disk
   (size, serial, table id, every entry and filesystem id). It is required for `alongside` and
   `manual`; a different fingerprint stops the install before any write.
5. **All checks run before the first write**, in the root engine: the disk is not in use, regions
   are free and inside the table's usable area, resize pre-checks, shared-ESP inspection, and the
   passphrase is already read.
6. After writing the table the engine reads it back; every untouched entry must be identical, else it
   stops before formatting. A dump of the old table is kept (log directory of the live system and of
   the new system).
7. Partition tools: `sfdisk` only (one tool, per-entry changes, JSON read-back).
8. No external partition editor is launched by the installer. People who need LVM, RAID, moving a
   partition or other filesystems prepare the disk in a tool of their choice from the live session and
   then pick the result in manual mode.

## Product constraints and what each choice costs
| Choice | Consequence, stated in the installer |
|--------|--------------------------------------|
| Root on ext4 or xfs | no snapshots, rollback or `samurai snap`; `samurai update` runs without a rollback point |
| `/boot` | always a FAT32 ESP (kernels live there, ADR-0003/0010): no XBOOTLDR, no ext4 `/boot`, no BIOS boot |
| Existing ESP reused ("shared") | needs >= 1 GiB and >= 768 MiB free and no file of ours present; Limine or GRUB only; Samurai writes only its own paths and never `EFI/BOOT/`; Secure Boot setup is refused |
| Second ESP beside a Windows ESP | the default when the existing one is too small: the Windows one is not written at all |
| Windows listed in the Limine menu | Secure Boot setup refuses until the entry is removed (the signed chain has no menu) |
| No swap / zram only | no hibernation |
| Swap partition or file | hibernation can be enabled; with encryption the swap is encrypted; without hibernation an encrypted swap partition gets a new random key every boot |
| Encryption off | stated; a swap area and data partitions are plain too |
| Manual mount points | `/`, `/boot`, swap, `/home`, `/opt`, `/srv`, `/data`, `/mnt/<name>`, `/var/cache`, `/var/log`, `/var/lib/docker`, `/var/lib/libvirt/images`. `/var`, `/usr`, `/etc` stay on the root filesystem (a rollback needs the package database with the system) |
| Resize | ext4 and NTFS only, end of the partition only; the start never moves. Windows must be shut down fully (no Fast Startup); BitLocker volumes are refused |
| Table type | `alongside` and `manual` need GPT. An MBR disk can only be erased |
| LVM, RAID, existing LUKS containers | not mountable by the installer; they can be kept untouched or deleted |

## Limits of the safety checks
- The fingerprint covers the target disk. A partition on another disk (manual `keep` or `format`)
  is bound by its partition UUID only.
- The engine asks the kernel before writing (exclusive open of every device it will change), checks
  the table's usable area, and reads the table back; it cannot undo a format. The saved table dump
  restores partition entries, not contents.
- On a shared boot partition a replaced Samurai install's files (same names, marker present) are
  removed. A third system installed there afterwards under the same names would be taken for them.
- Formatting an EFI partition that holds another vendor's directory under `EFI/` is refused;
  deleting it is allowed and named in the summary.

## Consequences
- `samurai-install` no longer partitions in bash; the static security checks (LUKS parameters, ESP
  mount mode, no extra keyslot on the root volume) moved to the executor's tests.
- Encrypted data partitions other than root get a keyfile slot (the file lives on the encrypted
  root) in addition to the passphrase.
- `samurai-rescue`, `samurai update`, the health checks and Secure Boot setup learn about non-btrfs
  roots and shared ESPs. These ship in `samurai-tools`: publish it before the ISO.
