//! `samurai security secureboot` (spec 09, ADR-0010): the firmware starts signed unified kernel
//! images itself, signed with this machine's own keys beside Microsoft's. No boot manager.
//!
//! Rules that keep the machine bootable and the "on" light honest, all tested:
//! - only whole unified kernel images (kernel + initramfs + command line in one file) are signed.
//!   A signed bare kernel would accept any initramfs (sbctl's own mkinitcpio hook does that and is
//!   masked); so would a signed boot manager, because systemd-stub adds whatever initramfs a loader
//!   hands it to the embedded one, Secure Boot or not;
//! - nothing read from the ESP is ever signed: anyone holding the machine can write it. The kernel
//!   comes from the root filesystem; the mkinitcpio post hook copies each initramfs into a
//!   root-only store the moment it is generated, and images are built from that copy only;
//! - a new image is built and signed beside the old one, verified, flushed, then renamed over it:
//!   any failure leaves the previous image in place;
//! - the keys are enrolled last, when everything the firmware will be asked to start is signed;
//! - `EFI/BOOT/BOOTX64.EFI` is a copy of the default image, `samurai-lkg.efi` a copy of the image
//!   that last booted: the firmware tries it by itself when the default is refused.

use super::{efi_flag, is_root, root_encrypted, SECUREBOOT_VAR, SETUPMODE_VAR};
use crate::boot::{self, settings::Change, Kernel};
use crate::health::{json_escape, system::System};

pub const STATE: &str = "/etc/samurai/secureboot.conf";
pub const CMDLINE: &str = "/etc/kernel/cmdline";
pub const ESP_DIR: &str = "/boot/EFI/Linux";
/// Written by the installer when the boot partition belongs to another system too (ADR-0012).
/// Setup replaces `EFI/BOOT/BOOTX64.EFI`, which may then be that system's way to start.
const SHARED_ESP_MARKER: &str = "/boot/EFI/samurai/install-owner";
pub const LAST_GOOD: &str = "samurai-lkg.efi";
/// Appended to every signed command line. systemd-stub hands credential files from the ESP to
/// systemd, and without a TPM an unauthenticated one is accepted: it can write any file as root.
pub const HARDENING: [&str; 2] = [
    "systemd.import_credentials=no",
    "systemd.credentials_boot_policy=strict",
];
const MANIFESTS: &str = "/var/lib/samurai/secureboot";
const WORK: &str = "/run/samurai-secureboot";
const KEYS: &str = "/var/lib/sbctl/keys";
const DB_KEY: &str = "/var/lib/sbctl/keys/db/db.key";
const DB_CERT: &str = "/var/lib/sbctl/keys/db/db.pem";
const SBCTL_FILES: &str = "/var/lib/sbctl/files.json";
/// mkinitcpio takes the first hook of a name: this one hides sbctl's, which signs bare kernels.
pub const MASK: &str = "/etc/initcpio/post/sbctl";
const MASK_BODY: &str = "#!/bin/sh\n# written by samurai (Secure Boot): sbctl's hook would sign the bare kernel, which then\n# boots with any initramfs. samurai-secureboot signs whole unified kernel images instead.\nexit 0\n";
const STUB: &str = "/usr/lib/systemd/boot/efi/linuxx64.efi.stub";
/// The removable-media path every firmware knows: a copy of the default image.
pub const DEFAULT_PATH: &str = "/boot/EFI/BOOT/BOOTX64.EFI";
/// Where a signed boot manager would sit (`bootctl` installs the `.signed` file when it exists).
const BOOT_MANAGERS: [&str; 2] = [
    "/boot/EFI/systemd/systemd-bootx64.efi",
    "/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed",
];
const BOOTED_IMAGE: &str =
    "/sys/firmware/efi/efivars/StubImageIdentifier-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f";
const LIMINE_BINARY: &str = "/usr/share/limine/BOOTX64.EFI";
const LIMINE_ESP_COPY: &str = "/boot/EFI/BOOT/limine.conf";
/// Suffix of boot menu files set aside while Secure Boot is managed.
const ASIDE: &str = ".secureboot-off";
const BLESS: &str = "samurai-secureboot-bless.service";
const ENTRY: &str = "Samurai OS";
const ENTRY_LAST_GOOD: &str = "Samurai OS (last good image)";
const TOOLS: [&str; 6] = [
    "/usr/bin/sbctl",
    "/usr/bin/sbsign",
    "/usr/bin/sbverify",
    "/usr/bin/ukify",
    "/usr/bin/efibootmgr",
    STUB,
];

/// Whether Samurai manages the signed boot chain on this installation.
pub fn managed(sys: &dyn System) -> bool {
    sys.exists(STATE)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Settings {
    pub default: String,
    pub timeout: u32,
}

pub fn settings(sys: &dyn System) -> Settings {
    let text = sys.read(STATE).unwrap_or_default();
    let value = |key: &str| {
        text.lines()
            .find_map(|l| l.strip_prefix(key)?.strip_prefix('='))
            .map(str::trim)
    };
    Settings {
        default: value("default").unwrap_or_default().to_string(),
        timeout: value("timeout").and_then(|t| t.parse().ok()).unwrap_or(3),
    }
}

fn write_settings(sys: &dyn System, s: &Settings) -> Result<(), String> {
    sys.write(
        STATE,
        &format!(
            "# Secure Boot is managed by samurai (samurai security secureboot)\ndefault={}\ntimeout={}\n",
            s.default, s.timeout
        ),
    )
}

/// Run a program with its output visible; anything but exit 0 is an error.
fn must(sys: &dyn System, prog: &str, args: &[&str]) -> Result<(), String> {
    match sys.run_visible(prog, args) {
        Some(0) => Ok(()),
        Some(code) => Err(format!("{prog} {} exited {code}", args.join(" "))),
        None => Err(format!("{prog} is not installed")),
    }
}

fn signed(sys: &dyn System, path: &str) -> bool {
    sys.run("sbverify", &["--cert", DB_CERT, path])
        .is_some_and(|o| o.code == 0)
}

/// `sha256sum` of every file, or `None` when one cannot be read.
fn digest(sys: &dyn System, files: &[&str]) -> Option<String> {
    sys.run("sha256sum", files)
        .filter(|o| o.code == 0)
        .map(|o| o.stdout)
}

/// Copy a file over `to` so that an interruption leaves either the old or the new content.
fn replace(sys: &dyn System, from: &str, to: &str) -> Result<(), String> {
    let tmp = format!("{to}.tmp");
    let result = must(sys, "cp", &["--", from, &tmp])
        .and_then(|()| must(sys, "sync", &["-f", &tmp]))
        .and_then(|()| must(sys, "mv", &["-f", "--", &tmp, to]))
        .and_then(|()| must(sys, "sync", &["-f", to]));
    if result.is_err() {
        let _ = sys.remove(&tmp);
    }
    result
}

/// One unified kernel image this machine should have.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Image {
    pub kernel: String,
    pub fallback: bool,
}

