# ADR-0011 — Large upstream binaries come from upstream, packaged on the machine

**Status:** accepted for the branch (Genor 2026-12-01); publishing needs the release decision below

## Context
Genor (2026-12-01): "just use the official third party links, we don't need to host them on our
github. The internet installer pulls those things during install, while the offline installer has
them baked into the ISO with versions properly, from the third party sources."

`[samurai]` hosted repackaged upstream binaries: `samurai-proton-ge` (514 MiB),
`samurai-miniforge` (174 MiB), `samurai-python310…313` (27–33 MiB each).

Checked against the live sync databases on 2026-12-01 (core, extra, multilib, cachyos, chaotic-aur):
- GE-Proton: in none (only `proton-cachyos-*`, a different Proton). AUR `proton-ge-custom-bin` has an
  epoch.
- Miniforge: in none (chaotic-aur has `anaconda` and `micromamba-bin`; AUR `miniforge` is older).
- Python: cachyos has only `python311` (3.11.18) and `python313` (3.13.15, behind our 3.13.18);
  they install into `/usr`. Nothing has 3.10 or 3.12.

pacman cannot download a repository package from a foreign URL: a repo database names files below
`Server=` only. So "no hosting" means somebody on the receiving side turns the upstream archive into
a package.

## Decision
The pinned PKGBUILDs stay; they now run where the package is needed.

- New small package **`samurai-upstream`** (in `[samurai]`, a dependency of `samurai-tools`) ships
  the recipes (the same PKGBUILDs: official release URL, version, checksum) and one tool,
  `samurai-upstream` (`samurai upstream …`).
- The tool runs `makepkg` as the unprivileged system account `samurai-upstream`, with our own
  `makepkg.conf` (download retries, no compression on the target), then installs exactly the one
  resulting file with `pacman -U` after checking its name and version. pacman stays the only
  installer (ADR-0002) and owns every file. Same model as gpu-unlock (ADR-0008).
- Nothing new to install for building: `samurai-base` already depends on `base-devel`;
  `samurai-upstream` declares `fakeroot`.
- **Online install:** the planner prints `upstream NAME` instead of `pkg NAME`; postinstall builds
  each after the pacman transaction. A failed download never fails the install: it becomes a
  first-boot note.
- **Offline ISO:** `ci/build-iso.sh` runs the same tool and recipes in the build container
  (downloads from upstream, checksums verified) and puts the packages, with their versions, into the
  offline repository. Installed systems end up with identical package names and versions.
- **Updates:** a pin bump ships as a new `samurai-upstream`. `samurai update` runs
  `samurai-upstream update` after its `pacman -Syu`, which rebuilds the installed ones that are
  older than their pin. A failed rebuild is a warning; the installed version stays.
- `samurai apps` and `samurai adopt` treat a recipe as a package source below every repository.
- Miniforge writes its prefix into its files, so it must be built at `/opt/miniforge`. The build
  runs in a private mount namespace with an empty directory mounted there: an installed Miniforge is
  never touched until pacman replaces it.
- Existing installs need no migration: the installed packages keep their names and versions, become
  "foreign" to pacman once the repository drops them, and are updated by the new path.

## Rejected
- `uv python install`, running the Miniforge installer or unpacking GE-Proton directly: files
  pacman does not know about (ADR-0002), no `pacman -R`, a second update path per tool.
- A package whose install script downloads the payload: unowned files, and pacman reports success
  when the download failed.
- Building inside a pacman hook: pacman holds its lock, so the result cannot be installed.
- CachyOS `python311`/`python313` for two of four versions: two layouts, 3.13 behind upstream.

## Consequences
- Plain `pacman -Syu` (or yay) updates the recipes but not these packages; a hook says to run
  `sudo samurai upstream update`. `samurai update` and the toolbox do it by themselves.
- A first install or rebuild of GE-Proton downloads about 570 MiB and needs about 6 GiB of free
  space while it runs.
- Upstream availability matters now: all three upstreams are GitHub releases. Downloads retry, and a
  checksum that does not match stops the build. If upstream deletes or replaces a release, that pin
  cannot be installed until it is bumped; the offline ISO is unaffected.
- A pin bump is: edit the recipe, bump `samurai-upstream`'s `pkgrel`.
- Licensing: `[samurai]` no longer redistributes these binaries. The offline ISO still does, with
  the license files each package carries, so the obligations for the ISO are unchanged.

## Release decision (owner)
Online ISOs released before this change install these packages with `pacman -S` from `[samurai]`.
Once the repository is published without them, those ISOs fail during postinstall for profiles that
select gaming (GE-Proton), conda or an extra Python (the default profile selects the first two).
Recommendation: publish the repository and a new pair of ISOs back to back and mark older ISOs as
superseded. The alternative is to keep the old files in the repository for a transition period.
