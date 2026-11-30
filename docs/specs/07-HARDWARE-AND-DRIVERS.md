# 07 — Hardware and driver detection

## Engine: chwd, our profiles
CachyOS's `chwd` (Rust, GPL-3.0) does the hard parts. It matches PCI/USB devices by class, vendor,
device id or name pattern (+ chassis type for laptops) against TOML profiles. Each profile carries
packages, conditional packages (a shell snippet that prints package names) and pre/post
install/remove hooks. It also handles conflict groups (one NVIDIA driver at a time) and priorities.

What we change (checked against the chwd source, 2026-10-27):
- chwd reads profiles from a fixed path, `/var/lib/chwd/db/{pci,usb}/`, and its helper script from
  `/var/lib/chwd/scripts/chwd`. We split it into two packages: **`samurai-chwd`** builds the binary +
  scripts from CachyOS's tag, and `samurai-hardware` installs **our** profile set into the db dir.
- Decided 2026-11-28: the package name is `samurai-chwd` (`provides`/`conflicts` `chwd`), because
  `[samurai]` sits below `[cachyos]`, which ships its own `chwd` with CachyOS's profiles. It carries
  one packaging patch that removes the helper script's `pacman -Sy` before its first install (a
  partial upgrade); the build fails if upstream changes that line. No other patching of chwd.
- Our profiles start from CachyOS's set with CachyOS-only packages removed (e.g.
  `cachyos-drm-awaiter`, unless the CachyOS repo provides it). Kernel module packages are chosen
  per installed kernel: CachyOS's prebuilt `linux-cachyos-nvidia-open` for `linux-cachyos`, Arch's
  prebuilt `nvidia-open` for `linux` and `nvidia-open-lts` for `linux-lts`, `nvidia-open-dkms` for the
  rest (`linux-zen`). The same snippet style as CachyOS's `conditional_packages`.
- Tracking upstream: a weekly CI job diffs CachyOS's `profiles/` against ours and opens an issue when
  they change. We port the changes by hand; CachyOS is upstream for device knowledge.

## Profile coverage (v1)
The base install (including the baked offline closure) includes Mesa's AMD, Intel and Nouveau
userspace stacks and Vulkan drivers for Radeon/Intel/Nouveau. The offline closure also includes the
standard NVIDIA userspace and kernel modules from their configured package repositories. The module
package is filtered to the selected kernel: CachyOS prebuilt for `linux-cachyos`, Arch prebuilt for
`linux`/`linux-lts`, and DKMS plus headers for `linux-zen`. Open modules support Turing and newer;
older cards retain Nouveau until a suitable legacy branch is selected by the hardware-profile flow.
ADR-0008's non-redistribution rule applies to the custom gpu-unlock firmware/module, not these
standard repository driver packages.

| Area | Profiles |
|------|----------|
| NVIDIA | open modules for Turing and newer (RTX 20xx–50xx; Blackwell needs open modules); legacy `580xx` branch for Maxwell/Pascal (GTX 9xx/10xx); Optimus laptops (`.prime` variants: nvidia-prime, switcheroo-control, nvidia-powerd where supported); nouveau fallback |
| AMD | Mesa + Vulkan (radv) + VA-API, lib32 counterparts, `amdgpu` early KMS |
| Intel | Mesa + `vulkan-intel` + `intel-media-driver` (Broadwell+) / `libva-intel-driver` (older) |
| Hybrid | Intel/AMD iGPU + NVIDIA dGPU handled by the `.prime` profiles |
| VMs | QEMU/KVM (`qemu-guest-agent`, `spice-vdagent`, virtio GPU), VirtualBox guest, VMware guest |
| Network | Broadcom `broadcom-wl` where the open driver fails, Realtek out-of-tree only where needed |
| Laptops/handhelds | chassis-based power profile defaults; CachyOS's handheld profiles (Steam Deck, ROG Ally, Legion Go) kept |
| Not PCI/USB | handled by `samurai hw` itself, not chwd: CPU microcode (`intel-ucode`/`amd-ucode`), firmware packages, `sof-firmware` for Intel audio DSPs, fingerprint readers (`fprintd`) and Wacom tablets by USB id, printers via the setup assistant |

