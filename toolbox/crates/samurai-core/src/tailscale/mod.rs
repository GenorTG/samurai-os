//! `samurai tailscale`: this machine and the tailnet, what is reachable over Tailscale, and
//! `tailscale serve` entries. A front end of the `tailscale` client only.
//!
//! Rules: entries are added and removed one at a time (never `serve reset`), Funnel is never
//! turned on, and no certificate or private key is written by us (`serve` gets its own).

use crate::firewall::{parse_listening, Listener};
use crate::health::{json_escape, system::System};
use crate::security::json::{parse, Json};

#[cfg(test)]
mod tests;

pub const USAGE: &str = "usage: samurai tailscale <command>

  installed                                exit 0 when the tailscale client is installed
  status [--json]                          this machine, the tailnet devices, HTTPS certificates
  listening [--json]                       TCP ports reachable over Tailscale, and local-only ones
  serve list [--json]                      what tailscale serve publishes to the tailnet
  serve add --https PORT --to PORT         publish http://127.0.0.1:PORT on https://<this machine>:PORT
  serve remove --https PORT [--path /p]    remove one entry (also --http, --tcp, --tls-tcp)
  operator [set]                           who may use serve without root; set: allow yourself (root)

serve add takes --dry-run. Other entries are left as they are. Funnel (public internet) is never
turned on. Certificates: serve requests and renews them itself, once HTTPS certificates are
enabled in the Tailscale admin console (DNS page).
";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Https,
    Http,
    Tcp,
    TlsTcp,
}

impl Kind {
    fn name(self) -> &'static str {
        match self {
            Kind::Https => "https",
            Kind::Http => "http",
            Kind::Tcp => "tcp",
            Kind::TlsTcp => "tls-tcp",
        }
    }
    fn flag(self) -> &'static str {
        match self {
            Kind::Https => "--https",
            Kind::Http => "--http",
            Kind::Tcp => "--tcp",
            Kind::TlsTcp => "--tls-terminated-tcp",
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Cmd {
    Help,
    Installed,
    Status { json: bool },
    Listening { json: bool },
    ServeList { json: bool },
    ServeAdd { port: u16, to: u16, dry_run: bool },
    ServeRemove { kind: Kind, port: u16, path: String },
    Operator,
    OperatorSet,
}

fn port(value: Option<&String>) -> Result<u16, String> {
    value
        .filter(|v| v.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|v| v.parse::<u16>().ok())
        .filter(|p| *p > 0)
        .ok_or_else(|| "a port is a number from 1 to 65535".to_string())
}

pub fn parse_args(args: &[String]) -> Result<Cmd, String> {
    let words: Vec<&str> = args.iter().map(String::as_str).collect();
    let json = |rest: &[&str]| match rest {
        [] => Ok(false),
        ["--json"] => Ok(true),
        _ => Err(format!("unknown option: {}", rest.join(" "))),
    };
    Ok(match words.as_slice() {
        [] | ["--help" | "-h" | "help"] => Cmd::Help,
        ["installed"] => Cmd::Installed,
        ["status", rest @ ..] => Cmd::Status { json: json(rest)? },
        ["listening", rest @ ..] => Cmd::Listening { json: json(rest)? },
        ["serve", "list", rest @ ..] => Cmd::ServeList { json: json(rest)? },
        ["serve", "add", ..] => {
            let (mut https, mut to, mut dry_run) = (None, None, false);
            let mut it = args[2..].iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--https" => https = Some(port(it.next())?),
                    "--to" => to = Some(port(it.next())?),
                    "--dry-run" => dry_run = true,
                    other => return Err(format!("unknown option: {other}")),
                }
            }
            match (https, to) {
                (Some(port), Some(to)) => Cmd::ServeAdd { port, to, dry_run },
                _ => return Err("serve add needs --https PORT and --to PORT".into()),
            }
        }
        ["serve", "remove", ..] => {
            let (mut entry, mut path) = (None, "/".to_string());
            let mut it = args[2..].iter();
            while let Some(a) = it.next() {
                let kind = match a.as_str() {
                    "--https" => Kind::Https,
                    "--http" => Kind::Http,
                    "--tcp" => Kind::Tcp,
                    "--tls-tcp" => Kind::TlsTcp,
                    "--path" => {
                        path = it
                            .next()
                            .filter(|p| p.starts_with('/'))
                            .ok_or("--path starts with /")?
                            .clone();
                        continue;
                    }
                    other => return Err(format!("unknown option: {other}")),
                };
                if entry.replace((kind, port(it.next())?)).is_some() {
                    return Err("remove one entry at a time".into());
                }
            }
            let (kind, port) = entry.ok_or("serve remove needs --https PORT (or --http, --tcp)")?;
            Cmd::ServeRemove { kind, port, path }
        }
        ["operator"] => Cmd::Operator,
        ["operator", "set"] => Cmd::OperatorSet,
        _ => return Err(format!("unknown command: {}", words.join(" "))),
    })
}