impl Image {
    pub fn file(&self) -> String {
        let suffix = if self.fallback { "-fallback" } else { "" };
        format!("samurai-{}{suffix}.efi", self.kernel)
    }

    fn path(&self) -> String {
        format!("{ESP_DIR}/{}", self.file())
    }

    fn initramfs(&self) -> String {
        let suffix = if self.fallback { "-fallback" } else { "" };
        format!("/boot/initramfs-{}{suffix}.img", self.kernel)
    }

    /// The root-only copy images are built from.
    fn trusted(&self) -> String {
        let suffix = if self.fallback { "-fallback" } else { "" };
        format!("{MANIFESTS}/initramfs-{}{suffix}.img", self.kernel)
    }

    /// Kernel release the stored initramfs was generated for.
    fn trusted_release(&self) -> String {
        format!("{}.release", self.trusted())
    }

    fn title(&self) -> String {
        if self.fallback {
            format!("Samurai OS ({}, fallback initramfs)", self.kernel)
        } else {
            format!("Samurai OS ({})", self.kernel)
        }
    }
}

pub fn images(kernels: &[Kernel]) -> Vec<Image> {
    kernels
        .iter()
        .flat_map(|k| {
            let one = |fallback| Image {
                kernel: k.name.clone(),
                fallback,
            };
            std::iter::once(one(false)).chain(k.fallback.then(|| one(true)))
        })
        .collect()
}

fn manifest_path(name: &str) -> String {
    format!("{MANIFESTS}/{name}.sha256")
}

/// The installed release (modules directory) of `kernel`, whose `vmlinuz` is on the root filesystem.
fn release(sys: &dyn System, kernel: &str) -> Option<String> {
    sys.list_dir("/usr/lib/modules").into_iter().find(|d| {
        sys.read(&format!("/usr/lib/modules/{d}/pkgbase"))
            .is_some_and(|p| p.trim() == kernel)
    })
}

fn vmlinuz(release: &str) -> String {
    format!("/usr/lib/modules/{release}/vmlinuz")
}

/// The release the stored initramfs fits, only when it is the installed one.
fn matching_release(sys: &dyn System, image: &Image) -> Option<String> {
    let installed = release(sys, &image.kernel)?;
    let stored = sys.read(&image.trusted_release())?;
    (sys.exists(&image.trusted()) && stored.trim() == installed).then_some(installed)
}

/// Copy a freshly generated initramfs into the root-only store. Only the mkinitcpio post hook may
/// call this: at any later time the file on the ESP could be anybody's.
fn take_initramfs(sys: &dyn System, image: &Image) -> Result<(), String> {
    let installed =
        release(sys, &image.kernel).ok_or(format!("no installed modules for {}", image.kernel))?;
    // root only: an initramfs can hold key material
    must(sys, "install", &["-d", "-m", "700", MANIFESTS])?;
    let tmp = format!("{}.tmp", image.trusted());
    must(sys, "install", &["-m600", &image.initramfs(), &tmp])?;
    must(sys, "mv", &["-f", "--", &tmp, &image.trusted()])?;
    sys.write(&image.trusted_release(), &format!("{installed}\n"))
}

/// What the manifest of an up-to-date image holds: its inputs and the signed file itself.
fn fingerprint(sys: &dyn System, image: &Image) -> Option<String> {
    let kernel = vmlinuz(&release(sys, &image.kernel)?);
    digest(
        sys,
        &[&kernel, &image.trusted(), CMDLINE, STUB, &image.path()],
    )
}

/// Why an image needs rebuilding; `None` when it is signed and matches its inputs.
fn stale(sys: &dyn System, image: &Image) -> Option<&'static str> {
    if !sys.exists(&image.path()) {
        return Some("missing");
    }
    if !signed(sys, &image.path()) {
        return Some("not signed with this machine's key");
    }
    if matching_release(sys, image).is_none() {
        return Some("no initramfs from mkinitcpio for the installed kernel");
    }
    let recorded = sys.read(&manifest_path(&image.file()));
    (recorded.is_none() || recorded != fingerprint(sys, image))
        .then_some("older than the installed kernel, initramfs or command line")
}

fn sign(sys: &dyn System, from: &str, to: &str) -> Result<(), String> {
    must(
        sys,
        "sbsign",
        &["--key", DB_KEY, "--cert", DB_CERT, "--output", to, from],
    )?;
    if !signed(sys, to) {
        return Err(format!("the signature of {to} does not verify"));
    }
    Ok(())
}

/// systemd-stub (262) adds `console=uart,io,0x3f8 console=hvc0 console=tty0` to an image
/// whose command line has no `console=` when it finds a serial or VirtIO console (VMs, and
/// PCs with a legacy UART). Plymouth turns its splash off for any serial console, so the
/// passphrase prompt came up as text under Secure Boot (VM 2026-12-07). The splash keeps
/// the serial console's output and still draws.
pub const SPLASH_WITH_SERIAL: &str = "plymouth.ignore-serial-consoles";

/// The command line an image carries: the system's, then [`HARDENING`] (the last value wins),
/// and [`SPLASH_WITH_SERIAL`] when the system asks for the splash.
fn signed_cmdline(cmdline: &str) -> String {
    let own: Vec<&str> = cmdline
        .split_whitespace()
        .filter(|w| !HARDENING.contains(w) && *w != SPLASH_WITH_SERIAL)
        .collect();
    let splash = own.contains(&"splash");
    let mut words: Vec<&str> = own.into_iter().chain(HARDENING).collect();
    if splash {
        words.push(SPLASH_WITH_SERIAL);
    }
    format!("{}\n", words.join(" "))
}

