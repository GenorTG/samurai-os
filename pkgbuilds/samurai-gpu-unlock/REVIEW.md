# samurai-gpu-unlock: pins and review (2026-11-29)

ADR-0008 / spec 07: this package ships only pins and a builder; the kernel module, firmware and
NVIDIA inputs are never fetched, built or stored here, on the ISO or in any CI artifact. Everything
below was built only in a throwaway container (no GPU, no kernel module load) for inspection.

## Upstream pin

- Repo: <https://github.com/Zagitta/gpu-unlock>
- Commit: `7eb51bccae0a0b7e599e084d971170e9a1e82d0c` (`main`, 2026-10-28; "Release 2.0"; `VERSION` =
  `2.0.0`). Later upstream history (fetched and inspected 2026-11-29, not pinned): `fae4cfb`
  "Prepare 3.0.0-beta release" and beyond add A100/GA100 power-control tooling we do not want
  (`tools/patch_inforom.py`, `tests/vbios/power.c`) alongside their own, different Turing fix.
  We take the narrower, independently-reviewed community fix instead (below).
- `packaging/arch/PKGBUILD` at this commit already pins the two NVIDIA inputs it needs by
  SHA-256 (`NVIDIA-kernel-module-source-610.43.03.tar.xz`, `NVIDIA-Linux-x86_64-610.43.03-no-compat32.run`);
  `samurai-gpu-unlock-build` runs that PKGBUILD unmodified except for the patch below.
- What this commit supports natively, confirmed by hardware reports against it or its direct
  ancestor in upstream's own issue tracker (read 2026-11-29): GA102/GA103/GA104/GA106 (RTX 30,
  100+ reports, "Stable" per upstream's README), AD102/AD103/AD104/AD106/AD107 (RTX 40, 4090 and
  non-4090 alike — e.g. issue #297 AD103 RTX 4080 "+93%", #290 and #136 AD104 RTX 4070/4070 SUPER).
  GA100 carries no PCI id in this commit's table (datacenter A100 only) and is not offered.

## Why Turing needs a fork patch

At the pinned commit, Turing (TU102/TU104/TU106, RTX 20) is compiled in but its own payload is the
one upstream issue **#242** ("Unlock failure: EVGA GeForce RTX 2070 SUPER BLACK", opened 2026-10-28)
and **#345**/#379 report failing (`error -110`/`-19` at `unlock_transaction_fwsec`/`gu_falcon_loader`).
Zagitta's own fix for this landed only on the unreleased `3.0.0-beta` branch, bundled with the
unrelated A100 tooling above. A narrower, independently community-reviewed fix exists as **pull
request #294** ("`gpu_unlock: unlock Turing (TU10x) with the two-write chain`", opened by
`RakkiPoni`, against `Zagitta/gpu-unlock`), built from `nlzy/turing-unlock`'s payload plus
`RakkiPoni`'s own loader-timing fix, **not merged as of 2026-11-29**.

### Pinned fork commit

