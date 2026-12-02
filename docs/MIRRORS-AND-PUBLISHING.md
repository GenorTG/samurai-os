# Where Samurai OS lives online, and how to publish it

GitHub is the main mirror for everything for now (Genor 2026-12-02). Your own servers can be added
later without touching the installed systems: they follow `samurai-mirrorlist`.

| What | Primary (GitHub) | Notes |
|------|------------------|-------|
| Source, catalog, installer, docs | `GenorTG/samurai-os`, branch `main` | the app lists (`catalog/*.toml`) are in the repo and also installed by `samurai-tools` |
| Package repo `[samurai]` | `GenorTG/samurai-repo` releases `x86_64` (stable) and `x86_64-testing` | signed packages + signed db; pacman follows the redirect |
| ISOs | `GenorTG/samurai-os` releases, tag `v<VERSION>` | `ci/release-iso.sh` |
| Fallback mirror | `repo.smart-samurai.pl` (not working yet: TLS) | second `Server =` line in `samurai-mirrorlist` |

Large third-party files (GE-Proton, Python builds, Miniforge) are **not** hosted by us (ADR-0011):
`samurai upstream` builds them on the user's machine from the official release.

## Publishing a package update (repo first, ISO second)
1. Edit the package; bump its `pkgrel` (a published file name never changes bytes; the build
   refuses to overwrite). New catalog entry or script: `docs/APPS-CATALOG.md` checklist.
2. `python3 -m pytest -q tests/unit`, then push `main`; check `gh run list -b main` is green.
3. `bash ci/build-repo.sh build/repo.new` (docker, signing subkey from `~/samurai-keys`, see `docs/KEYS.md`).
   Packages named in `ci/legacy-packages.txt` are copied from the published channel so the released
   ISO keeps installing; delete a line when the last ISO needing it is retired.
4. `bash ci/publish-repo.sh build/repo.new x86_64-testing`, test, then `... x86_64` (stable). The
   script uploads packages first, the db last, removes stale assets and verifies the remote set.
5. Only then build and publish an ISO (`ci/build-iso.sh`, `ci/release-iso.sh`).
`samurai apps check --strict` in CI needs the stable channel to carry every `source = "samurai"`
package, so publish stable before the catalog entry reaches `main` CI, or expect that job red.

## Adding your own mirror later
1. Serve the two channel directories as static files (`/samurai/x86_64`, `/samurai-testing/x86_64`).
2. Sync with the same files the publish script uploads (db and packages from one build).
3. Add a `Server =` line to `pkgbuilds/samurai-mirrorlist` and bump its pkgrel. Order = priority.
Nothing else changes: the signing key is the trust anchor, not the server.