fn build(sys: &dyn System, image: &Image) -> Result<(), String> {
    let installed = matching_release(sys, image).ok_or(format!(
        "{}: no initramfs for the installed {} kernel; run: sudo mkinitcpio -P",
        image.file(),
        image.kernel
    ))?;
    // a private directory: an initramfs can hold key material
    must(sys, "install", &["-d", "-m", "700", WORK, MANIFESTS])?;
    must(sys, "mkdir", &["-p", ESP_DIR])?;
    let release = format!("{WORK}/os-release");
    sys.write(
        &release,
        &format!(
            "ID=samurai\nNAME=\"Samurai OS\"\nPRETTY_NAME=\"{}\"\n",
            image.title()
        ),
    )?;
    let cmdline = format!("{WORK}/cmdline");
    let own = sys.read(CMDLINE).ok_or(format!("cannot read {CMDLINE}"))?;
    sys.write(&cmdline, &signed_cmdline(&own))?;
    let unsigned = format!("{WORK}/{}", image.file());
    let tmp = format!("{}.tmp", image.path());
    let result = must(
        sys,
        "ukify",
        &[
            "build",
            &format!("--linux={}", vmlinuz(&installed)),
            &format!("--initrd={}", image.trusted()),
            &format!("--cmdline=@{cmdline}"),
            &format!("--os-release=@{release}"),
            &format!("--output={unsigned}"),
        ],
    )
    .and_then(|()| sign(sys, &unsigned, &tmp))
    .and_then(|()| must(sys, "sync", &["-f", &tmp]))
    .and_then(|()| must(sys, "mv", &["-f", "--", &tmp, &image.path()]))
    .and_then(|()| must(sys, "sync", &["-f", &image.path()]));
    let _ = sys.remove(&unsigned);
    if let Err(e) = result {
        let _ = sys.remove(&tmp);
        return Err(format!("{}: {e}", image.file()));
    }
    let print = fingerprint(sys, image).ok_or(format!("cannot hash {}", image.file()))?;
    sys.write(&manifest_path(&image.file()), &print)
}

/// A bare kernel carrying our signature boots with any initramfs: put the unsigned copy back.
fn signed_bare_kernels(sys: &dyn System, kernels: &[Kernel]) -> Vec<String> {
    kernels
        .iter()
        .map(|k| k.name.clone())
        .filter(|k| signed(sys, &format!("/boot/vmlinuz-{k}")))
        .collect()
}

fn restore_kernel(sys: &dyn System, kernel: &str) -> Result<(), String> {
    let installed = release(sys, kernel).ok_or(format!("no installed modules for {kernel}"))?;
    must(
        sys,
        "install",
        &[
            "-m644",
            &vmlinuz(&installed),
            &format!("/boot/vmlinuz-{kernel}"),
        ],
    )
}

/// The image the firmware's default path should hold.
fn default_image(sys: &dyn System, wanted: &[Image]) -> Option<Image> {
    let name = settings(sys).default;
    wanted
        .iter()
        .find(|i| i.kernel == name && !i.fallback)
        .or_else(|| wanted.first())
        .cloned()
}

fn same_file(sys: &dyn System, a: &str, b: &str) -> bool {
    sys.run("cmp", &["-s", a, b]).is_some_and(|o| o.code == 0)
}

fn install_default(sys: &dyn System, image: &Image) -> Result<(), String> {
    must(sys, "mkdir", &["-p", "/boot/EFI/BOOT"])?;
    replace(sys, &image.path(), DEFAULT_PATH)
}

fn signed_boot_managers(sys: &dyn System) -> Vec<&'static str> {
    BOOT_MANAGERS
        .into_iter()
        .filter(|p| sys.exists(p) && signed(sys, p))
        .collect()
}

/// sbctl's database re-signs its files after updates: none of these may be in it.
fn sbctl_signs_something_unsafe(sys: &dyn System) -> bool {
    sys.read(SBCTL_FILES).is_some_and(|f| {
        let f = f.to_lowercase();
        ["/vmlinuz", "systemd-boot", "limine"]
            .iter()
            .any(|n| f.contains(n))
    })
}

fn installed_kernel_names(sys: &dyn System) -> Vec<String> {
    sys.list_dir("/usr/lib/modules")
        .iter()
        .filter_map(|d| sys.read(&format!("/usr/lib/modules/{d}/pkgbase")))
        .map(|p| p.trim().to_string())
        .collect()
}

/// Images of removed kernels and files an interrupted write left behind.
fn leftovers(sys: &dyn System, wanted: &[Image]) -> Vec<String> {
    let installed = installed_kernel_names(sys);
    sys.list_dir(ESP_DIR)
        .into_iter()
        .filter(|f| f.starts_with("samurai-") && f != LAST_GOOD)
        .filter(|f| {
            if f.ends_with(".tmp") {
                return true;
            }
            let Some(stem) = f.strip_suffix(".efi") else {
                return false;
            };
            let stem = &stem["samurai-".len()..];
            let kernel = stem.strip_suffix("-fallback").unwrap_or(stem);
            // an installed kernel whose initramfs is not built yet keeps its previous image
            !wanted.iter().any(|w| &w.file() == f) && !installed.iter().any(|k| k == kernel)
        })
        .collect()
}

fn need_root(sys: &dyn System) -> Result<(), String> {
    if !is_root(sys) {
        return Err("needs root (try: sudo samurai security secureboot ...)".into());
    }
    if !boot::boot_readable(sys) {
        return Err("/boot cannot be read (check that the ESP is mounted)".into());
    }
    Ok(())
}

/// Build and sign whatever is out of date. All kernels are attempted; one failure fails the call.
fn sync_images(sys: &dyn System, wanted: &[Image], apply: bool) -> Result<Vec<String>, String> {
    let mut changes = Vec::new();
    let mut errors = Vec::new();
    for image in wanted {
        let Some(why) = stale(sys, image) else {
            continue;
        };
        changes.push(format!("sign {} ({why})", image.file()));
        if apply {
            if let Err(e) = build(sys, image) {
                errors.push(e);
            }
        }
    }
    if errors.is_empty() {
        Ok(changes)
    } else {
        Err(format!(
            "signing failed, previous images are kept: {}",
            errors.join("; ")
        ))
    }
}

