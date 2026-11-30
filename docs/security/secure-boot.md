# Secure Boot (ADR-0010, `samurai security secureboot`)

Off by default. When set up, the firmware itself starts signed unified kernel images (kernel,
initramfs and command line in one file), signed with keys made on this machine and enrolled beside
Microsoft's. There is **no boot manager and no Samurai boot menu**: a signed systemd-boot would let a
menu file add its own initramfs (ADR-0010). `EFI/BOOT/BOOTX64.EFI` is a copy of the default image;
other kernels and the last good image are entries in the firmware boot menu.

## Turn it on
1. Firmware setup: delete or reset the Secure Boot keys ("setup mode"). With Windows BitLocker, have
   its recovery key ready.
2. Boot Samurai OS, then `sudo samurai security secureboot setup --dry-run`, then without
   `--dry-run` (toolbox: Kernels & boot → Secure Boot). A snapshot is taken first.
3. `systemctl reboot --firmware-setup`, turn Secure Boot on (some firmware already did).
4. `sudo samurai security secureboot status` must say `on: the firmware verifies ...`.

Setup refuses: not in setup mode; any boot loader but Limine; Limine entries Samurai did not write; sbctl told to
sign a bare kernel; too little space on `/boot`. Keys are enrolled as the last step: stopped earlier,
the machine boots as before or through the new signed image with Secure Boot not yet enforced; run
`setup` again.

## What is kept signed, and by what
| Change | Runs |
|--------|------|
| kernel install/update, any `mkinitcpio` run (also by hand) | `/usr/lib/initcpio/post/samurai-secureboot` copies the new initramfs to the root-only `/var/lib/samurai/secureboot/` and signs that image |
| kernel removal, systemd update | `96-samurai-secureboot.hook` (`secureboot sync`) |
| `samurai boot sync/set/default`, `samurai kernel ...` | the same sync (parameters: `/etc/kernel/cmdline`; timeout: the firmware's) |
| `samurai snap rollback`, `samurai rescue rollback` | carry the keys into the restored root, rebuild, sign |
| `samurai rescue bootloader` | signs the images again with the target's keys and restores the default boot file |
| successful boot | `samurai-secureboot-bless.service` copies the booted image to `samurai-lkg.efi` |

Nothing read from `/boot` is signed later: the kernel comes from `/usr/lib/modules`, the initramfs
from that copy. Editing files on the ESP therefore never reaches a signed image; when the stored copy
does not fit the installed kernel, `sync` keeps the old image and asks for `sudo mkinitcpio -P`.

Checks: `samurai security secureboot verify`, `samurai health` (`boot.secureboot`, `boot.entries`),
`samurai security status` (pass only when the images were verified; needs root).

A snapshot taken before this support existed cannot be rolled back to while Secure Boot is set up:
turn it off and run `remove` first. The tools refuse before changing anything.

## What the boot partition can still hand to a signed image
`systemd-stub` reads extra files beside an image. Signed command lines turn credential import off
(so boot-time systemd credentials, also from a VM's SMBIOS or fw_cfg, are ignored). Signed addons
need your key. Keep `systemd-sysext` and `systemd-confext` disabled: `verify` reports them.

## When it does not boot
1. An image the firmware refuses is skipped: **Samurai OS (last good image)** starts by itself. An
   image that starts and then fails: choose that entry in the firmware boot menu. Then
   `sudo samurai security secureboot sync`.
2. Otherwise turn Secure Boot **off** in the firmware setup. The signed files boot as they are; run
   `sudo samurai security secureboot sync` and `... verify`, turn it on again.
3. Files damaged: Secure Boot off, boot the live ISO (it is not signed), `sudo samurai rescue
   bootloader` (and `rescue initramfs` first if the initramfs is broken). Turn it on again.
4. Back to Limine: with Secure Boot off, `sudo samurai security secureboot remove`.

The live ISO of a release older than this support has an older `rescue bootloader` that does not know
this chain: use an ISO built from this release or later.

## Limits
See ADR-0010 "What it does not cover": no kernel lockdown, Microsoft-signed media still start, keys
are only as private as the disk, and only a refused image falls back by itself.
TPM unlock binds to PCR 7: changing keys or the Secure Boot state makes the next boot ask for the
passphrase; re-enrol with `sudo samurai security tpm enroll`.

## Kernel modules
Module signatures are not enforced (Arch, zen and CachyOS: `CONFIG_MODULE_SIG_FORCE` unset, lockdown
not forced). DKMS modules, gpu-unlock included, load with Secure Boot on; root can load any module.

## Tested behaviour (VMs, 2026-11-30)
- **Power cuts** during signing, a kernel upgrade and `setup`: the machine booted every time. Repairs
  that can be needed: `sudo mkinitcpio -P` then `secureboot sync`; after a cut pacman transaction
  also `pacman -S --overwrite '*' linux`, removing an emptied preset in `/etc/mkinitcpio.d/` or an
  empty entry in `/var/lib/pacman/local/` first. A cut mid-write can leave `/boot` mounted read-only:
  unmount it, run `fsck.fat -a` on the partition, mount it again.
- **TPM unlock:** with Secure Boot switched off, or with new keys, the TPM refuses and the passphrase
  works. Back on with the same keys, the PIN works again. Re-enrol after a key change. Repeated hard
  resets count against the TPM's lockout limit.
- **Another vendor's loader:** Debian's signed shim, with Microsoft's keys enrolled, refused to start
  our self-signed image. This disproves that one path only. **Not tested:** someone with physical
  access enrolling our certificate or hash in shim's MOK list, or another signed loader.

