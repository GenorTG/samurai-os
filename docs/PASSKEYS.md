# Passkeys on Samurai OS

Sign in to websites with WebAuthn passkeys ("Windows Hello" style) instead of passwords and
2FA codes. This page records what exists on Linux as of 2026-12-07, what Samurai ships, and
what is not possible yet. Check it again before changing the design: this area moves fast.

`samurai passkeys status` shows what this machine has; Toolbox → *Web & sign-in* is the same
in the GUI.

## What works, per authenticator

| Authenticator | Firefox (161) | Chromium (158) | Samurai ships |
|---|---|---|---|
| **This computer's TPM 2.0** (password-confirmed) | yes, as a USB security key | yes, as a USB security key | `samurai-passkeys` (off until `sudo samurai passkeys setup`) |
| **Security key** (YubiKey, SoloKey, Nitrokey, ...) | yes | yes | nothing needed: systemd's `60-fido-id.rules` gives the logged-in user access (`uaccess`) |
| **Phone** (hybrid: QR code + Bluetooth) | **no** on Linux ([bug 1543674]) | yes (BlueZ) | Bluetooth on by default |
| **Password manager** (KeePassXC, Bitwarden) | yes (its browser extension) | yes (its browser extension) | catalog apps `keepassXc`, `bitwarden` |
| **Google Password Manager** | no | only Google Chrome signed in to Google ([GPM desktop]); not ungoogled-chromium | nothing |
| Security key for **login / sudo** | | | catalog app `pam-u2f` (opt-in, see below) |

Verified on the test laptop (2026-12-07, TPM 2.0, no fingerprint reader):
demo.yubico.com (webauthn.io was down that day) register + sign in with the TPM passkey in
Firefox and in Chromium; a wrong password refuses; Chromium offers the phone QR next to it.
Rows: `docs/qa/desktop-widgets-2026-12-06.md`.

## Why a virtual security key, not a "platform authenticator"

Windows (Hello), macOS/iOS and Android have an OS API that browsers call for passkeys. **Linux
has none that Firefox or Chromium call today.** The cross-desktop effort to add one is
*Credentials for Linux* ([credentialsd], [libwebauthn], [FOSDEM 2026 talk]): a D-Bus service
and proposed XDG portal. As of 2026-12-07 browsers reach it only through a test web extension
(working on webauthn.io and demo.yubico.com only) or a patched Firefox Flatpak; its own
roadmap lists the TPM-backed platform authenticator as not built. Not usable for everyone yet.

What both browsers *do* talk to on Linux is any FIDO2 HID device (`/dev/hidraw*`). So the
built-in authenticator is a **virtual FIDO2 security key** created through `/dev/uhid`, whose
keys live in the TPM. Projects compared (all checked 2026-12-07):

| Project | Language | Keys | Passkeys (CTAP2, discoverable) | User verification | Verdict |
|---|---|---|---|---|---|
| tpm-fido | Go | TPM | **no** (U2F only: sites say "device can't be used") | presence | no |
| [fidorium] | Rust | TPM | yes | presence only (pinentry), no UV | no UV |
| [TuSK] | Rust | TPM, OpenSK core | yes | pinentry presence | older, less maintained |
| [gaze-fido] | Rust + Qt | TPM | yes | face (Gaze) | experimental |
| **[linux-passkey]** | Rust | TPM (each key `fixed_tpm`, signed inside the TPM; store AES-256-GCM, key sealed to the TPM) | CTAP 2.1, discoverable, credProtect, hmac-secret, largeBlobs | built-in UV via an *approval agent* (pluggable), fprintd optional | **used** (Apache-2.0, pinned commit) |

linux-passkey also patches OpenSK for Firefox's non-canonical CBOR ([bug 2090860]) and
answers Deny with `OPERATION_DENIED` so browsers do not retry.

## How Samurai sets it up (`samurai-passkeys`)

- `linux-passkey` (pinned commit, OpenSK pinned + its patches) under
  `/usr/lib/samurai/passkeys/`, run by **`samurai-passkeys@<user>.service`**: a *system* unit
  with `User=<user>`, so `/dev/uhid` (it can create any HID device, keyboards too) and
  `/dev/tpmrm0` are granted to this service only (`SupplementaryGroups=samurai-passkey tss`),
  never to the login session. Sandboxed: homes hidden, no network, only those two devices.
  Store: `/var/lib/samurai-passkeys/<user>` (0700); useless without this TPM.
- **User verification** is Samurai's approval agent (`passkeys/agent`, Rust): every
  registration and sign-in is a polkit check of `org.samurai.passkeys.use`
  (`auth_self`, asked every time, never `_keep`), so KDE's polkit dialog asks for the
  **account password**. Polkit refuses message text from unprivileged callers, so the site
  and account appear in a notification beside the dialog. Site text is stripped of control
  characters and capped. The agent never approves by itself; a website can never reset the
  store (`samurai passkeys reset` only).
- **Fingerprint**: when the machine has a reader and `fprintd`, add `pam_fprintd.so` to
  `/etc/pam.d/polkit-1` (auth sufficient, before `pam_unix`) and the same polkit dialog takes
  a finger. Not tested yet: the test laptop has no reader.
- `samurai passkeys setup` needs TPM 2.0 (refuses otherwise and says what still works),
  installs the package with pacman when missing, enables the unit, verifies it runs.
  `off` keeps the passkeys; `reset` deletes them.

Sites see "security key" (not "this device"): they ask "insert your security key" and some
show "unknown device". That is the honest name for it on Linux today. linux-passkey's browser
extension can present it as a platform authenticator; not shipped (an extension needs a store
release and per-browser installation).

## Security keys for login and sudo (opt-in)

`samurai apps install pam-u2f`, then as your user `pamu2fcfg > ~/.config/Yubico/u2f_keys`,
then add `auth sufficient pam_u2f.so cue` at the top of `/etc/pam.d/sudo` (and/or
`/etc/pam.d/sddm`). Keep a root shell open while testing. Samurai never edits PAM by itself.

## Not possible yet on Linux (2026-12-07)

- A real **platform authenticator** that browsers call natively ("this device" instead of
  "security key"): waits for credentialsd/portal adoption in Firefox and Chromium.
- **Phone passkeys in Firefox** (hybrid transport): [bug 1543674]. Use Chromium for it.
- **Syncing** the TPM passkeys to other devices: by design they never leave this TPM.
  Register a second authenticator (phone, security key) on each site as a backup.
- **Windows Hello-style PIN** separate from the account password: the polkit dialog asks for
  the account password (or fingerprint).

[bug 1543674]: https://bugzilla.mozilla.org/show_bug.cgi?id=1543674
[bug 2090860]: https://bugzilla.mozilla.org/show_bug.cgi?id=2090860
[GPM desktop]: https://developer.chrome.com/blog/passkeys-gpm-desktop
[credentialsd]: https://github.com/linux-credentials/credentialsd
[libwebauthn]: https://github.com/linux-credentials/libwebauthn
[FOSDEM 2026 talk]: https://archive.fosdem.org/2026/schedule/event/838A8N-credentials-for-linux-bringing-passkeys-to-linux/
[fidorium]: https://github.com/edg-l/fidorium
[TuSK]: https://github.com/irtimmer/TuSK
[gaze-fido]: https://github.com/ifloppy/gaze-fido
[linux-passkey]: https://github.com/koxu1996/linux-passkey
