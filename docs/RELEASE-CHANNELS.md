# Stable and beta

| Route | git | packages (`GenorTG/samurai-repo`) | who |
|---|---|---|---|
| beta | branch `beta` | `x86_64-testing` | new changes, not tested by a person |
| stable | branch `main` | `x86_64` | a beta that proved itself in real use |

- All work lands on `beta`. Never commit to `main`.
- Publish a beta: commit, push `beta`, then `ci/release-beta.sh` (tags `beta-<version>`).
- Promote, only when Genor says so: `ci/promote-stable.sh beta-<version> --yes`. It copies the same
  package files (no rebuild) and fast-forwards `main`.
- A package that changed needs a new `pkgrel`; the build refuses to reuse a published name.

## On a machine
- `samurai channel status`, `samurai channel beta`, `samurai channel stable`, or Toolbox > Updates.
- A system without the command yet: `scripts/enable-beta.sh` (once).
- Going back to stable reinstalls stable Samurai packages only. Settings written by a newer version are
  not converted back; use the snapshot taken before the update if that matters.

## State on 2026-12-19
`main` already holds source changes made after the last stable release (v0.0.1.359) that were not proven
in use. Stable packages are unaffected. `main` lines up with a tested state at the first promotion.