/// Bring the signed boot chain in line with the system. `initramfs` limits the work to the image
/// built from that file (the mkinitcpio post hook: other kernels may be half-way through an update).
/// Returns the changes made, or needed when `apply` is false. Nothing to do when not managed.
pub fn sync(sys: &dyn System, initramfs: Option<&str>, apply: bool) -> Result<Vec<String>, String> {
    if !managed(sys) {
        return Ok(Vec::new());
    }
    need_root(sys)?;
    if !sys.exists(DB_KEY) {
        return Err(format!(
            "the signing key {DB_KEY} is gone: turn Secure Boot off in the firmware setup, then run samurai security secureboot setup again from setup mode"
        ));
    }
    let kernels = boot::bootable_kernels(sys);
    let mut wanted = images(&kernels);
    if let Some(path) = initramfs {
        wanted.retain(|i| i.initramfs() == path);
        // an image built elsewhere (mkinitcpio -g /tmp/x.img) is not part of the boot chain
        if wanted.is_empty() {
            return Ok(Vec::new());
        }
    } else if wanted.is_empty() {
        return Err("no bootable kernel found; refusing to touch the signed images".into());
    }
    let mut changes = Vec::new();
    for k in signed_bare_kernels(sys, &kernels) {
        changes.push(format!(
            "replace the signed bare kernel vmlinuz-{k} with the unsigned copy"
        ));
        if apply {
            restore_kernel(sys, &k)?;
        }
    }
    if sys.read(MASK).as_deref() != Some(MASK_BODY) {
        changes.push("mask sbctl's mkinitcpio hook".into());
        if apply {
            mask(sys)?;
        }
    }
    if initramfs.is_some() && apply {
        for image in &wanted {
            take_initramfs(sys, image)?;
        }
    }
    changes.extend(sync_images(sys, &wanted, apply)?);
    let mut s = settings(sys);
    if initramfs.is_none() && !kernels.iter().any(|k| k.name == s.default) {
        s.default = kernels[0].name.clone();
        changes.push(format!("default kernel: {}", s.default));
        if apply {
            write_settings(sys, &s)?;
        }
    }
    let all = images(&kernels);
    let default = default_image(sys, &all).ok_or("no kernel image to boot by default")?;
    // the hook of one initramfs moves the default path only when it rebuilt the default image
    if (initramfs.is_none() || wanted.contains(&default))
        && sys.exists(&default.path())
        && !same_file(sys, &default.path(), DEFAULT_PATH)
    {
        changes.push(format!(
            "make {} the default boot file (EFI/BOOT/BOOTX64.EFI)",
            default.file()
        ));
        if apply {
            install_default(sys, &default)?;
        }
    }
    if initramfs.is_some() {
        return Ok(changes);
    }
    // a damaged or lost fallback is replaced by the current default image
    let lkg = format!("{ESP_DIR}/{LAST_GOOD}");
    if !signed(sys, &lkg) {
        changes.push(format!("restore the fallback {LAST_GOOD}"));
        if apply {
            replace(sys, &default.path(), &lkg)?;
        }
    }
    for path in signed_boot_managers(sys) {
        changes.push(format!("remove the signed boot manager {path}"));
        if apply {
            sys.remove(path)?;
        }
    }
    for file in leftovers(sys, &wanted) {
        changes.push(format!("remove {file}"));
        if apply {
            sys.remove(&format!("{ESP_DIR}/{file}"))?;
            let stem = file.trim_start_matches("samurai-").trim_end_matches(".efi");
            let stored = format!("{MANIFESTS}/initramfs-{stem}.img");
            for path in [manifest_path(&file), format!("{stored}.release"), stored] {
                if sys.exists(&path) {
                    sys.remove(&path)?;
                }
            }
        }
    }
    // a rollback to a root from before `setup` has the unit, but not enabled
    if sys
        .run("systemctl", &["is-enabled", BLESS])
        .is_some_and(|o| o.stdout.trim() == "disabled")
    {
        changes.push(format!("enable {BLESS}"));
        if apply {
            must(sys, "systemctl", &["enable", BLESS])?;
        }
    }
    // the firmware's menu is a convenience: the default boot file works without it
    if apply {
        match firmware_entries(sys, &all) {
            Ok(done) => changes.extend(done),
            Err(e) => eprintln!("warning: firmware boot entries not updated: {e}"),
        }
    }
    Ok(changes)
}

fn mask(sys: &dyn System) -> Result<(), String> {
    must(sys, "mkdir", &["-p", "/etc/initcpio/post"])?;
    if sys.read(MASK).is_some_and(|b| b != MASK_BODY) {
        must(
            sys,
            "mv",
            &["-f", "--", MASK, &format!("{MASK}.samurai-orig")],
        )?;
    }
    sys.write(MASK, MASK_BODY)?;
    must(sys, "chmod", &["755", MASK])
}

/// After a successful boot: keep a copy of the image that just booted as the fallback.
pub fn bless(sys: &dyn System) -> Result<String, String> {
    if !managed(sys) {
        return Ok("Secure Boot is not managed here".into());
    }
    need_root(sys)?;
    // 4 attribute bytes, then UTF-16: the path of the image the firmware started
    let booted: String = sys
        .read(BOOTED_IMAGE)
        .map(|v| v.chars().skip(4).filter(|c| *c != '\0').collect())
        .unwrap_or_default();
    let kernels = boot::bootable_kernels(sys);
    let all = images(&kernels);
    let file = booted.rsplit('\\').next().unwrap_or_default();
    let image = if booted.eq_ignore_ascii_case("\\EFI\\BOOT\\BOOTX64.EFI") {
        default_image(sys, &all).filter(|i| same_file(sys, &i.path(), DEFAULT_PATH))
    } else {
        all.into_iter()
            .find(|i| i.file().eq_ignore_ascii_case(file))
    };
    let Some(image) = image else {
        return Ok("the last good image is unchanged (booted something else)".into());
    };
    if stale(sys, &image).is_some() {
        return Ok(format!(
            "{} changed since it booted: keeping the old copy",
            image.file()
        ));
    }
    let lkg = format!("{ESP_DIR}/{LAST_GOOD}");
    if same_file(sys, &image.path(), &lkg) {
        return Ok(format!("{} is already the last good image", image.file()));
    }
    replace(sys, &image.path(), &lkg)?;
    Ok(format!("{} saved as the last good image", image.file()))
}

