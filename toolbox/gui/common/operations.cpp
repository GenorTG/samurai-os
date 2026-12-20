#include "operations.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <string_view>

namespace samurai::ops {
namespace {

using Args = std::vector<std::string>;
using Validator = bool (*)(const std::string &);

constexpr std::size_t kMaxApps = 32;

bool lower(char c) { return c >= 'a' && c <= 'z'; }
bool digit(char c) { return c >= '0' && c <= '9'; }
bool alnum(char c) { return lower(c) || digit(c) || (c >= 'A' && c <= 'Z'); }

/// `word(-word)*` of lower-case letters.
bool dashed_words(std::string_view s)
{
    if (s.empty() || s.front() == '-' || s.back() == '-') {
        return false;
    }
    for (std::size_t i = 0; i < s.size(); ++i) {
        if (!(lower(s[i]) || (s[i] == '-' && s[i - 1] != '-'))) {
            return false;
        }
    }
    return true;
}

bool check_id(const std::string &s)
{
    const auto dot = s.find('.');
    if (s.size() > 64 || dot == std::string::npos) {
        return false;
    }
    const std::string_view v{s};
    return dashed_words(v.substr(0, dot)) && dashed_words(v.substr(dot + 1));
}

/// `/etc/.../x.pacnew|.pacsave`, no `..`; the CLI checks it again.
bool pacnew_path(const std::string &s)
{
    const auto ends = [&](std::string_view e) {
        return s.size() > e.size() && s.compare(s.size() - e.size(), e.size(), e) == 0;
    };
    return s.size() <= 300 && s.rfind("/etc/", 0) == 0 && (ends(".pacnew") || ends(".pacsave"))
        && s.find("..") == std::string::npos
        && std::all_of(s.begin(), s.end(), [](char c) { return c >= 0x20 && c != 0x7f; });
}

/// Catalog app id or `@bundle`. The catalog itself is the allowlist; this keeps options out.
bool app_id(const std::string &s)
{
    std::string_view v{s};
    if (!v.empty() && v.front() == '@') {
        v.remove_prefix(1);
    }
    return !v.empty() && v.size() <= 64 && alnum(v.front())
        && std::all_of(v.begin(), v.end(), [](char c) { return alnum(c) || c == '-'; });
}

/// Kernel package name; `samurai kernel` accepts only its own catalog.
bool kernel_name(const std::string &s)
{
    return s.size() <= 40 && (s == "linux" || (s.rfind("linux-", 0) == 0 && dashed_words(s)));
}

bool timeout_seconds(const std::string &s)
{
    if (s.empty() || s.size() > 2 || !std::all_of(s.begin(), s.end(), digit)) {
        return false;
    }
    return std::stoi(s) <= 60;
}

bool parameter_text(const std::string &s)
{
    constexpr std::string_view extra = "._-=,:/+@";
    return !s.empty() && s.size() <= 200 && s.front() != '-' && s.front() != '='
        && std::all_of(s.begin(), s.end(), [&](char c) {
               return alnum(c) || extra.find(c) != std::string_view::npos;
           });
}

/// Parameters that run code or hand out a shell at boot. `samurai boot set` leaves them to a
/// root shell's user; a GUI button must not add them. The kernel and systemd treat `-` and `_`
/// alike, so names are compared with `-` folded to `_`.
bool added_parameter(const std::string &s)
{
    if (!parameter_text(s)) {
        return false;
    }
    std::string key = s.substr(0, s.find('='));
    std::replace(key.begin(), key.end(), '-', '_');
    constexpr std::array<std::string_view, 3> harmless{"systemd.show_status", "systemd.log_level",
                                                       "rd.udev.log_level"};
    if (std::find(harmless.begin(), harmless.end(), key) != harmless.end()) {
        return true;
    }
    if (key.rfind("systemd.", 0) == 0 || key.rfind("rd.", 0) == 0) {
        return false;
    }
    constexpr std::array<std::string_view, 12> boot_modes{
        "init", "rdinit", "single", "emergency", "rescue", "s", "S", "1", "2", "3", "4", "5"};
    return std::find(boot_modes.begin(), boot_modes.end(), key) == boot_modes.end();
}

/// One line of printable text; UTF-8 bytes pass, control characters do not.
bool snapshot_label(const std::string &s)
{
    return !s.empty() && s.size() <= 100 && s.front() != '-'
        && std::all_of(s.begin(), s.end(), [](char c) {
               const auto u = static_cast<unsigned char>(c);
               return u >= 0x20 && u != 0x7f;
           });
}

bool snapshot_id(const std::string &s)
{
    return !s.empty() && s.size() <= 9 && s.front() != '0'
        && std::all_of(s.begin(), s.end(), digit);
}

bool clean_target(const std::string &s)
{
    // only the targets that need root; user caches are cleaned without privileges
    return s == "pkgcache" || s == "journal" || s == "coredumps" || s == "orphans";
}

/// A browser's desktop file name: `firefox.desktop`, `org.mozilla.firefox.desktop`.
bool browser_file(const std::string &s)
{
    const std::string ext = ".desktop";
    return s.size() > ext.size() && s.size() <= 128 && s.compare(s.size() - ext.size(), ext.size(), ext) == 0
        && s[0] != '.' && s[0] != '-'
        && std::all_of(s.begin(), s.end(), [](char c) {
               return digit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '-' || c == '_';
           });
}

/// `0000:01:00.0`-style PCI address (spec 07 gpu-unlock): hex digits, colons and one dot only.
bool pci_address(const std::string &s)
{
    return s.size() >= 7 && s.size() <= 16
        && std::all_of(s.begin(), s.end(), [](char c) {
               return digit(c) || (c >= 'a' && c <= 'f') || c == ':' || c == '.';
           });
}

/// Absolute path of plain characters, no `..`, ending in `suffix`: root reads it (migration USB).
bool plain_path(const std::string &s, std::string_view suffix)
{
    constexpr std::string_view extra = "._-+@/";
    return s.size() > suffix.size() && s.size() <= 255 && s.front() == '/'
        && s.find("..") == std::string::npos && s.find("//") == std::string::npos
        && s.compare(s.size() - suffix.size(), suffix.size(), suffix) == 0
        && std::all_of(s.begin(), s.end(), [&](char c) {
               return alnum(c) || extra.find(c) != std::string_view::npos;
           });
}

bool iso_path(const std::string &s) { return plain_path(s, ".iso"); }
bool answers_path(const std::string &s) { return plain_path(s, ".toml"); }

/// A whole disk node (`/dev/sdb`, `/dev/nvme1n1`); `samurai migrate prep usb` itself refuses
/// anything not removable/USB, mounted or too small, and the GUI never passes --force-fixed-disk.
bool disk_node(const std::string &s)
{
    constexpr std::string_view dev = "/dev/";
    return s.size() > dev.size() && s.size() <= 24 && s.rfind(dev, 0) == 0
        && std::all_of(s.begin() + dev.size(), s.end(),
                       [](char c) { return lower(c) || digit(c); });
}

/// `200M`, `1G`: digits without a leading zero and one unit, 16 MiB to 64 GiB (`journalctl --vacuum-size`).
bool journal_size(const std::string &s)
{
    if (s.size() < 2 || s.size() > 6) {
        return false;
    }
    const char unit = s.back();
    const std::string digits = s.substr(0, s.size() - 1);
    if ((unit != 'M' && unit != 'G') || digits.front() == '0'
        || !std::all_of(digits.begin(), digits.end(), digit)) {
        return false;
    }
    const long n = std::stol(digits) * (unit == 'G' ? 1024 : 1);
    return n >= 16 && n <= 64 * 1024;
}

/// `name.service|timer|socket`: the CLI also refuses units the session depends on.
bool unit_name(const std::string &s)
{
    constexpr std::string_view extra = "-_.@:\\";
    const auto ends = [&](std::string_view e) {
        return s.size() > e.size() && s.compare(s.size() - e.size(), e.size(), e) == 0;
    };
    return !s.empty() && s.size() <= 120 && s.front() != '-' && s.front() != '.'
        && (ends(".service") || ends(".timer") || ends(".socket"))
        && std::all_of(s.begin(), s.end(), [&](char c) {
               return alnum(c) || extra.find(c) != std::string_view::npos;
           });
}

/// A kernel-provided choice such as a CPU governor or I/O scheduler: the CLI checks it against
/// the list the kernel offers for this machine.
bool choice_word(const std::string &s)
{
    return !s.empty() && s.size() <= 30 && s.front() != '-'
        && std::all_of(s.begin(), s.end(), [](char c) { return alnum(c) || c == '-' || c == '_'; });
}

bool number_in(const std::string &s, long lo, long hi)
{
    if (s.empty() || s.size() > 7 || !std::all_of(s.begin(), s.end(), digit)
        || (s.size() > 1 && s.front() == '0')) {
        return false;
    }
    const long n = std::stol(s);
    return n >= lo && n <= hi;
}

bool swappiness_value(const std::string &s) { return number_in(s, 0, 200); }
bool zram_mib(const std::string &s) { return number_in(s, 256, 131072); }

bool thp_mode(const std::string &s) { return s == "always" || s == "madvise" || s == "never"; }

/// A whole-disk name for the I/O scheduler: sda, vdb, nvme0n1, mmcblk0 (never a partition or path).
bool block_disk(const std::string &s)
{
    const auto letters = [](std::string_view t) {
        return !t.empty() && t.size() <= 3 && std::all_of(t.begin(), t.end(), lower);
    };
    const auto digits = [](std::string_view t) {
        return !t.empty() && t.size() <= 3 && std::all_of(t.begin(), t.end(), digit);
    };
    const std::string_view v{s};
    for (const std::string_view p : {"sd", "vd", "xvd", "hd"}) {
        if (v.rfind(p, 0) == 0) {
            return letters(v.substr(p.size()));
        }
    }
    if (v.rfind("nvme", 0) == 0) {
        const auto rest = v.substr(4);
        const auto n = rest.find('n');
        return n != std::string_view::npos && digits(rest.substr(0, n)) && digits(rest.substr(n + 1));
    }
    return v.rfind("mmcblk", 0) == 0 && digits(v.substr(6));
}

/// A firewall preset name or `port/proto` (`8080/tcp`, `1714-1764/udp`); the CLI resolves presets
/// against its own list and parses ports strictly.
bool firewall_target(const std::string &s)
{
    if (s.empty() || s.size() > 40 || s.front() == '-') {
        return false;
    }
    const auto slash = s.find('/');
    if (slash == std::string::npos) {
        return std::all_of(s.begin(), s.end(), [](char c) { return lower(c) || digit(c) || c == '-'; });
    }
    const std::string proto = s.substr(slash + 1);
    const std::string ports = s.substr(0, slash);
    return (proto == "tcp" || proto == "udp") && !ports.empty()
        && std::all_of(ports.begin(), ports.end(), [](char c) { return digit(c) || c == '-'; });
}

enum class Arity { None, One, Many, Fields };

/// Arity::Fields: exactly one value per field, each written as `flag value` (just the value when
/// the flag is empty: a positional argument).
struct Field {
    std::string_view flag;
    Validator valid;
};

struct Operation {
    std::string_view verb;
    Arity arity;
    Validator valid;
    std::vector<std::string_view> before;  // fixed arguments before the user values
    std::vector<std::string_view> after;   // fixed arguments after them
    std::vector<Field> fields = {};
};

const std::vector<Operation> &table()
{
    static const std::vector<Operation> t{
        // read-only
        {"health-read", Arity::None, nullptr, {"health", "--json"}, {}},
        {"kernel-list", Arity::None, nullptr, {"kernel", "list", "--json"}, {}},
        {"boot-get", Arity::None, nullptr, {"boot", "get", "--json"}, {}},
        {"snap-list", Arity::None, nullptr, {"snap", "list", "--json"}, {}},
        {"migrate-scan", Arity::None, nullptr, {"migrate", "scan", "--json"}, {}},
        {"gpu-unlock-status", Arity::None, nullptr,
         {"hw", "gpu-unlock", "status", "--json"}, {}},
        {"secureboot-status", Arity::None, nullptr,
         {"security", "secureboot", "status", "--json"}, {}},
        {"secureboot-plan", Arity::None, nullptr,
         {"security", "secureboot", "setup", "--dry-run"}, {}},
        {"diag-bundle", Arity::None, nullptr, {"diag", "bundle", "--out", "-"}, {}},
        {"passkeys-status", Arity::None, nullptr, {"passkeys", "status", "--json"}, {}},
        // the browser for new accounts; the account's own choice needs no root (CLI)
        {"browser-system", Arity::One, browser_file, {"browser", "default"}, {"--system"}},
        // passkeys in the TPM for the account that asked (PKEXEC_UID)
        {"passkeys-setup", Arity::None, nullptr, {"passkeys", "setup", "--yes"}, {}},
        {"passkeys-off", Arity::None, nullptr, {"passkeys", "off", "--yes"}, {}},
        // health
        {"health-fix", Arity::One, check_id, {"health", "--fix", "--yes", "--id"}, {}},
        // .pacnew files: one file at a time, checked again by the CLI
        {"pacnew-keep", Arity::One, pacnew_path, {"pacnew", "keep"}, {}},
        {"pacnew-take", Arity::One, pacnew_path, {"pacnew", "take"}, {}},
        {"pacnew-auto", Arity::None, nullptr, {"pacnew", "auto"}, {}},
        {"health-fix-safe", Arity::None, nullptr, {"health", "--fix"}, {}},
        // updates and apps (`--` ends option parsing; vendor scripts never run from here)
        {"update", Arity::None, nullptr, {"update", "--json", "--noconfirm"}, {}},
        {"channel-beta", Arity::None, nullptr, {"channel", "beta"}, {}},
        {"channel-stable", Arity::None, nullptr, {"channel", "stable"}, {}},
        {"update-ack-news", Arity::None, nullptr,
         {"update", "--json", "--noconfirm", "--ack-news"}, {}},
        {"apps-install", Arity::Many, app_id,
         {"apps", "install", "--yes", "--no-user-scripts", "--"}, {}},
        {"apps-install-upgrade", Arity::Many, app_id,
         {"apps", "install", "--yes", "--no-user-scripts", "--with-upgrade", "--"}, {}},
        {"apps-remove", Arity::Many, app_id, {"apps", "remove", "--yes", "--"}, {}},
        {"apps-repair", Arity::Many, app_id, {"apps", "repair", "--yes", "--"}, {}},
        {"apps-reinstall", Arity::Many, app_id, {"apps", "repair", "--yes", "--force", "--"}, {}},
        // cleanup
        {"clean", Arity::Many, clean_target, {"clean"}, {"--yes"}},
        // kernels and boot
        {"kernel-install", Arity::One, kernel_name, {"kernel", "install"}, {}},
        {"kernel-install-anyway", Arity::One, kernel_name, {"kernel", "install"}, {"--yes"}},
        {"kernel-remove", Arity::One, kernel_name, {"kernel", "remove"}, {}},
        {"kernel-default", Arity::One, kernel_name, {"kernel", "default"}, {}},
        {"boot-timeout", Arity::One, timeout_seconds, {"boot", "set", "timeout"}, {}},
        {"boot-param-add", Arity::One, added_parameter, {"boot", "set", "param", "add"}, {}},
        {"boot-param-remove", Arity::One, parameter_text,
         {"boot", "set", "param", "remove"}, {}},
        // Secure Boot: no values from the GUI at all
        {"secureboot-setup", Arity::None, nullptr,
         {"security", "secureboot", "setup", "--yes"}, {}},
        {"secureboot-sync", Arity::None, nullptr, {"security", "secureboot", "sync"}, {}},
        // snapshots
        {"snap-create", Arity::One, snapshot_label, {"snap", "create"}, {}},
        {"snap-delete", Arity::One, snapshot_id, {"snap", "delete"}, {}},
        // repairs
        {"fix-lock", Arity::None, nullptr, {"fix", "lock"}, {}},
        // migration prep: write the stick (the CLI refuses fixed, mounted or small disks)
        {"migrate-usb", Arity::Fields, nullptr, {"migrate", "prep", "usb", "--yes"}, {},
         {{"--iso", iso_path}, {"--answers", answers_path}, {"--target", disk_node}}},
        // routine maintenance (spec 04): fixed commands, one size value at most
        {"maintain-status", Arity::None, nullptr, {"maintain", "status", "--json"}, {}},
        {"maintain-verify", Arity::None, nullptr, {"maintain", "verify", "--json"}, {}},
        {"maintain-scrub-status", Arity::None, nullptr, {"maintain", "scrub", "status"}, {}},
        {"maintain-balance-status", Arity::None, nullptr, {"maintain", "balance", "status"}, {}},
        {"maintain-trim", Arity::None, nullptr, {"maintain", "trim"}, {}},
        {"maintain-scrub-start", Arity::None, nullptr, {"maintain", "scrub", "start"}, {}},
        {"maintain-balance-start", Arity::None, nullptr, {"maintain", "balance", "start"}, {}},
        {"maintain-initramfs", Arity::None, nullptr, {"maintain", "initramfs"}, {}},
        {"maintain-bootloader", Arity::None, nullptr, {"maintain", "bootloader"}, {}},
        {"maintain-microcode", Arity::None, nullptr, {"maintain", "microcode"}, {}},
        {"maintain-journal", Arity::One, journal_size, {"maintain", "journal"}, {}},
        // systemd units: system scope only (user units run as the user, without the helper)
        {"services-list", Arity::None, nullptr, {"services", "list", "--json"}, {}},
        {"services-blame", Arity::None, nullptr, {"services", "blame", "--json", "--top", "40"}, {}},
        {"service-start", Arity::One, unit_name, {"services", "start"}, {}},
        {"service-stop", Arity::One, unit_name, {"services", "stop"}, {}},
        {"service-restart", Arity::One, unit_name, {"services", "restart"}, {}},
        {"service-enable", Arity::One, unit_name, {"services", "enable"}, {}},
        {"service-disable", Arity::One, unit_name, {"services", "disable"}, {}},
        {"service-reset-failed", Arity::None, nullptr, {"services", "reset-failed"}, {}},
        {"service-reset-failed-unit", Arity::One, unit_name, {"services", "reset-failed"}, {}},
        // performance and power: values are checked again against what the kernel offers
        {"perf-status", Arity::None, nullptr, {"perf", "status", "--json"}, {}},
        {"perf-gpu", Arity::None, nullptr, {"perf", "gpu", "--json"}, {}},
        {"perf-governor", Arity::One, choice_word, {"perf", "governor"}, {}},
        {"perf-swappiness", Arity::One, swappiness_value, {"perf", "swappiness"}, {}},
        {"perf-thp", Arity::One, thp_mode, {"perf", "thp"}, {}},
        {"perf-scheduler", Arity::Fields, nullptr, {"perf", "scheduler"}, {},
         {{"", block_disk}, {"", choice_word}}},
        {"perf-zram-on", Arity::None, nullptr, {"perf", "zram", "on"}, {}},
        {"perf-zram-on-size", Arity::One, zram_mib, {"perf", "zram", "on", "--size"}, {}},
        {"perf-zram-off", Arity::None, nullptr, {"perf", "zram", "off"}, {}},
        // firewall: presets and ports only; the CLI parses them again
        {"net-listening", Arity::None, nullptr, {"firewall", "listening", "--json"}, {}},
        {"firewall-status", Arity::None, nullptr, {"firewall", "status", "--json"}, {}},
        {"firewall-presets", Arity::None, nullptr, {"firewall", "presets", "--json"}, {}},
        {"firewall-open", Arity::One, firewall_target, {"firewall", "open"}, {"--yes"}},
        {"firewall-close", Arity::One, firewall_target, {"firewall", "close"}, {"--yes"}},
        {"firewall-enable", Arity::None, nullptr, {"firewall", "enable", "--yes"}, {}},
        {"firewall-disable", Arity::None, nullptr, {"firewall", "disable", "--yes"}, {}},
        // Tailscale: reads that name other users' processes, and the operator right. No values;
        // serve itself runs as the user, never as root.
        {"tailscale-listening", Arity::None, nullptr, {"tailscale", "listening", "--json"}, {}},
        {"tailscale-operator", Arity::None, nullptr, {"tailscale", "operator", "set"}, {}},
        {"fix-keyring", Arity::None, nullptr, {"fix", "keyring"}, {}},
        {"fix-keyring-reset", Arity::None, nullptr, {"fix", "keyring", "--reset", "--yes"}, {}},
        {"fix-dkms", Arity::None, nullptr, {"fix", "dkms"}, {}},
        {"mirrors-refresh", Arity::None, nullptr, {"mirrors", "refresh"}, {}},
        // hardware: fixed commands only, never a profile name from the GUI
        {"hw-apply", Arity::None, nullptr, {"hw", "apply", "--yes"}, {}},
        {"hw-apply-switch", Arity::None, nullptr, {"hw", "apply", "--yes", "--switch-driver"}, {}},
        {"hw-accept", Arity::None, nullptr, {"hw", "fingerprint", "--accept"}, {}},
        // gpu-unlock (spec 07, ADR-0008): off by default, one card at a time or all at once
        {"gpu-unlock-build", Arity::None, nullptr,
         {"hw", "gpu-unlock", "build", "--yes"}, {}},
        {"gpu-unlock-enable-all", Arity::None, nullptr,
         {"hw", "gpu-unlock", "enable", "--yes"}, {}},
        {"gpu-unlock-enable-card", Arity::One, pci_address,
         {"hw", "gpu-unlock", "enable", "--yes", "--card"}, {}},
        {"gpu-unlock-disable-all", Arity::None, nullptr,
         {"hw", "gpu-unlock", "disable", "--yes"}, {}},
        {"gpu-unlock-disable-card", Arity::One, pci_address,
         {"hw", "gpu-unlock", "disable", "--yes", "--card"}, {}},
    };
    return t;
}

}  // namespace

std::vector<std::string> verbs()
{
    std::vector<std::string> out;
    for (const auto &op : table()) {
        out.emplace_back(op.verb);
    }
    return out;
}

std::optional<std::vector<std::string>> build(const std::string &verb, const Args &args,
                                              std::string &error)
{
    const auto &t = table();
    const auto op = std::find_if(t.begin(), t.end(),
                                 [&](const Operation &o) { return o.verb == verb; });
    if (op == t.end()) {
        error = "unknown operation";
        return std::nullopt;
    }
    const bool count_ok = (op->arity == Arity::None && args.empty())
        || (op->arity == Arity::One && args.size() == 1)
        || (op->arity == Arity::Many && !args.empty() && args.size() <= kMaxApps)
        || (op->arity == Arity::Fields && args.size() == op->fields.size());
    if (!count_ok) {
        error = verb + ": wrong number of arguments";
        return std::nullopt;
    }
    if (op->arity == Arity::Fields) {
        Args out(op->before.begin(), op->before.end());
        for (std::size_t i = 0; i < args.size(); ++i) {
            if (args[i].find('\0') != std::string::npos || !op->fields[i].valid(args[i])) {
                error = verb + ": argument not allowed";
                return std::nullopt;
            }
            if (!op->fields[i].flag.empty()) {
                out.emplace_back(op->fields[i].flag);
            }
            out.push_back(args[i]);
        }
        out.insert(out.end(), op->after.begin(), op->after.end());
        return out;
    }
    for (const auto &a : args) {
        // a NUL would truncate the argument at exec time
        if (a.find('\0') != std::string::npos || !op->valid(a)) {
            error = verb + ": argument not allowed";
            return std::nullopt;
        }
    }
    Args out(op->before.begin(), op->before.end());
    out.insert(out.end(), args.begin(), args.end());
    out.insert(out.end(), op->after.begin(), op->after.end());
    return out;
}

}  // namespace samurai::ops
