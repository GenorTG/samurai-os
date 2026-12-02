# Apps catalog: one list for the installer and for later

Every optional application Samurai OS offers lives in one catalog. The graphical installer, the
terminal installer, the toolbox GUI (Applications page) and the `samurai apps` command all read
it, so what you can pick at install time you can also install, remove or repair afterwards.

## Where the list comes from
| File | Role |
|------|------|
| `catalog/garuda-setup-wizard.toml` | generated from Garuda's list (never edit; `scripts/import-garuda-catalog.py`) |
| `catalog/samurai.toml` | **ours**: new apps, `[[override]]` fixes, bundles, categories, hidden entries |
| `/etc/samurai/catalog.d/*.toml` | **yours** (per machine, see below) |

The shipped files install to `/usr/share/samurai/catalog/` with the `samurai-tools` package, so a
package update brings new apps (for example Vesktop) to systems that are already installed.
Merge rules are at the top of `catalog/samurai.toml`; unknown fields are errors, so a typo never
silently changes what gets installed.

## Using it after the install
```
samurai apps list [--installed] [--category communication]
samurai apps search discord
samurai apps info vesktop
samurai apps install vesktop @gaming        # one pacman transaction, then enables services
samurai apps remove vesktop                 # keeps packages another installed app uses
samurai apps repair docker                  # reinstalls only packages with missing files
samurai apps repair docker --force          # reinstalls every package of the app
```
The toolbox GUI does the same: each row has Install / Repair… / Remove… (polkit verbs
`apps-install`, `apps-remove`, `apps-repair`, `apps-reinstall`). Repair on a healthy app offers a
full reinstall instead of doing nothing silently. Apps installed by a vendor script
(`user-script`) are repaired by running the vendor's installer again.

## Your own apps and overrides
Drop `*.toml` files into `/etc/samurai/catalog.d/` (or the directory in
`$SAMURAI_LOCAL_CATALOG_DIR`). They use the same format as `samurai.toml` but may contain only
`[[app]]`, `[[override]]`, `[[bundle]]` and `[[category]]`:
```toml
[[app]]
id = "my-editor"
name = "My editor"
category = "development"
packages = ["helix"]
source = "arch"          # arch | multilib | cachyos | chaotic | samurai | flatpak | user-script
```
Files load in name order and survive package updates. A broken file (duplicate id, unknown field
or table, bad override) is skipped with a warning on stderr; the rest of the catalog still loads.
The installer reads the catalog as shipped on the live medium: local files only affect an
installed system.

## What the installer does *not* list under Applications
Choices the wizard owns on a page of its own (Docker and Ollama on Development, the gaming
launchers on Gaming, AI command-line tools on Development) are filtered out of the Applications
page (`WIZARD_OWNED_APPS` in `installer/gui/samurai_installer/engine.py`) so one decision is never
asked twice. They stay in the catalog, so the toolbox can still install, remove and repair them.

## Adding an app (checklist)
1. Entry in `catalog/samurai.toml` (`source` must be right; CI `ci/check-catalog.sh` verifies the
   package resolves in the enabled repos).
2. Copy to `iso/airootfs/usr/share/samurai/catalog/samurai.toml`, run `ci/update-pkg-sums.py`,
   bump `pkgrel` of `samurai-tools` (a published file name never changes bytes).
3. `python3 -m pytest -q tests/unit`; publish the repo, then build the ISO.
