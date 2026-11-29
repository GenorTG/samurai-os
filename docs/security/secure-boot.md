# Secure Boot (ADR-0010, `samurai security secureboot`)

Off by default. When set up, the firmware checks a signed systemd-boot and signed unified kernel
images (kernel, initramfs and command line in one file), signed with keys made on this machine and
enrolled beside Microsoft's. Limine is not part of that chain.

## Turn it on
1. Firmware setup: delete or reset the Secure Boot keys ("setup mode"). With Windows BitLocker, have
   its recovery key ready.
2. Boot Samurai OS, then `sudo samurai security secureboot setup --dry-run`, then without
   `--dry-run` (toolbox: Kernels & boot → Secure Boot). A snapshot is taken first.
3. `systemctl reboot --firmware-setup`, turn Secure Boot on (some firmware already did).
4. `sudo samurai security secureboot status` must say `on: the firmware verifies ...`.

Setup refuses: not in setup mode; GRUB or rEFInd; Limine entries Samurai did not write; sbctl told to
sign a bare kernel; too little space on `/boot`. Keys are enrolled as the last step: stopped earlier,
the machine boots as before or through the new signed loader with Secure Boot not yet enforced; run
`setup` again.

## What is kept signed, and by what
| Change | Runs |
|--------|------|
| kernel install/update, any `mkinitcpio` run (also by hand) | `/usr/lib/initcpio/post/samurai-secureboot` signs that image |
| kernel removal, systemd update | `96-samurai-secureboot.hook` (`secureboot sync`) |
| `samurai boot sync/set/default`, `samurai kernel ...` | the same sync (parameters: `/etc/kernel/cmdline`) |
| `samurai snap rollback`, `samurai rescue rollback` | carry the keys into the restored root, rebuild, sign |
| `samurai rescue bootloader` | signs and reinstalls with the target's keys |
| successful boot | `samurai-secureboot-bless.service` copies the booted image to `samurai-lkg.efi` |

Checks: `samurai security secureboot verify`, `samurai health` (`boot.secureboot`, `boot.entries`),
`samurai security status` (pass only when the images were verified; needs root).

A snapshot taken before this support existed cannot be rolled back to while Secure Boot is set up:
turn it off and run `remove` first. The tools refuse before changing anything.

## When it does not boot
1. In the firmware boot menu choose **Samurai OS (last good image)**, or in the systemd-boot menu the
   other entry. Then `sudo samurai security secureboot sync`.
2. Otherwise turn Secure Boot **off** in the firmware setup. The signed files boot as they are; run
   `sudo samurai security secureboot sync` and `... verify`, turn it on again.
3. Files damaged: Secure Boot off, boot the live ISO (it is not signed), `sudo samurai rescue
   bootloader` (and `rescue initramfs` if the initramfs is broken). Turn it on again.
4. Back to Limine: with Secure Boot off, `sudo samurai security secureboot remove`.

The live ISO of a release older than this support has an older `rescue bootloader`, which would
install an unsigned systemd-boot: use an ISO built from this release or later.

## Limits
See ADR-0010 "What it does not cover": no kernel lockdown, Microsoft-signed media still start, keys
are only as private as the disk, falling back to the last good image is manual.
TPM unlock binds to PCR 7: changing keys or the Secure Boot state makes the next boot ask for the
passphrase; re-enrol with `sudo samurai security tpm enroll`.