## `samurai hw` safety rules (as built)
- `apply` previews first; it needs `--yes` or a typed `y`, takes a snapper snapshot (or
  `--no-snapshot`), downloads every package before changing anything, verifies the `nvidia` module for
  every installed kernel and puts the previous driver packages back when a step fails.
- chwd is only called as `chwd -i`. Its `--force` and `-r` paths remove packages with `pacman -Rdd`
  (DKMS and kernel headers included) before a replacement exists, so they are never used.
- Refused: unknown NVIDIA generation; a branch the card does not support; an NVIDIA driver samurai
  does not manage (470xx, closed, beta); a branch switch without `--switch-driver`;
  a boot display that would lose its driver; removing the profile of a present device.
  `gpu-unlock-dkms` installed alongside a managed branch does **not** trigger this refusal: it is a
  pre-driver helper that coexists with whichever branch is installed, not a competing provider.
- Mixed NVIDIA generations: chwd would pick the open modules for an RTX 3090 + GTX 1070 and leave the
  1070 without a driver; `samurai hw` takes the branch that runs every card (580xx here).
- A working module package is kept: `apply` does not swap a prebuilt module for DKMS (or back)
  unless a kernel lacks the module or `--reinstall` asks.
- The installer's `auto` installs the open modules only when no pre-Turing NVIDIA card is present
  (`nvidia-utils` blacklists nouveau, so an older card would be left without a driver).
- Decided 2026-11-28: **no unattended driver install on first boot** (the daily health check reports
  `drivers.profile` and the user applies it). Not built yet: the installer's chwd step, handheld/Framework/T2/fingerprint
  profiles, `diag gpu` chwd output, `samurai hw gpu`, the weekly upstream profile diff.

## When detection runs
1. **Installer**: the installer's chwd step applies profiles into the target system,
   using packages from the ISO's offline cache when they are there, the network otherwise.
2. **First boot**: nothing installs drivers unattended (decided 2026-11-28; there is no
   `samurai-hw-firstboot.service`). What the install skipped shows up as `drivers.profile` in health.
3. **Hardware change**: at every boot, `samurai-hw-fingerprint.service` hashes the PCI device list
   (class + vendor + device) and compares it with `/var/lib/samurai/hw-fingerprint`. If it changed,
   the notifier says "New hardware: NVIDIA GeForce RTX 5080 (was RTX 3090). Apply the recommended
   driver profile?". One click runs `samurai hw apply --reinstall` with a snapshot first. A GPU swap
   without a driver reinstall (which is what produced the stutter on fan-dragon) gets caught here.
4. **Manual**: `samurai hw detect` (dry run, prints what it would do), `samurai hw apply`,
   `samurai hw list [--installed|--available|--all]`, `samurai hw remove <profile>`.
5. **Health**: the `drivers.*` checks (spec 05) re-verify state daily.

## NVIDIA specifics (the most common breakage)
- The profile writes `nvidia_drm.modeset=1 nvidia_drm.fbdev=1` through `samurai boot` (kernel
  parameters stay in one place). It puts the nvidia modules in the initramfs for early KMS, and
  enables `nvidia-suspend/resume/hibernate` services.
- Post-update check (spec 03 stage 7): the module exists for every installed kernel. If not, the
  update ends with "do not reboot" and `samurai fix dkms`.
- Driver branch changes (e.g. when a new driver drops a GPU generation): an intervention (spec 03)
  moves affected machines to the right branch before the update that would break them. This is how
  Pascal users get moved to the 580xx branch.

## CUDA (NVIDIA, default on)
- When the NVIDIA profile applies and the installer's CUDA toggle is on (default): `cuda`, `cudnn`,
  `nvtop` from Arch `extra` (CUDA 13.x on 2026-10-27). Docker gets `nvidia-container-toolkit` (spec 13).