/// Everything that makes the chain on disk less than what "Secure Boot: on" promises.
pub fn verify(sys: &dyn System) -> Result<Vec<String>, String> {
    need_root(sys)?;
    let mut problems = Vec::new();
    if !sys.exists(DB_KEY) {
        problems.push("the signing key is missing".into());
    }
    let kernels = boot::bootable_kernels(sys);
    if kernels.is_empty() {
        problems.push("no bootable kernel found".into());
    }
    for image in images(&kernels) {
        if let Some(why) = stale(sys, &image) {
            problems.push(format!("{}: {why}", image.file()));
        }
    }
    let lkg = format!("{ESP_DIR}/{LAST_GOOD}");
    if !signed(sys, &lkg) {
        problems.push(format!("the fallback {LAST_GOOD} is missing or not signed"));
    }
    if let Some(default) = default_image(sys, &images(&kernels)) {
        if !signed(sys, DEFAULT_PATH) || !same_file(sys, &default.path(), DEFAULT_PATH) {
            problems.push(format!(
                "EFI/BOOT/BOOTX64.EFI is not the signed image {}",
                default.file()
            ));
        }
    }
    for path in signed_boot_managers(sys) {
        problems.push(format!(
            "{path} is a signed boot manager: it could add a foreign initramfs to a signed kernel"
        ));
    }
    for k in signed_bare_kernels(sys, &kernels) {
        problems.push(format!(
            "vmlinuz-{k} is signed by itself: it would boot with any initramfs"
        ));
    }
    if sys.read(MASK).as_deref() != Some(MASK_BODY) {
        problems.push("sbctl's mkinitcpio hook can sign bare kernels (not masked)".into());
    }
    // systemd-stub copies extension images found on the ESP to where these services merge them
    for unit in ["systemd-sysext.service", "systemd-confext.service"] {
        if sys
            .run("systemctl", &["is-enabled", unit])
            .is_some_and(|o| o.stdout.trim() == "enabled")
        {
            problems.push(format!(
                "{unit} is enabled: it can merge unverified images from the boot partition (sudo systemctl disable {unit})"
            ));
        }
    }
    if sbctl_signs_something_unsafe(sys) {
        problems.push(
            "sbctl is set to sign a bare kernel or a boot manager: sudo sbctl list-files, then sudo sbctl remove-file <path>"
                .into(),
        );
    }
    Ok(problems)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub cmdline: String,
    pub settings: Settings,
    pub preview: Vec<String>,
}

/// The command line and menu timeout of the boot loader in use now.
fn current_boot(sys: &dyn System) -> Result<(String, u32, Vec<String>), String> {
    if managed(sys) {
        let cmdline = sys.read(CMDLINE).filter(|c| !c.trim().is_empty());
        if let Some(cmdline) = cmdline {
            return Ok((cmdline.trim().into(), settings(sys).timeout, Vec::new()));
        }
        // a setup cut short before the command line was saved: Limine is still in charge
        if !sys.exists(boot::LIMINE_CONF) {
            return Err(format!("cannot read {CMDLINE}"));
        }
    }
    // read the menu itself: with a half-done setup, `settings::state` answers from the (missing)
    // signed command line
    let Some(conf) = sys.read(boot::LIMINE_CONF) else {
        return Err(format!(
            "only Limine installs can be set up ({} not found)",
            boot::LIMINE_CONF
        ));
    };
    let (timeout, params) = boot::settings::limine_settings(&conf);
    let cmdline = params
        .filter(|p| p.split_whitespace().any(|w| w.starts_with("root=")))
        .ok_or("no Samurai OS boot entry with a root= parameter to copy")?;
    let timeout = timeout.and_then(|t| t.parse().ok()).unwrap_or(3);
    Ok((cmdline, timeout, boot::foreign_entries(&conf)))
}

fn file_size(sys: &dyn System, path: &str) -> u64 {
    sys.run("stat", &["-c", "%s", path])
        .and_then(|o| o.stdout.trim().parse().ok())
        .unwrap_or(0)
}

fn enough_space(sys: &dyn System, wanted: &[Image]) -> Result<(), String> {
    let sizes: Vec<u64> = wanted
        .iter()
        .map(|i| {
            file_size(sys, &format!("/boot/vmlinuz-{}", i.kernel))
                + file_size(sys, &i.initramfs())
                + (1 << 20)
        })
        .collect();
    // every image, the default and last good copies, and one more while a file is being replaced
    let need = sizes.iter().sum::<u64>() + 3 * sizes.iter().max().copied().unwrap_or(0);
    let free = sys
        .run("df", &["-B1", "--output=avail", "/boot"])
        .and_then(|o| o.stdout.split_whitespace().last()?.parse::<u64>().ok())
        .ok_or("cannot read the free space on /boot")?;
    if free < need {
        return Err(format!(
            "not enough space on /boot: signed images need about {} MiB, {} MiB are free (remove a kernel)",
            need >> 20,
            free >> 20
        ));
    }
    Ok(())
}