- `326ba8f26258555e24d17c49543f109b27c3e79d` (PR #294 head, author `RakkiPoni`), a direct
  descendant of our pinned upstream commit (`git merge-base --is-ancestor 7eb51bc 326ba8f` is
  true), so the patch below applies with no rebase.
- `fork-turing-tu10x.patch` in this directory is `git diff 7eb51bc 326ba8f --
  kernel/gpu_unlock/{falcon.c,recipes.c,unlock_610.c}` verbatim (SHA-256:
  `116840553031ef418c6bf296e93b431237e0e2bda7981109ab0dd731d0f940f5`). Nothing else from the PR
  (tests, docs, CI) is pulled in.

### What the patch actually changes (read in full, 2026-11-29)

1. `falcon.c` `gu_falcon_loader()`: polls `DMACTL` bits 1-2 for the IMEM/DMEM scrub instead of a
   fixed 10 ms sleep (TU10x reports the scrub there, not in `HWCFG2` bit 12, so the fixed sleep
   under-waits and the loader is written mid-scrub); sets `FBIF_CTL |= ALLOW_PHYS_NO_CTX` before the
   DMA, matching what `gu_falcon_hs()` already does for the Ampere/Ada path. `gu_falcon_direct()`:
   tolerates `-ETIMEDOUT` on the post-reset HALTED poll (TU10x SEC2 reads back halted after reset;
   the real proof is the post-launch register readback, unchanged).
2. `recipes.c`: replaces the Turing payload with a two-write chain (ported from
   `nlzy/turing-unlock`, itself derived from the same signed-Booter analysis as the rest of this
   file) that additionally releases ACR mutex 3 before the Booter's normal finalize path, and opens
   only `FEAT_PLM` + clears `WPR2_ADDR_HI` (Turing never opens `WPR_CFG_PLM` to the host, unlike
   Ampere/Ada).
3. `unlock_610.c`: `restore_frts()` and `run_privileged_writes()`'s pre-launch `0xbadf...` guard are
   skipped for the Turing family (both assume a WPR2 restore path Turing's own finalize already
   does); `unlock_transaction_reset()` skips the PCIe FLR for Turing and keeps the selectors instead
   (the chain's own finalize already leaves SEC2 halted and WPR2 cleared; an FLR here would discard
   them, matching `nlzy/turing-unlock`'s own rationale).
4. No new privileged register beyond ones already used elsewhere in this file for Ampere/Ada
   (`GU_WPR_CFG_PLM_OFFSET`/`GU_FEAT_*`, at Turing's own aperture offsets already defined upstream);
   no network, filesystem, process or syscall surface added; no change outside the three kernel
   source files above. The firmware file set and the 610.43.03 pin are unchanged.

### Independent evidence this fix works (read 2026-11-29, not run here — no Turing hardware)

Issue #242 and PR #294's own comment thread record independent hardware reports across all three
Turing dies, after this exact head commit: TU102 (RTX 2080 Ti, `#345`), TU104 (RTX 2070 SUPER,
RTX 2080 ×2, RTX 2080 SUPER, Unraid dual-GPU host), TU106 (RTX 2060 SUPER, RTX 2070 ×2, RTX 2060
Mobile), reporting clean unlocks and the expected `+46`–`+93%` FP16/BF16 gains, with zero
contradicting failure reports against this specific commit (as opposed to the pinned upstream
commit's own built-in Turing code, or `3.0.0-beta`, which are different payloads).

### Per spec 07 / ADR-0008, regardless of the above

Every recipe — Turing included, upstream Ampere/Ada included — is labelled **"untested,
potentially unstable"** in `samurai hw gpu-unlock status`/`enable` until *we* validate it on real
hardware. Nothing here has been. Third-party hardware reports are read-only input to source review,
not a substitute for our own hardware check (spec 11).

## Other forks considered, not pinned

- `Zagitta/gpu-unlock@3.0.0-beta` (`50c30a3`): Zagitta's own Turing fix, but bundled with unrelated
  A100/GA100 power-control changes (`tools/patch_inforom.py`, direct VBIOS power writes) we have no
  reason to carry; also unreleased/beta. Superseded here by the narrower PR #294 for Turing; Ampere/
  Ada stay on the pinned main-branch commit.
- `elias-gaeros/gpu-unlock@rtx4090`: the AD102 register-report source our pinned commit's own
  `ad102-v67` payload already credits and incorporates (see `recipes.c`'s comment at the pinned
  commit); nothing further to pull from it.
- `woodsonl/gpu-unlock-secure-boot`: Secure Boot module signing is being built separately on
  `feat/secure-boot`; out of scope for this package, not reviewed.
- Stale/unmaintained forks surfaced by `gh api .../forks` (`moiyy`, `0xSojalSec`, `miounet11`, ...):
  no commits ahead of a mirrored upstream snapshot; not reviewed further.

## Build and install, as `samurai-gpu-unlock-build` runs it (never here, never in CI)

1. Clone `https://github.com/Zagitta/gpu-unlock.git`, `git checkout 7eb51bc...`, verify `VERSION`
   reads `2.0.0` (the same check `packaging/arch/PKGBUILD`'s own `prepare()` makes).
2. `git apply fork-turing-tu10x.patch` (installed alongside this file at
   `/usr/share/samurai-gpu-unlock/fork-turing-tu10x.patch`, SHA-256 checked first).
3. `make install-arch` (`makepkg -sif`, **as the dedicated unprivileged `samurai-gpu-unlock-build`
   system account**, never root): makepkg itself downloads the two NVIDIA inputs over HTTPS and
   checks them against the SHA-256 sums already pinned in step 1's checked-out `PKGBUILD`; the
   whole build runs in a private `/var/tmp/samurai-gpu-unlock-build.*` directory (Arch's AppArmor
   `curl` profile refuses writes under `/var/lib`), removed on exit.
4. Root verifies the two resulting package files (`gpu-unlock-dkms-2.0.0-*.pkg.tar.zst`,
   `gpu-unlock-firmware-2.0.0-*.pkg.tar.zst`, exact names only) exist and then, only then, installs
   them with `pacman -U`. Nothing else the build produced is touched by root.
