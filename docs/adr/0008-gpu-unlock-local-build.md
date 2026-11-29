# ADR-0008 — gpu-unlock is built on each machine, never redistributed

**Status:** accepted

## Context
Genor wants the gpu-unlock FP16/BF16/TF32 unlock (github.com/Zagitta/gpu-unlock) available for
supported cards. It was verified on real hardware on genorbox1 and stealth-dragon on 2026-10-27
(`~/work/gpu-unlock-host`, `~/work/gpu-unlock-stealth-dragon`). The module depends on firmware
extracted from an NVIDIA driver package. Upstream's `firmware/NOTICE.md`: "Personal local packaging
is the initial delivery target … redistribution approval is not claimed."

**Owner decision (2026-11-29): optional, off by default, toolbox-only.** It is offered in the
Samurai Toolbox's Hardware settings only when a compatible RTX card is detected — never on by
default, never an installer step. This supersedes any earlier "default on" / installer-checkbox
wording in spec 07 and spec 08.

## Decision
- `[samurai]` ships `samurai-gpu-unlock`: a pinned upstream commit (`7eb51bc`, release 2.0.0) plus
  one reviewed, pinned community patch for Turing (`fork-turing-tu10x.patch`, review in
  `pkgbuilds/samurai-gpu-unlock/REVIEW.md`) and a builder, `samurai-gpu-unlock-build`, that runs
  upstream's own Arch PKGBUILD **on the target machine, as a dedicated unprivileged system account
  it creates** (`makepkg` refuses root). That build downloads NVIDIA's inputs from nvidia.com and
  checks them against the SHA-256 sums already pinned in upstream's checked-out `PKGBUILD`. Root
  then installs only the two resulting, verified package files (`gpu-unlock-dkms` +
  `gpu-unlock-firmware`) by exact name.
- No built module, firmware or NVIDIA archive is ever published in our repo, on the ISO or in CI
  artifacts. CI builds only `samurai-gpu-unlock` itself (pins, patch, builder script — no network,
  no kernel code) to test, in a throwaway container, and discards the output.
- `samurai hw gpu-unlock enable` writes the kernel parameter by PCI address
  (`gpu_unlock.targets=0000:01:00.0`, comma-separated for several, **never `all`**), only for cards
  in the recipe table (upstream + the one pinned Turing fork). An unsupported second card present on
  the machine is simply never added; an explicitly named unsupported address is refused. Every
  recipe is labelled "untested, potentially unstable" (spec 07) until validated on hardware.
- Secure Boot blocks the unsigned DKMS module; `enable` detects and explains this (warns, does not
  refuse — Secure Boot off or a hand-enrolled MOK both work, and Samurai OS signs nothing yet).

## Why
This keeps a feature Genor explicitly wants without publishing NVIDIA firmware, which upstream itself
says it has no permission to distribute. Building locally is the same model as an AUR package. Making
it toolbox-only and off by default keeps an "untested, potentially unstable" kernel module change out
of the installer's default path.

## Consequences
- Needs network when the user runs `samurai-gpu-unlock-build` (no first-boot or install-time
  attempt).
- Each driver or module update rebuilds locally (DKMS, plus re-running the builder when the pin
  changes).
- If upstream later gets redistribution approval, we can switch to a normal binary package.
- The pinned Turing fork must be re-reviewed (or replaced) whenever the upstream pin moves past a
  commit it no longer applies to cleanly.