// ------------------------------------------------------------------ reading tailscale

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Device {
    pub name: String,
    pub dns: String,
    pub os: String,
    pub online: bool,
    pub ips: Vec<String>,
    /// RFC 3339; empty when online or never seen.
    pub last_seen: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Status {
    /// `Running`, `Stopped`, `NeedsLogin`, ...; `Unavailable` when tailscaled does not answer.
    pub state: String,
    pub version: String,
    pub this: Device,
    pub devices: Vec<Device>,
    pub cert_domains: Vec<String>,
}

fn text(v: &Json, key: &str) -> String {
    v.get(key).and_then(Json::text).unwrap_or("").to_string()
}

fn texts(v: Option<&Json>) -> Vec<String> {
    match v {
        Some(Json::List(items)) => items
            .iter()
            .filter_map(|i| i.text().map(str::to_string))
            .collect(),
        _ => Vec::new(),
    }
}

fn flag(v: &Json, key: &str) -> bool {
    v.get(key) == Some(&Json::Bool(true))
}

fn device(v: &Json) -> Device {
    let dns = text(v, "DNSName").trim_end_matches('.').to_string();
    // phones report "localhost" as host name: the MagicDNS label is the name the admin sees
    let name = match dns.split('.').next() {
        Some(label) if !label.is_empty() => label.to_string(),
        _ => text(v, "HostName"),
    };
    let online = flag(v, "Online");
    let seen = text(v, "LastSeen");
    Device {
        name,
        dns,
        os: text(v, "OS"),
        online,
        ips: texts(v.get("TailscaleIPs")),
        last_seen: if online || seen.starts_with("0001-") {
            String::new()
        } else {
            seen
        },
    }
}

pub fn parse_status(out: &str) -> Option<Status> {
    let v = parse(out)?;
    let mut devices: Vec<Device> = v
        .get("Peer")
        .map(|p| p.entries().iter().map(|(_, d)| device(d)).collect())
        .unwrap_or_default();
    // Mullvad exit nodes are hundreds of rows that are not the user's devices
    devices.retain(|d| !d.dns.ends_with(".mullvad.ts.net"));
    devices.sort_by(|a, b| (!a.online, &a.name).cmp(&(!b.online, &b.name)));
    Some(Status {
        state: text(&v, "BackendState"),
        version: text(&v, "Version"),
        this: v.get("Self").map(device).unwrap_or_default(),
        devices,
        cert_domains: texts(v.get("CertDomains")),
    })
}

fn installed(sys: &dyn System) -> bool {
    ["/usr/bin/tailscale", "/usr/local/bin/tailscale"]
        .iter()
        .any(|p| sys.exists(p))
}

fn status(sys: &dyn System) -> Status {
    sys.run("tailscale", &["status", "--json"])
        .and_then(|o| parse_status(&o.stdout))
        .unwrap_or_else(|| Status {
            state: "Unavailable".into(),
            ..Status::default()
        })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub port: u16,
    pub kind: Kind,
    /// Mount point for web entries, empty for TCP forwarders.
    pub path: String,
    pub target: String,
    /// `host:port` of a web entry, empty for TCP.
    pub host: String,
    pub funnel: bool,
    /// `node` (persistent, removable), `foreground` (held by a running command) or a `svc:` name.
    pub owner: String,
}

fn entries_of(config: &Json, owner: &str, funnel: &[String], out: &mut Vec<Entry>) {
    let web = config.get("Web").map_or(&[][..], Json::entries);
    for (key, handler) in config.get("TCP").map_or(&[][..], Json::entries) {
        let Ok(number) = key.parse::<u16>() else {
            continue;
        };
        let suffix = format!(":{number}");
        let kind = if flag(handler, "HTTPS") {
            Kind::Https
        } else if flag(handler, "HTTP") {
            Kind::Http
        } else if text(handler, "TerminateTLS").is_empty() {
            Kind::Tcp
        } else {
            Kind::TlsTcp
        };
        let public = |host: &str| {
            funnel
                .iter()
                .any(|f| f == host || f.ends_with(&suffix) && host.is_empty())
        };
        if matches!(kind, Kind::Tcp | Kind::TlsTcp) {
            out.push(Entry {
                port: number,
                kind,
                path: String::new(),
                target: text(handler, "TCPForward"),
                host: String::new(),
                funnel: public(""),
                owner: owner.to_string(),
            });
            continue;
        }
        for (host, server) in web.iter().filter(|(h, _)| h.ends_with(&suffix)) {
            for (mount, h) in server.get("Handlers").map_or(&[][..], Json::entries) {
                let target = ["Proxy", "Path", "Redirect"]
                    .iter()
                    .map(|k| text(h, k))
                    .find(|t| !t.is_empty())
                    .unwrap_or_else(|| "(static text)".into());
                out.push(Entry {
                    port: number,
                    kind,
                    path: mount.clone(),
                    target,
                    host: host.clone(),
                    funnel: public(host),
                    owner: owner.to_string(),
                });
            }
        }
    }
}

/// Entries of `tailscale serve status --json` (ipn.ServeConfig) and whether Funnel is on.
pub fn parse_serve(out: &str) -> Option<(Vec<Entry>, bool)> {
    if out.trim().is_empty() {
        return Some((Vec::new(), false));
    }
    let root = parse(out)?;
    let allowed = |c: &Json| -> Vec<String> {
        c.get("AllowFunnel")
            .map_or(&[][..], Json::entries)
            .iter()
            .filter(|(_, v)| *v == Json::Bool(true))
            .map(|(k, _)| k.clone())
            .collect()
    };
    let mut entries = Vec::new();
    let mut funnel = !allowed(&root).is_empty();
    entries_of(&root, "node", &allowed(&root), &mut entries);
    for (_, config) in root.get("Foreground").map_or(&[][..], Json::entries) {
        funnel |= !allowed(config).is_empty();
        entries_of(config, "foreground", &allowed(config), &mut entries);
    }
    for (name, config) in root.get("Services").map_or(&[][..], Json::entries) {
        entries_of(config, name, &[], &mut entries);
    }
    entries.sort_by(|a, b| (a.port, &a.owner, &a.path).cmp(&(b.port, &b.owner, &b.path)));
    Some((entries, funnel))
}

fn serve_config(sys: &dyn System) -> Result<(Vec<Entry>, bool), String> {
    let out = sys
        .run("tailscale", &["serve", "status", "--json"])
        .ok_or("tailscale is not installed")?;
    if out.code != 0 {
        return Err("tailscale serve status failed (is tailscaled running?)".into());
    }
    parse_serve(&out.stdout).ok_or_else(|| "cannot read the serve configuration".into())
}

// ------------------------------------------------------------------ listening sockets

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reachable {
    pub port: u16,
    pub address: String,
    pub process: String,
    /// `true`: bound to a Tailscale address or every address; `false`: this computer only.
    pub tailnet: bool,
    /// Listens where `tailscale serve --https=<port>` would answer for the tailnet.
    pub blocks_serve: bool,
}

fn loopback(address: &str) -> bool {
    address.starts_with("127.") || address == "::1" || address.starts_with("::ffff:127.")
}

fn wildcard(address: &str) -> bool {
    matches!(address, "*" | "0.0.0.0" | "::")
}

/// TCP sockets on Tailscale or wildcard addresses, plus loopback ones (candidates to serve).
/// Sockets bound to another single address (the LAN) are left out.
pub fn classify(rows: &[Listener], ips: &[String], served: &[u16]) -> Vec<Reachable> {
    rows.iter()
        .filter(|l| l.proto == "tcp")
        .filter_map(|l| {
            let ts = ips.contains(&l.address);
            let tailnet = ts || wildcard(&l.address);
            if !tailnet && !loopback(&l.address) {
                return None;
            }
            // tailscaled's own serve socket; without root its name is hidden
            let own = l.process == "tailscaled"
                || (l.process.is_empty() && ts && served.contains(&l.port));
            Some(Reachable {
                port: l.port,
                address: l.address.clone(),
                process: l.process.clone(),
                tailnet,
                blocks_serve: tailnet && !own,
            })
        })
        .collect()
}

fn reachable(sys: &dyn System, ips: &[String], served: &[u16]) -> Result<Vec<Reachable>, String> {
    let out = sys
        .run("ss", &["-H", "-tlnp"])
        .ok_or("ss (iproute2) is not installed")?;
    // `ss -t` omits the Netid column that parse_listening expects
    let rows: String = out.stdout.lines().map(|l| format!("tcp {l}\n")).collect();
    Ok(classify(&parse_listening(&rows), ips, served))
}

/// Why serving `port` changes what an app already there answers. Verified in tailscale v1.106.0:
/// netstack takes peer connections to a served port before the host sees them
/// (`shouldProcessInbound`), while connections from this computer stay in the kernel; serve's own
/// socket (`localListener.Run`) only retries while the address is taken.
fn conflict_text(port: u16, rows: &[Reachable]) -> Option<String> {
    let row = rows.iter().find(|r| r.port == port && r.blocks_serve)?;
    let who = if row.process.is_empty() {
        "another program"
    } else {
        &row.process
    };
    Some(format!(
        "{who} already listens on {}:{port}. Serving works anyway: other tailnet devices get \
         HTTPS from serve, so plain HTTP from them stops. Programs on this computer that use the \
         Tailscale name or address still reach the app directly, without HTTPS. If the app \
         restarts while serve holds the port, it can fail to start. Recommended: make it listen \
         on 127.0.0.1 only.",
        row.address
    ))
}

/// The same texts per port, for the page to show before adding.
fn conflicts(rows: &[Reachable]) -> Vec<(u16, String)> {
    let mut ports: Vec<u16> = rows
        .iter()
        .filter(|r| r.blocks_serve)
        .map(|r| r.port)
        .collect();
    ports.sort_unstable();
    ports.dedup();
    ports
        .into_iter()
        .filter_map(|p| Some((p, conflict_text(p, rows)?)))
        .collect()
}

// ------------------------------------------------------------------ operator

fn user_name(sys: &dyn System) -> String {
    sys.run("id", &["-un"])
        .map(|o| o.stdout.trim().to_string())
        .unwrap_or_default()
}

/// The configured operator; `None` when the preferences cannot be read.
fn operator(sys: &dyn System) -> Option<String> {
    let out = sys.run("tailscale", &["debug", "prefs"])?;
    (out.code == 0).then_some(())?;
    Some(text(&parse(&out.stdout)?, "OperatorUser"))
}

fn can_serve(user: &str, operator: Option<&str>) -> bool {
    user == "root" || operator.is_none_or(|o| o == user)
}

/// Name of `uid` in passwd content; only names that are safe as an option value.
pub fn name_of(passwd: &str, uid: u32) -> Option<String> {
    passwd.lines().find_map(|line| {
        let mut f = line.split(':');
        let name = f.next()?;
        let id: u32 = f.nth(1)?.parse().ok()?;
        let safe = !name.is_empty()
            && !name.starts_with('-')
            && name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_-.".contains(&b));
        (id == uid && safe).then(|| name.to_string())
    })
}

/// Allow `uid` (the person who asked, from sudo or pkexec) to run serve.
pub fn set_operator(sys: &dyn System, uid: Option<u32>) -> Result<String, String> {
    if user_name(sys) != "root" {
        return Err("needs root (sudo samurai tailscale operator set)".into());
    }
    let name = uid
        .filter(|u| *u != 0)
        .and_then(|u| name_of(&sys.read("/etc/passwd")?, u))
        .ok_or("cannot tell which account asked; run it through sudo from your own account")?;
    let arg = format!("--operator={name}");
    match sys.run_visible("tailscale", &["set", &arg]) {
        Some(0) => Ok(format!(
            "done: {name} can use tailscale (serve included) without root\n"
        )),
        _ => Err(format!("tailscale set {arg} failed")),
    }
}

// ------------------------------------------------------------------ commands

fn string(s: &str) -> String {
    format!("\"{}\"", json_escape(s))
}

fn list(items: &[String]) -> String {
    format!(
        "[{}]",
        items
            .iter()
            .map(|i| string(i))
            .collect::<Vec<_>>()
            .join(",")
    )
}

fn device_json(d: &Device) -> String {
    format!(
        "{{\"name\":{},\"dns\":{},\"os\":{},\"online\":{},\"ips\":{},\"last_seen\":{}}}",
        string(&d.name),
        string(&d.dns),
        string(&d.os),
        d.online,
        list(&d.ips),
        string(&d.last_seen)
    )
}

fn render_status(sys: &dyn System, json: bool) -> String {
    if !installed(sys) {
        return if json {
            "{\"installed\":false}\n".into()
        } else {
            "tailscale is not installed\n".into()
        };
    }
    let s = status(sys);
    let user = user_name(sys);
    let op = operator(sys);
    let allowed = can_serve(&user, op.as_deref());
    if json {
        let devices: Vec<String> = s.devices.iter().map(device_json).collect();
        return format!(
            "{{\"installed\":true,\"state\":{},\"version\":{},\"self\":{},\"devices\":[{}],\
             \"cert_domains\":{},\"user\":{},\"operator\":{},\"can_serve\":{allowed}}}\n",
            string(&s.state),
            string(&s.version),
            device_json(&s.this),
            devices.join(","),
            list(&s.cert_domains),
            string(&user),
            string(op.as_deref().unwrap_or("")),
        );
    }
    let mut out = format!(
        "{} {} ({}), {}\n  {}\n  HTTPS certificates: {}\n",
        s.this.name,
        s.version,
        s.state,
        s.this.dns,
        s.this.ips.join(", "),
        if s.cert_domains.is_empty() {
            "not enabled (admin console > DNS > HTTPS Certificates)".to_string()
        } else {
            s.cert_domains.join(", ")
        }
    );
    for d in &s.devices {
        out.push_str(&format!(
            "{:<24} {:<8} {:<8} {} {}\n",
            d.name,
            d.os,
            if d.online { "online" } else { "offline" },
            d.ips.first().map_or("", String::as_str),
            d.last_seen
        ));
    }
    out
}

fn render_listening(sys: &dyn System, json: bool) -> Result<String, String> {
    let ips = status(sys).this.ips;
    let served: Vec<u16> = serve_config(sys)
        .map(|(e, _)| e.iter().map(|e| e.port).collect())
        .unwrap_or_default();
    let rows = reachable(sys, &ips, &served)?;
    if json {
        let items: Vec<String> = rows
            .iter()
            .map(|r| {
                format!(
                    "{{\"port\":{},\"address\":{},\"process\":{},\"tailnet\":{},\"blocks_serve\":{}}}",
                    r.port,
                    string(&r.address),
                    string(&r.process),
                    r.tailnet,
                    r.blocks_serve
                )
            })
            .collect();
        let warnings: Vec<String> = conflicts(&rows)
            .iter()
            .map(|(p, t)| format!("\"{p}\":{}", string(t)))
            .collect();
        return Ok(format!(
            "{{\"listening\":[{}],\"conflicts\":{{{}}}}}\n",
            items.join(","),
            warnings.join(",")
        ));
    }
    Ok(rows
        .iter()
        .map(|r| {
            format!(
                "{:>5}  {:<28} {:<16} {}\n",
                r.port,
                r.address,
                r.process,
                if r.tailnet {
                    "reachable over Tailscale"
                } else {
                    "this computer only"
                }
            )
        })
        .collect())
}

/// Address an entry answers on, for people.
fn url(e: &Entry) -> String {
    let scheme = match e.kind {
        Kind::Https => "https",
        Kind::Http => "http",
        Kind::Tcp | Kind::TlsTcp => return format!("tcp port {}", e.port),
    };
    let host = e.host.rsplit_once(':').map_or("", |(h, _)| h);
    let port = match (e.kind, e.port) {
        (Kind::Https, 443) | (Kind::Http, 80) => String::new(),
        _ => format!(":{}", e.port),
    };
    let path = if e.path == "/" { "" } else { &e.path };
    format!("{scheme}://{host}{port}{path}")
}

fn render_serve(sys: &dyn System, json: bool) -> Result<String, String> {
    let (entries, funnel) = serve_config(sys)?;
    if json {
        let items: Vec<String> = entries
            .iter()
            .map(|e| {
                format!(
                    "{{\"port\":{},\"kind\":\"{}\",\"path\":{},\"target\":{},\"url\":{},\"funnel\":{},\"owner\":{}}}",
                    e.port,
                    e.kind.name(),
                    string(&e.path),
                    string(&e.target),
                    string(&url(e)),
                    e.funnel,
                    string(&e.owner)
                )
            })
            .collect();
        return Ok(format!(
            "{{\"entries\":[{}],\"funnel\":{funnel}}}\n",
            items.join(",")
        ));
    }
    let mut out = String::new();
    if funnel {
        out.push_str("WARNING: Funnel is on: something here is open to the whole internet.\n");
    }
    if entries.is_empty() {
        out.push_str("nothing is served\n");
    }
    for e in &entries {
        out.push_str(&format!(
            "{} -> {}{}{}\n",
            url(e),
            e.target,
            if e.funnel { " [PUBLIC]" } else { "" },
            if e.owner == "node" {
                String::new()
            } else {
                format!(" ({})", e.owner)
            }
        ));
    }
    Ok(out)
}

/// Everything except the entries this change is about.
fn others(entries: &[Entry], port: u16, path: &str) -> Vec<Entry> {
    entries
        .iter()
        .filter(|e| !(e.owner == "node" && e.port == port && (e.path == path || e.path.is_empty())))
        .cloned()
        .collect()
}

/// `tailscale serve` with the terminal attached, so its own messages reach the user. It can wait
/// forever for the admin console, hence the timeout.
fn run_serve(sys: &dyn System, args: &[&str]) -> Result<(), String> {
    let mut all = vec!["--foreground", "40", "tailscale", "serve"];
    all.extend_from_slice(args);
    match sys.run_visible("timeout", &all) {
        Some(0) => Ok(()),
        Some(124) => Err("tailscale serve did not finish in 40 s".into()),
        _ => Err("tailscale serve failed (see its message above)".into()),
    }
}

fn require_rights(sys: &dyn System) -> Result<(), String> {
    if can_serve(&user_name(sys), operator(sys).as_deref()) {
        Ok(())
    } else {
        Err("your account may not change serve: sudo samurai tailscale operator set".into())
    }
}

fn add(sys: &dyn System, port: u16, to: u16, dry_run: bool) -> Result<String, String> {
    let s = status(sys);
    if s.state != "Running" {
        return Err(format!("tailscale is not connected ({})", s.state));
    }
    if s.cert_domains.is_empty() {
        return Err(
            "HTTPS certificates are not enabled for this tailnet. Enable MagicDNS and HTTPS \
             Certificates at https://login.tailscale.com/admin/dns, then try again."
                .into(),
        );
    }
    let (before, _) = serve_config(sys)?;
    let target = format!("http://127.0.0.1:{to}");
    if let Some(e) = before
        .iter()
        .find(|e| e.port == port && (e.kind != Kind::Https || e.path == "/" || e.owner != "node"))
    {
        if e.kind == Kind::Https && e.owner == "node" && e.target == target {
            return Ok(format!("nothing to change: {} -> {target}\n", url(e)));
        }
        return Err(format!(
            "port {port} is already used by serve ({} -> {}): remove that entry first",
            url(e),
            e.target
        ));
    }
    let served: Vec<u16> = before.iter().map(|e| e.port).collect();
    let rows = reachable(sys, &s.this.ips, &served).unwrap_or_default();
    let mut out = String::new();
    if let Some(warning) = conflict_text(port, &rows) {
        out.push_str(&format!("warning: {warning}\n"));
    }
    if !rows.iter().any(|r| r.port == to) {
        out.push_str(&format!("note: nothing listens on 127.0.0.1:{to} yet\n"));
    }
    let https = format!("--https={port}");
    let args = ["--bg", "--yes", https.as_str(), target.as_str()];
    if dry_run {
        out.push_str(&format!(
            "would run: tailscale serve {}\ndry run: nothing changed\n",
            args.join(" ")
        ));
        return Ok(out);
    }
    require_rights(sys)?;
    print!("{out}");
    run_serve(sys, &args)?;
    let (after, _) = serve_config(sys)?;
    let Some(new) = after
        .iter()
        .find(|e| e.owner == "node" && e.port == port && e.path == "/" && e.target == target)
    else {
        return Err("serve reported success but the entry is not there".into());
    };
    if others(&after, port, "/") != others(&before, port, "/") {
        return Err(
            "added, but other serve entries changed at the same time: check the list".into(),
        );
    }
    Ok(format!("done: {} -> {target}\n", url(new)))
}

fn remove(sys: &dyn System, kind: Kind, port: u16, path: &str) -> Result<String, String> {
    let (before, _) = serve_config(sys)?;
    let web = matches!(kind, Kind::Https | Kind::Http);
    let wanted = if web { path } else { "" };
    if !before
        .iter()
        .any(|e| e.owner == "node" && e.port == port && e.kind == kind && e.path == wanted)
    {
        return Err(format!(
            "no {} entry on port {port} {wanted} that can be removed",
            kind.name()
        ));
    }
    require_rights(sys)?;
    let flagged = format!("{}={port}", kind.flag());
    // without --set-path, `off` removes every path on the port
    let mount = format!("--set-path={path}");
    let mut args = vec!["--yes", flagged.as_str()];
    if web {
        args.push(mount.as_str());
    }
    args.push("off");
    run_serve(sys, &args)?;
    let (after, _) = serve_config(sys)?;
    if after != others(&before, port, wanted) {
        return Err("the serve list is not what was expected after removing: check it".into());
    }
    Ok(format!(
        "done: removed {} port {port} {wanted}\n",
        kind.name()
    ))
}

pub fn run(sys: &dyn System, cmd: &Cmd, asking_uid: Option<u32>) -> Result<String, String> {
    if !matches!(cmd, Cmd::Help | Cmd::Status { .. } | Cmd::Installed) && !installed(sys) {
        return Err("tailscale is not installed".into());
    }
    match cmd {
        Cmd::Help => Ok(USAGE.into()),
        Cmd::Installed => installed(sys)
            .then(String::new)
            .ok_or_else(|| "tailscale is not installed".into()),
        Cmd::Status { json } => Ok(render_status(sys, *json)),
        Cmd::Listening { json } => render_listening(sys, *json),
        Cmd::ServeList { json } => render_serve(sys, *json),
        Cmd::ServeAdd { port, to, dry_run } => add(sys, *port, *to, *dry_run),
        Cmd::ServeRemove { kind, port, path } => remove(sys, *kind, *port, path),
        Cmd::Operator => {
            let op = operator(sys).ok_or("cannot read the tailscale preferences")?;
            Ok(if op.is_empty() {
                "no operator: serve needs root\n".into()
            } else {
                format!("operator: {op}\n")
            })
        }
        Cmd::OperatorSet => set_operator(sys, asking_uid),
    }
}

pub fn main(args: &[String]) -> i32 {
    use crate::health::system::RealSystem;
    let cmd = match parse_args(args) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("samurai tailscale: {e}\n");
            eprint!("{USAGE}");
            return 2;
        }
    };
    let uid = ["PKEXEC_UID", "SUDO_UID"]
        .iter()
        .find_map(|k| std::env::var(k).ok()?.parse().ok());
    match run(&RealSystem, &cmd, uid) {
        Ok(text) => {
            print!("{text}");
            0
        }
        Err(e) if cmd == Cmd::Installed => {
            let _ = e;
            1
        }
        Err(e) => {
            eprintln!("samurai tailscale: {e}");
            1
        }
    }
}