/// Preconditions and preview of `setup`. Changes nothing.
pub fn plan(sys: &dyn System) -> Result<Plan, String> {
    need_root(sys)?;
    if !sys.exists("/sys/firmware/efi") {
        return Err("not booted with UEFI".into());
    }
    // before asking for firmware changes: this one cannot be fixed in the firmware
    if sys.exists(SHARED_ESP_MARKER) {
        return Err("the boot partition is shared with another system (chosen at install time): setup would replace its default boot file (EFI/BOOT/BOOTX64.EFI). Secure Boot needs a boot partition of its own.".into());
    }
    if efi_flag(sys, SETUPMODE_VAR) != Some(true) {
        return Err("the firmware is not in setup mode. In the firmware setup choose \"delete / reset Secure Boot keys\" (or \"setup mode\"), keep Secure Boot as it is, boot this system again and re-run. Windows with BitLocker asks for its recovery key after key changes: have it ready.".into());
    }
    if let Some(missing) = TOOLS.iter().find(|t| !sys.exists(t)) {
        return Err(format!(
            "{missing} is missing: sudo pacman -S sbctl sbsigntools systemd-ukify efibootmgr"
        ));
    }
    if sbctl_signs_something_unsafe(sys) {
        return Err("sbctl is set to sign a bare kernel or a boot manager, which would defeat verification: sudo sbctl list-files, sudo sbctl remove-file <path>, then re-run".into());
    }
    let kernels = boot::bootable_kernels(sys);
    if kernels.is_empty() {
        return Err("no bootable kernel found".into());
    }
    let (cmdline, timeout, foreign) = current_boot(sys)?;
    if !foreign.is_empty() {
        return Err(format!(
            "the Limine menu has entries Samurai did not write ({}): they cannot be carried into the signed menu. Remove them from {} first.",
            foreign.join(", "),
            boot::LIMINE_CONF
        ));
    }
    let wanted = images(&kernels);
    enough_space(sys, &wanted)?;
    let default = boot::default_kernel(sys)
        .filter(|d| kernels.iter().any(|k| &k.name == d))
        .unwrap_or_else(|| kernels[0].name.clone());
    let mut preview = vec![
        "Create this machine's own Secure Boot keys (root only, in /var/lib/sbctl).".to_string(),
        "Generate every initramfs again (mkinitcpio -P): nothing already on the boot partition is signed.".into(),
        format!(
            "Build and sign one image per kernel ({}) from the kernel, initramfs and this command line (check it: it comes from the boot partition): {cmdline}",
            wanted.iter().map(Image::file).collect::<Vec<_>>().join(", ")
        ),
        "Replace Limine: the firmware starts the signed images itself, with no boot menu in between. Other kernels are in the firmware boot menu; the Limine menu is kept aside.".into(),
        "Enrol the keys in the firmware, keeping Microsoft's (graphics and disk firmware need them).".into(),
        "Afterwards every kernel, initramfs and systemd update signs again automatically.".into(),
        "Then turn Secure Boot on in the firmware setup (some firmware does it by itself).".into(),
        "If the default image is refused the firmware starts \"Samurai OS (last good image)\"; otherwise turn Secure Boot off in the firmware setup.".into(),
    ];
    if !root_encrypted(sys) {
        preview.push("WARNING: the disk is not encrypted, so whoever holds it can read the signing key. Secure Boot then protects much less.".into());
    }
    Ok(Plan {
        cmdline,
        settings: Settings { default, timeout },
        preview,
    })
}

/// Keys, hooks, command line and every signed image: everything that adds files only.
fn prepare(sys: &dyn System, plan: &Plan) -> Result<(), String> {
    if !sys.exists(DB_KEY) {
        must(sys, "sbctl", &["create-keys"])?;
    }
    must(sys, "chmod", &["-R", "go-rwx", KEYS])?;
    mask(sys)?;
    must(sys, "mkdir", &["-p", "/etc/kernel", "/etc/samurai"])?;
    if let Some(old) = sys.read(CMDLINE) {
        if old.trim() != plan.cmdline {
            sys.write(&format!("{CMDLINE}.bak"), &old)?;
        }
    }
    sys.write(CMDLINE, &format!("{}\n", plan.cmdline))?;
    let kernels = boot::bootable_kernels(sys);
    for k in signed_bare_kernels(sys, &kernels) {
        restore_kernel(sys, &k)?;
    }
    // the post hook takes each initramfs as it is written and signs its image
    must(sys, "mkinitcpio", &["-P"])?;
    let wanted = images(&kernels);
    sync_images(sys, &wanted, true)?;
    let default = wanted
        .iter()
        .find(|i| i.kernel == plan.settings.default && !i.fallback)
        .ok_or("the default kernel has no image")?;
    replace(sys, &default.path(), &format!("{ESP_DIR}/{LAST_GOOD}"))
}

/// Move a file out of the boot loader's sight, keeping it for `remove`.
fn set_aside(sys: &dyn System, path: &str) -> Result<(), String> {
    if sys.exists(path) {
        must(sys, "mv", &["-f", "--", path, &format!("{path}{ASIDE}")])?;
    }
    Ok(())
}

/// `(disk, partition number)` of the mounted ESP.
fn esp_partition(sys: &dyn System) -> Option<(String, String)> {
    let out = |prog: &str, args: &[&str]| {
        sys.run(prog, args)
            .filter(|o| o.code == 0)
            .map(|o| o.stdout.trim().to_string())
            .filter(|s| !s.is_empty())
    };
    let source = out("findmnt", &["-no", "SOURCE", "/boot"])?;
    let name = source.rsplit('/').next()?;
    let number = sys.read(&format!("/sys/class/block/{name}/partition"))?;
    let disk = out("lsblk", &["-dno", "PKNAME", &source])?;
    Some((format!("/dev/{disk}"), number.trim().to_string()))
}

/// `(number, label)` of every firmware boot entry.
fn boot_entries(listing: &str) -> Vec<(String, String)> {
    listing
        .lines()
        .filter_map(|l| {
            let (head, rest) = l.strip_prefix("Boot")?.split_once(' ')?;
            let number = head.trim_end_matches('*');
            let label = rest.split('\t').next()?.trim();
            (number.len() == 4 && number.chars().all(|c| c.is_ascii_hexdigit()))
                .then(|| (number.to_string(), label.to_string()))
        })
        .collect()
}

fn boot_order(listing: &str) -> Vec<String> {
    listing
        .lines()
        .find_map(|l| l.strip_prefix("BootOrder: "))
        .map(|o| o.trim().split(',').map(str::to_string).collect())
        .unwrap_or_default()
}

fn ours(label: &str) -> bool {
    label == ENTRY || label.starts_with("Samurai OS (")
}

/// The order after creating entries. The first time ours go in front; later additions follow the
/// ones already there, so a user who put another system first keeps it first.
fn new_order(current: &[String], wanted: &[String], first_time: bool) -> Vec<String> {
    let missing = wanted.iter().filter(|n| !current.contains(n)).cloned();
    if first_time {
        let rest = current.iter().filter(|n| !wanted.contains(n)).cloned();
        return wanted.iter().cloned().chain(rest).collect();
    }
    let at = current
        .iter()
        .rposition(|n| wanted.contains(n))
        .map_or(0, |i| i + 1);
    let mut order = current.to_vec();
    order.splice(at..at, missing);
    order
}

fn efi_listing(sys: &dyn System) -> Result<String, String> {
    sys.run("efibootmgr", &[])
        .filter(|o| o.code == 0)
        .map(|o| o.stdout)
        .ok_or("efibootmgr cannot read the firmware boot entries".into())
}

