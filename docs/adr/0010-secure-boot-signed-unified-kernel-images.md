# ADR-0010 — Secure Boot: signed unified kernel images booted by systemd-boot

**Status:** accepted 2026-11-29 (VM spike), implemented in `samurai security secureboot`.
Replaces the Secure Boot part of ADR-0003. Limine stays the default loader without Secure Boot.

## Question
Which chain makes "Secure Boot: on" mean that the firmware checked what actually runs, and survives
updates, hand-run tools, power cuts and mistakes?

- A: signed Limine with the config checksum enrolled and a BLAKE2b hash on every path.
- B: signed unified kernel images (UKI: kernel + initramfs + command line in one PE file).

## Spike
`scripts/spikes/secureboot/` (QEMU, `OVMF_CODE_4M.secboot.fd`, `smm=on`, own PK/KEK/db enrolled
with virt-fw-vars; limine 12.11.1, systemd 262.2). Each row is one boot; "refused" means the test
initramfs never ran.

| Case | Result |
|------|--------|
| A: signed + enrolled Limine, hashed files | boots |
| A: kernel / initramfs / config changed | refused |
| A: unsigned Limine | refused (Security Violation) |
| A: Limine signed but checksum **not** enrolled, foreign initramfs | **foreign initramfs runs** |
| A: new initramfs, config not re-hashed (hand-run mkinitcpio, hook failed) | **refused: machine does not boot** |
| A: new config, old binary (power cut between the two writes) | **refused: machine does not boot** |
| Limine (enrolled) chainloading a UKI: good / tampered / unsigned | boots / refused / refused |
| B: signed systemd-boot + signed UKI | boots |
| B: tampered or unsigned UKI; menu entry starting a bare kernel | refused (Access denied) |
| B: menu entry adding a foreign `initrd` and `options` to a signed UKI | **ignored**, embedded ones used |
| B: initramfs on disk changed, UKI not rebuilt | boots the old, verified UKI |
| B: half-written `*.efi.tmp` left behind | ignored, boots |
| B: default UKI broken, boot counter on it | refused, reboot, next entry boots |
| B: default UKI broken, no counter | error shown, user picks another entry |
| **Signed bare kernel** + foreign `initrd` | **foreign initramfs and command line run** |

## Decision
B, with systemd-boot as the menu while Secure Boot is set up.

- **Updates / hand-run mkinitcpio:** A needs kernel, initramfs, config and binary to change together;
  any gap is a machine that does not start. B replaces one file by rename; a missed or failed rebuild
  leaves the previous image booting.
- **Power cuts:** A has a two-file window (binary + config) that FAT cannot make atomic. B has none
  that matters.
- **Menu writers:** B has no signed menu. The menu is the files in `EFI/Linux`; `loader.conf` only
  picks the default and the timeout, and editing it cannot run unsigned code.
- **Limine chainloading UKIs** works too, but keeps A's enrolled-config rewrite for every menu change
  and adds nothing over systemd-boot, which is already installed (package `systemd`).
- **Recovery:** with Secure Boot off, B's signed files boot unchanged. An enrolled Limine keeps
  enforcing its checksum.
- **Snapshot boot entries:** neither design provides them today (no `limine-snapper-sync` is packaged
  or installed). With B each bootable snapshot needs a signed command line (a UKI profile or a UKI per
  snapshot); with A, per-file hashes and re-enrolment after every snapshot. Rollback (`samurai snap
  rollback`, `samurai rescue rollback`) works with B and re-signs.

## Rules that follow from the evidence
1. Never sign a bare kernel. sbctl ships `/usr/lib/initcpio/post/sbctl`, which does exactly that as
   soon as keys exist: setup masks it with `/etc/initcpio/post/sbctl`, a signed `vmlinuz-*` is
   replaced by the unsigned copy, and `verify` reports both.
2. Build and sign beside the old image, verify, flush, rename.
3. Enrol keys last, with Microsoft's (`sbctl enroll-keys --microsoft`), only in setup mode.
4. `samurai-lkg.efi` is a copy of the image that last booted; the firmware gets a second entry for it.
5. "On" is a pass in `samurai security status` only when every image was verified.

## What it does not cover
- Kernel lockdown and module signatures are not enabled: root can still load unsigned modules.
- Microsoft's keys stay, so other Microsoft-signed boot media start on this machine. They cannot read
  the encrypted disk; PCR 7 differs for them.
- Signing keys are on the root filesystem (root only). Without disk encryption a thief reads them.
- No automatic boot counting: choosing the last good image after a bad update is manual (menu or
  firmware boot menu).
- Firmware that does not follow the UEFI rules (ignores boot entries, odd setup mode) is untested.

## Sources
Limine `CONFIG.md` and `USAGE.md` (Secure Boot section), `systemd-stub(7)`, `systemd-boot(7)`,
`ukify(1)`, `sbctl(8)` and the package's own hooks.
