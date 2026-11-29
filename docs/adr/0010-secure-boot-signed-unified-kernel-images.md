# ADR-0010 — Secure Boot: signed unified kernel images started by the firmware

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
| systemd-boot menu entry adds an `initrd` with a **new** file to a signed UKI | **the file is in the running initramfs** |
| B without a boot manager: firmware starts the UKI from `EFI/BOOT/BOOTX64.EFI`, planted menu files | boots, nothing added |
| B without a boot manager: tampered UKI | refused |

## Decision
B, **with no boot manager**: the firmware starts the signed images itself.

The first version of this decision used systemd-boot as the menu. The first spike run seemed to show
that a menu entry's foreign `initrd` was ignored, but it only offered a file that the image also had.
The VM test of the implementation then panicked on a garbage `initrd`, and the source explains it:
`systemd-stub` 262 merges "initrd already configured via the EFI protocol before we were invoked"
into the embedded one with no Secure Boot condition (`src/boot/stub.c`, `acquire_previous_initrd`).
Anyone able to write the ESP could add a systemd unit to the initramfs through a menu file, and
capture the disk PIN. Row U12 reproduces it. So a signed systemd-boot must not exist.

- **Updates / hand-run mkinitcpio:** A needs kernel, initramfs, config and binary to change together;
  any gap is a machine that does not start. B replaces one file by rename; a missed or failed rebuild
  leaves the previous image booting.
- **Power cuts:** A has a two-file window (binary + config) that FAT cannot make atomic. B has none.
- **Menu writers:** there is no menu file. `EFI/BOOT/BOOTX64.EFI` is a copy of the default image;
  the firmware boot menu gets one entry per image; planted menu files are never read.
- **Fallback:** the firmware tries the next entry by itself when an image is refused, so
  `samurai-lkg.efi` (the image that last booted) starts without any key press.
- **Limine with an enrolled config chainloading UKIs** also closes the initrd hole (its entries cannot
  be edited) and keeps a menu. It was not chosen: every menu change rewrites binary and config, with
  A's unbootable window. It is the option to revisit if a boot menu with snapshots is wanted.
- **Recovery:** with Secure Boot off, the signed images boot unchanged.
- **Snapshot boot entries:** none exist today (no `limine-snapper-sync` is packaged or installed).
  With B each bootable snapshot needs its own signed command line (a UKI per snapshot or profile).
  Rollback (`samurai snap rollback`, `samurai rescue rollback`) works and signs again.

Cost: while Secure Boot is set up there is no Samurai boot menu; choosing another kernel for one boot
uses the firmware boot menu, and the menu timeout is the firmware's.

## Rules that follow from the evidence
1. Never sign a bare kernel. sbctl ships `/usr/lib/initcpio/post/sbctl`, which does exactly that as
   soon as keys exist: setup masks it with `/etc/initcpio/post/sbctl`, a signed `vmlinuz-*` is
   replaced by the unsigned copy, and `verify` reports both.
2. Never sign a boot manager that can pass an initramfs (systemd-boot, an unenrolled Limine). `sync`
   removes a signed systemd-boot; `verify` reports it and unsafe entries in sbctl's database.
3. Build and sign beside the old image, verify, flush, rename.
4. Enrol keys last, with Microsoft's (`sbctl enroll-keys --microsoft`), only in setup mode.
5. Never sign what was read from the ESP at some later time: kernel from `/usr/lib/modules`,
   initramfs from the copy the mkinitcpio post hook takes into a root-only directory. The command line
   is taken from the Limine menu once, at setup, and shown for the user to check.
6. Every signed command line ends with `systemd.import_credentials=no
   systemd.credentials_boot_policy=strict`. `systemd-stub` passes credential files from the ESP to
   systemd, and with Secure Boot on but no TPM the default policy accepts unauthenticated ones: a VM
   probe's journal showed `systemd-tmpfiles` decrypting a planted `tmpfiles.extra` with the null key.
7. `systemd-sysext`/`confext` must stay disabled (`verify` reports them): the stub also hands them
   extension images from the ESP.
8. "On" is a pass in `samurai security status` only when every image was verified.

## What it does not cover
- Kernel lockdown and module signatures are not enabled: root can still load unsigned modules.
- Microsoft's keys stay, so other Microsoft-signed boot media start on this machine. A distribution's
  signed loader can also start a Samurai image with an extra initramfs (the stub behaviour above);
  through it PCR 7 records that loader's certificates, so a TPM PCR 7 enrolment should not unlock
  (not tested). It can imitate the passphrase prompt, as any evil-maid boot medium can.
- Signing keys are on the root filesystem (root only). Without disk encryption a thief reads them.
- The automatic fallback covers an image the firmware refuses or cannot load. An image that starts and
  then panics is not detected: choose the last good image in the firmware boot menu.
- Firmware that does not follow the UEFI rules (ignores boot entries, odd setup mode) is untested.

The other things `systemd-stub` reads from the ESP (initrd of a loader, credentials, extension
images, signed addons) were checked as far as the rows and rules above; this is not a full audit of
the stub, and nobody has reviewed the implementation independently.

## Sources
Limine `CONFIG.md` and `USAGE.md` (Secure Boot section), `systemd-stub(7)`, `systemd-boot(7)`,
`ukify(1)`, `sbctl(8)` and the package's own hooks.
