# samurai-caprine: pin review

Pin: `bankjaneo/caprine` v2.63.7 (tag object `23711687`, commit `bb4319f7`), asset
`Caprine-2.63.7-amd64.deb`, uploaded by `github-actions[bot]`, SHA-256 in the PKGBUILD.

## Why this upstream
- `sindresorhus/caprine`: last release and commit 2026-01-02. It loads messenger.com, which Meta
  retired on 2026-04-15; users report it stopped working (upstream issues #2374, #2383).
- The fork loads `facebook.com/messages`, releases often (2.63.7 on 2026-11-29) and is linked from
  upstream issue #2374. One main maintainer, who says AI tools write part of it.
- Messenger-only accounts (no Facebook account) cannot sign in on the web at all.

## Checked on 2026-12-01
- Release packages ship world-writable files (70 in the `.deb`, same in the `.pkg.tar.zst`),
  including the program itself. The PKGBUILD resets all modes and fails the build otherwise.
- Release packages enable an updater (`autoUpdate` defaults to true) that downloads releases and
  installs them with the system package manager. Removing `resources/app-update.yml` and
  `resources/package-type` leaves electron-updater 6.8.9 on `AppImageUpdater`, which is inactive
  while `APPIMAGE` is unset (read in `app.asar`).
- Host names in `source/`: facebook.com, fbcdn.net, workplace.com, emojipedia.org, github.com,
  buymeacoffee.com.

## Not checked
- No source audit of the fork against upstream, and no rebuild from source to compare binaries.
  The app holds a Facebook session: treat it as trusting the fork's maintainer.
- Bundled Electron/Chromium gets security fixes only through a new fork release and pin bump.

## Pin bump
New version and checksums, `tar` listing (new files, install scripts), the updater logic in
`app.asar`, host names in `source/`, then update this file.