- Only for **Turing (RTX 20) and newer**. CUDA 13 no longer targets Maxwell, Pascal or Volta, so a
  GTX 10xx machine gets the driver without the CUDA toolkit, and the installer says why. (Older CUDA
  versions for those cards are a manual install.)
- `cuda` is about 4–5 GiB, so the summary page shows it in the download size.

## gpu-unlock (FP16/BF16/TF32 tensor-throughput unlock, optional, off by default)
**Owner decision (2026-11-29): optional, off by default.** No installer step offers it (spec 08).
It shows up only in the Samurai Toolbox's Hardware settings, and only when a compatible RTX card is
present; there is no app-catalog entry and no first-boot behaviour. This replaces the earlier
"default on" wording and the installer checkbox this section and spec 08 used to describe.

[`Zagitta/gpu-unlock`](https://github.com/Zagitta/gpu-unlock) is a kernel module that runs before
the unmodified NVIDIA driver and sets the speed selectors on consumer cards to the professional
rate (upstream's 3090 Ti measurement: BF16 87.5 → 157.4 TFLOPS, FP16 87.5 → 118.4, TF32 42.6 → 82.6,
dense GEMM with FP32 accumulation; real hardware confirms a comparable gain on genorbox1's 3090,
`~/work/gpu-unlock-host`). Built: `samurai hw gpu-unlock status|build|enable|disable`
(`toolbox/crates/samurai-core/src/hw/gpu_unlock.rs`), the `samurai-gpu-unlock` package and builder,
and health check `drivers.gpu-unlock`.

**Recipe table and sources.** `samurai-gpu-unlock` pins upstream commit `7eb51bc` (release 2.0.0),
which natively and currently supports GA102/GA103/GA104/GA106 (Ampere, RTX 30) and
AD102/AD103/AD104/AD106/AD107 (Ada, RTX 40, 4090 **and non-4090** alike — confirmed by independent
hardware reports against that commit). Turing (TU102/TU104/TU106, RTX 20) is compiled into that same
commit but its own payload is reported broken there (upstream issues #242, #345, #379); per Genor's
decision (2026-11-17) we ship Turing anyway, through one reviewed, pinned community patch
(`fork-turing-tu10x.patch`, PR #294 head `326ba8f`) the builder applies on top of the pin. Full
review, what each hunk changes and the other forks considered: `pkgbuilds/samurai-gpu-unlock/REVIEW.md`.
Blackwell (RTX 50) and GA100 (no PCI id in the pinned commit) have no recipe and are never offered.
`samurai hw gpu-unlock status` lists each compatible card's recipe source (`upstream`/`fork`) and,
per Genor's decision, every recipe — upstream included — is labelled "untested, potentially
unstable" until validated on real hardware; none has been here (no GPU passthrough to test VMs).

**Distribution constraint (decides the design, ADR-0008).** The module needs firmware extracted
from an NVIDIA driver package. The repo's `firmware/NOTICE.md` says redistribution approval is not
claimed, and personal local packaging is the intended use. So we **never publish the firmware or a
built package** in `[samurai]`, on the ISO or in a CI artifact. Instead:
- `samurai-gpu-unlock` (in `[samurai]`) contains only the pinned upstream commit reference, the one
  reviewed fork patch, and `samurai-gpu-unlock-build`. That script, run once by the user
  (`sudo samurai hw gpu-unlock build --yes`, or "Build gpu-unlock" in the toolbox, which also
  installs this package), clones the pin, applies the patch, and runs upstream's own Arch
  packaging (`packaging/arch/PKGBUILD`) **as a dedicated unprivileged system account it creates**
  (`makepkg` itself refuses root). That build downloads the NVIDIA inputs from nvidia.com and checks
  them against the SHA-256 sums already pinned in the checked-out `PKGBUILD`. Root then installs only
  the two resulting, verified package files (`gpu-unlock-dkms`, `gpu-unlock-firmware`) by exact name.
  That is the same model as an AUR package, minus the AUR.
- `samurai hw gpu-unlock enable` refuses until both `samurai-gpu-unlock` is installed and the two
  built packages exist (telling the user to run the builder), until the NVIDIA driver is one samurai
  manages (the chwd-managed branch, not hand-installed/closed/beta), and for any PCI address
  explicitly named that has no recipe. It never refuses for an unsupported *second* card that was not
  named: that card is simply never added to the target list.
- Kernel command line through `samurai boot`: `gpu_unlock.targets=<PCI address list>`, listing the
  exact cards (`0000:01:00.0`), comma-separated, **never `all`**. A machine with an unsupported
  second GPU (e.g. genorbox1's GTX 1070) is never touched. `enable` with no `--card` targets every
  compatible card found; `--card <addr>` (repeatable) targets only the named one(s).
- `enable`/`disable` preview their plan first (refusals, warnings, the exact parameter) and need
  `--yes` or a confirmed prompt to write it; `disable` removes the parameter cleanly (does not
  uninstall the built packages).
- DKMS rebuilds the module for every installed kernel with headers. mkinitcpio puts it right before
  `nvidia` (upstream drop-in `zz-gpu-unlock.conf`).
  DKMS builds nothing, without failing, for a kernel that has no headers (installs with prebuilt
  NVIDIA modules have none): `samurai hw gpu-unlock build` installs the missing headers first, and
  the builder refuses to start without them and fails if any installed kernel ends up without the
  module.
- **Secure Boot:** the built DKMS module is not signed with the machine's keys. The Arch, zen and
  CachyOS kernels do not enforce module signatures (`CONFIG_MODULE_SIG_FORCE` unset, lockdown not
  forced), so it loads with Secure Boot on; `enable` warns that Secure Boot does not vouch for it.
  Signing modules and enforcing signatures is not built.
- Upstream updates: we bump the pinned commit in `samurai-gpu-unlock` (and re-review/re-generate the
  fork patch if Turing moved) after a VM build test plus a hardware check on a 3090.
- Health check `drivers.gpu-unlock`: skipped when not installed, not built, or disabled (no
  targets); otherwise an issue if the module is not loaded or
  if `journalctl -k -b | grep gpu_unlock` does not report success for every target this boot. Not
  covered yet: a per-target check after resume (the module re-unlocks after suspend to RAM;
  hibernation is not covered by upstream either).
- Side effects to tell the user (shown as warnings before `enable` writes anything): the display
  card's screen is blank for about a second during boot (between the unlock's reset and `nvidia-drm`
  taking over); resume takes about a second longer; the card may run slightly warmer under tensor
  loads (normal power and thermal limits still apply).

## Testing
- **Profile matching**: `ci/test-hw.sh` runs the real chwd and `samurai hw detect` in an unprivileged
  container against fake `/sys/bus/pci` + DMI trees built from `tests/hw-fixtures/*.hw` (genorbox1's
  IDs are real; the other machines are synthetic; fan-dragon and stealth-dragon are not captured yet).
  `--e2e` also runs a real `apply`, branch switch and failed-switch restore with the real packages.
- **Install path**: VM tests cover the QEMU profile and the fingerprint-change flow (spec 11; QEMU can
  add or remove emulated PCI devices between boots).
- **Real GPUs**: tested only on real hardware from a live USB (spec 11, hardware checklist). No GPU
  passthrough to test VMs: the GPUs on our hosts are reserved for the services and LLM inference
  already pinned to them.
- **gpu-unlock**: detection, refusals, the exact target list and the health check are unit-tested
  (`toolbox/crates/samurai-core/src/hw/gpu_unlock.rs`, fake sysfs); `ci/test-hw.sh`'s fixtures cover
  a compatible-only, incompatible-only, mixed, and Turing (fork-source) machine. The
  `samurai-gpu-unlock` package itself (pins, patch, builder script — never the kernel module or
  firmware) builds, installs and removes cleanly in a throwaway container
  (`ci/build-pkgs.sh ... samurai-gpu-unlock`); the fork patch is checked to apply clean against the
  pinned commit. The actual build-and-unlock needs real hardware and is unverified here.