fn delete_entry(sys: &dyn System, number: &str) -> Result<(), String> {
    must(sys, "efibootmgr", &["-q", "-b", number, "-B"])
}

fn delete_firmware_entries(sys: &dyn System) {
    let Ok(listing) = efi_listing(sys) else {
        return;
    };
    for (number, label) in boot_entries(&listing) {
        if ours(&label) {
            let _ = delete_entry(sys, &number);
        }
    }
}

/// `(label, loader path)`: the default boot file, the fallback, then one per image.
fn wanted_entries(images: &[Image]) -> Vec<(String, String)> {
    let mut entries = vec![
        (ENTRY.to_string(), "\\EFI\\BOOT\\BOOTX64.EFI".to_string()),
        (
            ENTRY_LAST_GOOD.to_string(),
            format!("\\EFI\\Linux\\{LAST_GOOD}"),
        ),
    ];
    entries.extend(
        images
            .iter()
            .map(|i| (i.title(), format!("\\EFI\\Linux\\{}", i.file()))),
    );
    entries
}

/// Keep the firmware's boot menu in step with the images. Returns what changed.
fn firmware_entries(sys: &dyn System, images: &[Image]) -> Result<Vec<String>, String> {
    let wanted = wanted_entries(images);
    let listing = efi_listing(sys)?;
    let present = boot_entries(&listing);
    let mut done = Vec::new();
    for (number, label) in &present {
        if ours(label) && !wanted.iter().any(|(l, _)| l == label) {
            delete_entry(sys, number)?;
            done.push(format!("remove the firmware boot entry {label}"));
        }
    }
    let missing: Vec<&(String, String)> = wanted
        .iter()
        .filter(|(l, _)| !present.iter().any(|(_, p)| p == l))
        .collect();
    if missing.is_empty() {
        return Ok(done);
    }
    let (disk, part) = esp_partition(sys).ok_or("cannot find the ESP partition")?;
    for (label, loader) in &missing {
        must(
            sys,
            "efibootmgr",
            &[
                "-q",
                "--create-only",
                "--disk",
                &disk,
                "--part",
                &part,
                "--label",
                label,
                "--loader",
                loader,
            ],
        )?;
        done.push(format!("add the firmware boot entry {label}"));
    }
    let listing = efi_listing(sys)?;
    let present = boot_entries(&listing);
    let numbers: Vec<String> = wanted
        .iter()
        .filter_map(|(l, _)| present.iter().find(|(_, p)| p == l).map(|(n, _)| n.clone()))
        .collect();
    let first_time = missing.iter().any(|(l, _)| l == ENTRY);
    let order = new_order(&boot_order(&listing), &numbers, first_time).join(",");
    if !order.is_empty() {
        must(sys, "efibootmgr", &["-q", "-o", &order])?;
    }
    Ok(done)
}

const KEY_VARS: [&str; 4] = [
    "/sys/firmware/efi/efivars/PK-8be4df61-93ca-11d2-aa0d-00e098032b8c",
    "/sys/firmware/efi/efivars/KEK-8be4df61-93ca-11d2-aa0d-00e098032b8c",
    "/sys/firmware/efi/efivars/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f",
    "/sys/firmware/efi/efivars/dbx-d719b2cb-3d3a-4596-a3bc-dad00e67656f",
];

/// An enrolment cut short leaves some key variables written, and efivarfs marks them immutable:
/// sbctl then refuses to write them again. Only for setup mode, which accepts new values.
fn unlock_key_vars(sys: &dyn System) -> Result<(), String> {
    for var in KEY_VARS {
        if sys.exists(var) {
            must(sys, "chattr", &["-i", var])?;
        }
    }
    Ok(())
}

/// Apply a [`plan`]. Until the last step the firmware is still in setup mode, so an interruption
/// leaves a bootable machine and `setup` can simply be run again.
pub fn setup(sys: &dyn System, plan: &Plan) -> Result<Vec<String>, String> {
    let again = managed(sys);
    must(sys, "mkdir", &["-p", "/etc/samurai"])?;
    write_settings(sys, &plan.settings)?;
    if let Err(e) = prepare(sys, plan) {
        if !again {
            // nothing the firmware starts has changed: hand the menu back to the old tooling
            let _ = sys.remove(STATE);
            let _ = sys.remove(MASK);
        }
        return Err(format!("{e}; the boot loader is unchanged"));
    }
    let all = images(&boot::bootable_kernels(sys));
    let default = default_image(sys, &all).ok_or("no kernel image to boot by default")?;
    install_default(sys, &default)?;
    let problems = verify(sys)?;
    if !problems.is_empty() {
        return Err(format!(
            "the signed boot chain does not verify, keys not enrolled: {}",
            problems.join("; ")
        ));
    }
    set_aside(sys, boot::LIMINE_CONF)?;
    set_aside(sys, LIMINE_ESP_COPY)?;
    must(sys, "sync", &[])?;
    unlock_key_vars(sys)?;
    must(sys, "sbctl", &["enroll-keys", "--microsoft"])?;
    if efi_flag(sys, SETUPMODE_VAR) == Some(true) {
        return Err("the firmware is still in setup mode after enrolling the keys".into());
    }
    let mut notes = vec!["keys enrolled (with Microsoft's) and boot chain signed".to_string()];
    if let Err(e) = firmware_entries(sys, &all) {
        notes.push(format!(
            "no firmware boot entries added ({e}); the standard path EFI/BOOT/BOOTX64.EFI is signed and boots"
        ));
    }
    if sys
        .run("systemctl", &["enable", BLESS])
        .is_none_or(|o| o.code != 0)
    {
        notes.push(format!("could not enable {BLESS}"));
    }
    notes.push(
        "reboot into the firmware setup and turn Secure Boot on: systemctl reboot --firmware-setup"
            .into(),
    );
    Ok(notes)
}

/// Go back to the unsigned Limine boot. Only while the firmware does not enforce Secure Boot.
pub fn remove(sys: &dyn System, apply: bool) -> Result<Vec<String>, String> {
    need_root(sys)?;
    if !managed(sys) {
        return Err("Secure Boot is not managed here: nothing to remove".into());
    }
    if efi_flag(sys, SECUREBOOT_VAR) != Some(false) {
        return Err("turn Secure Boot off in the firmware setup first: the unsigned boot loader would not start".into());
    }
    let aside = format!("{}{ASIDE}", boot::LIMINE_CONF);
    let limine = sys
        .read(&aside)
        .ok_or(format!("the saved Limine menu {aside} is missing"))?;
    if !sys.exists(LIMINE_BINARY) {
        return Err("the limine package is missing: sudo pacman -S limine".into());
    }
    let cmdline = sys.read(CMDLINE).ok_or(format!("cannot read {CMDLINE}"))?;
    let steps = vec![
        "restore the Limine menu and boot loader".to_string(),
        "stop signing boot files and delete the signed images (the keys stay in /var/lib/sbctl)"
            .to_string(),
    ];
    if !apply {
        return Ok(steps);
    }
    let conf = boot::limine_with_cmdline(&limine, cmdline.trim());
    sys.write(boot::LIMINE_CONF, &conf)?;
    replace(sys, LIMINE_BINARY, "/boot/EFI/BOOT/BOOTX64.EFI")?;
    sys.remove(STATE)?;
    sys.remove(&aside)?;
    boot::sync(sys, true)?;
    if sys.read(MASK).as_deref() == Some(MASK_BODY) {
        sys.remove(MASK)?;
    }
    delete_firmware_entries(sys);
    for f in sys.list_dir(ESP_DIR) {
        if f.starts_with("samurai-") {
            sys.remove(&format!("{ESP_DIR}/{f}"))?;
        }
    }
    must(
        sys,
        "rm",
        &["-rf", "--", MANIFESTS, &format!("{LIMINE_ESP_COPY}{ASIDE}")],
    )?;
    must(sys, "sync", &[])?;
    Ok(steps)
}

/// `samurai boot set` while managed: the settings live in the signed images and `loader.conf`.
pub fn set(sys: &dyn System, change: &Change) -> Result<String, String> {
    need_root(sys)?;
    match change {
        Change::Timeout(t) => {
            must(sys, "efibootmgr", &["-q", "-t", &t.to_string()])?;
            let mut s = settings(sys);
            s.timeout = *t;
            write_settings(sys, &s)?;
            Ok("firmware boot menu timeout updated (some firmware ignores it)".into())
        }
        Change::Add(_) | Change::Remove(_) => {
            let old = sys.read(CMDLINE).ok_or(format!("cannot read {CMDLINE}"))?;
            let new = boot::settings::edit_cmdline(old.trim(), change);
            if new == old.trim() {
                return Ok("nothing to change".into());
            }
            sys.write(&format!("{CMDLINE}.bak"), &old)?;
            sys.write(CMDLINE, &format!("{new}\n"))?;
            sync(sys, None, true)?;
            Ok("kernel parameters updated and the images signed again (previous command line in /etc/kernel/cmdline.bak); applies at the next boot".into())
        }
    }
}

pub fn set_default(sys: &dyn System, kernel: &str) -> Result<String, String> {
    need_root(sys)?;
    let mut s = settings(sys);
    s.default = kernel.to_string();
    write_settings(sys, &s)?;
    sync(sys, None, true)?;
    Ok(format!("{kernel} is now the default (signed boot)"))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Report {
    pub uefi: bool,
    pub enabled: Option<bool>,
    pub setup_mode: Option<bool>,
    pub managed: bool,
    /// `None` when the chain could not be checked (not root) or is not managed.
    pub problems: Option<Vec<String>>,
}

pub fn report(sys: &dyn System) -> Report {
    let managed = managed(sys);
    let problems = (managed && is_root(sys)).then(|| verify(sys).unwrap_or_else(|e| vec![e]));
    Report {
        uefi: sys.exists("/sys/firmware/efi"),
        enabled: efi_flag(sys, SECUREBOOT_VAR),
        setup_mode: efi_flag(sys, SETUPMODE_VAR),
        managed,
        problems,
    }
}

impl Report {
    pub fn summary(&self) -> &'static str {
        let verified = self.problems.as_ref().map(Vec::is_empty);
        match (self.uefi, self.managed, self.enabled, verified) {
            (false, ..) => "not booted with UEFI",
            (_, true, _, Some(false)) => "the signed boot chain has problems",
            (_, true, Some(true), Some(true)) => {
                "on: the firmware verifies the kernel images it starts"
            }
            (_, true, Some(true), None) => "on; checking the signed images needs root",
            (_, true, ..) => "set up, but Secure Boot is off in the firmware",
            (_, false, Some(true), _) => {
                "on, but not set up by Samurai: it cannot tell whether the kernel is verified"
            }
            (_, false, ..) if self.setup_mode == Some(true) => {
                "off; the firmware is in setup mode, ready for setup"
            }
            _ => "off",
        }
    }

    pub fn failed(&self) -> bool {
        self.problems.as_ref().is_some_and(|p| !p.is_empty())
    }

    pub fn render_text(&self) -> String {
        let flag = |v: Option<bool>| v.map_or("unknown", |b| if b { "yes" } else { "no" });
        let mut out = format!(
            "Secure Boot: {}\n  enforced by the firmware: {}\n  firmware in setup mode:   {}\n  managed by samurai:       {}\n",
            self.summary(),
            flag(self.enabled),
            flag(self.setup_mode),
            flag(Some(self.managed))
        );
        for p in self.problems.iter().flatten() {
            out.push_str(&format!("  problem: {p}\n"));
        }
        if self.failed() {
            out.push_str("  repair: sudo samurai security secureboot sync\n");
        }
        out
    }

    pub fn render_json(&self) -> String {
        let flag = |v: Option<bool>| v.map_or("null".to_string(), |b| b.to_string());
        let problems = self.problems.as_ref().map_or("null".to_string(), |p| {
            let list: Vec<String> = p
                .iter()
                .map(|p| format!("\"{}\"", json_escape(p)))
                .collect();
            format!("[{}]", list.join(","))
        });
        format!(
            "{{\"schema\":1,\"uefi\":{},\"enabled\":{},\"setup_mode\":{},\"managed\":{},\"summary\":\"{}\",\"problems\":{problems}}}\n",
            self.uefi,
            flag(self.enabled),
            flag(self.setup_mode),
            self.managed,
            json_escape(self.summary())
        )
    }
}

#[cfg(test)]
mod tests;
