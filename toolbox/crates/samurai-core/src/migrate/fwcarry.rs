//! The old firewall's ALLOW rules carried to firewalld with the same scope. ufw is not
//! installed on Samurai, so without this ssh, Samba, Syncthing and own ports go dark. Rule:
//! never open more than the old system did; what cannot be said exactly is left closed and listed.

use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

pub const REPORT: &str = "var/lib/samurai/migrate/firewall.txt";

#[derive(Debug, Default)]
pub struct Carry {
    /// (zone, or "" for the default zone; one firewalld zone element)
    pub add: Vec<(String, String)>,
    pub lost: Vec<String>,
}

fn any(addr: &str) -> bool {
    addr == "0.0.0.0/0" || addr == "::/0"
}

fn safe(s: &str, extra: &str) -> bool {
    !s.is_empty()
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || extra.contains(c))
}

/// One `### tuple ###` of ufw's user.rules / user6.rules.
#[derive(Debug, PartialEq)]
struct Tuple {
    action: String,
    proto: String,
    port: String,
    source: Option<String>,
    iface: Option<String>,
}

fn parse_tuple(line: &str) -> Option<Result<Tuple, String>> {
    let rest = line.strip_prefix("### tuple ###")?;
    let mut w: Vec<&str> = rest
        .split_whitespace()
        .filter(|w| !w.starts_with("comment="))
        .collect();
    let no = |why: &str| Some(Err(format!("ufw rule `{}`: {why}", rest.trim())));
    let Some(dir) = w.pop() else {
        return no("unreadable");
    };
    if w.len() < 6 {
        return no("unreadable");
    }
    let (action, proto, port, dst, sport, src) = (w[0], w[1], w[2], w[3], w[4], w[5]);
    let action = action.split('_').next().unwrap_or("");
    if action.starts_with("route:") {
        return no("routed traffic");
    }
    let (way, iface) = dir.split_once('_').unwrap_or((dir, ""));
    if way == "out" {
        return None;
    }
    if !matches!(action, "allow" | "limit" | "deny" | "reject") || way != "in" {
        return no("unknown kind");
    }
    if !iface.is_empty() && iface != "tailscale0" {
        return no("bound to one network interface");
    }
    if !any(dst) {
        return no("limited to one destination address");
    }
    if sport != "any" {
        return no("limited to one source port");
    }
    if !matches!(proto, "tcp" | "udp" | "any") {
        return no("protocol other than tcp/udp");
    }
    if port != "any" && !safe(port, ",:") {
        return no("unreadable port");
    }
    if !any(src) && !safe(src, ".:/") {
        return no("unreadable address");
    }
    Some(Ok(Tuple {
        action: action.into(),
        proto: proto.into(),
        port: port.into(),
        source: (!any(src)).then(|| src.to_string()),
        iface: (!iface.is_empty()).then(|| iface.to_string()),
    }))
}

fn rich(family: &str, t: &Tuple, port: Option<(&str, &str)>) -> String {
    let mut s = format!("<rule family=\"{family}\">");
    if let Some(src) = &t.source {
        s += &format!("<source address=\"{src}\"/>");
    }
    if let Some((p, proto)) = port {
        s += &format!("<port port=\"{p}\" protocol=\"{proto}\"/>");
    }
    s += match t.action.as_str() {
        "allow" => "<accept/>",
        "limit" => "<accept><limit value=\"12/m\"/></accept>",
        "deny" => "<drop/>",
        _ => "<reject/>",
    };
    s + "</rule>"
}

/// `user.rules` + `user6.rules`. A port open to everyone over IPv4 only stays IPv4 only.
pub fn from_ufw(v4: &str, v6: &str) -> Carry {
    let mut out = Carry::default();
    let mut open: [BTreeSet<(String, String, String)>; 2] = Default::default();
    for (i, (text, family)) in [(v4, "ipv4"), (v6, "ipv6")].into_iter().enumerate() {
        for t in text.lines().filter_map(parse_tuple) {
            let t = match t {
                Ok(t) => t,
                Err(e) => {
                    out.lost.push(e);
                    continue;
                }
            };
            let zone = if t.iface.is_some() {
                "samurai-tailnet"
            } else {
                ""
            };
            if t.port == "any" {
                if t.proto == "any" && t.source.is_some() {
                    out.add.push((zone.into(), rich(family, &t, None)));
                } else {
                    out.lost.push(format!(
                        "ufw {} of every port ({family}): too broad to carry",
                        t.action
                    ));
                }
                continue;
            }
            let protos: &[&str] = match t.proto.as_str() {
                "any" => &["tcp", "udp"],
                "tcp" => &["tcp"],
                _ => &["udp"],
            };
            for port in t.port.split(',') {
                let port = port.replace(':', "-");
                for proto in protos {
                    if t.source.is_none() && t.action == "allow" {
                        open[i].insert((zone.into(), port.clone(), proto.to_string()));
                    } else {
                        out.add
                            .push((zone.into(), rich(family, &t, Some((&port, proto)))));
                    }
                }
            }
        }
    }
    for k in open[0].union(&open[1]) {
        let (zone, port, proto) = k;
        let both = open[0].contains(k) && open[1].contains(k);
        let el = if both {
            format!("<port port=\"{port}\" protocol=\"{proto}\"/>")
        } else {
            let family = if open[0].contains(k) { "ipv4" } else { "ipv6" };
            format!(
                "<rule family=\"{family}\"><port port=\"{port}\" protocol=\"{proto}\"/><accept/></rule>"
            )
        };
        out.add.push((zone.clone(), el));
    }
    out
}

/// The allow (and deny) entries of a firewalld zone file, one element each.
pub fn zone_entries(xml: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rule: Option<String> = None;
    for line in xml.replace("><", ">\n<").lines() {
        let l = line.trim();
        if let Some(r) = rule.as_mut() {
            r.push_str(l);
            if l.starts_with("</rule>") {
                out.extend(rule.take());
            }
        } else if l.starts_with("<rule") {
            if l.ends_with("/>") || l.contains("</rule>") {
                out.push(l.to_string());
            } else {
                rule = Some(l.to_string());
            }
        } else if ["<service ", "<port ", "<source-port ", "<protocol "]
            .iter()
            .any(|p| l.starts_with(p))
        {
            out.push(l.to_string());
        }
    }
    out
}

fn default_zone(root: &Path) -> String {
    fs::read_to_string(root.join("etc/firewalld/firewalld.conf"))
        .unwrap_or_default()
        .lines()
        .find_map(|l| l.trim().strip_prefix("DefaultZone=").map(str::to_string))
        .filter(|z| safe(z, "-_"))
        .unwrap_or_else(|| "public".into())
}

fn value(text: &str, key: &str) -> String {
    text.lines()
        .find_map(|l| l.trim().strip_prefix(key).and_then(|v| v.strip_prefix('=')))
        .unwrap_or("")
        .trim_matches('"')
        .to_string()
}

fn wanted(old: &Path, unit: &str) -> bool {
    fs::symlink_metadata(old.join(format!(
        "etc/systemd/system/multi-user.target.wants/{unit}.service"
    )))
    .is_ok()
}

/// What the old system at `old` allowed; None when it filtered nothing we know of.
pub fn read_old(old: &Path, enabled_hint: &str) -> Option<Carry> {
    let rd = |p: &str| fs::read_to_string(old.join(p)).unwrap_or_default();
    let on = |u: &str| wanted(old, u) || enabled_hint.contains(u);
    let ufw_on = value(&rd("etc/ufw/ufw.conf"), "ENABLED") == "yes" && on("ufw")
        || value(&rd("etc/ufw/ufw.conf"), "ENABLED") == "yes" && !on("firewalld");
    if ufw_on {
        if value(&rd("etc/default/ufw"), "DEFAULT_INPUT_POLICY") == "ACCEPT" {
            return Some(Carry {
                add: vec![],
                lost: vec![
                    "ufw accepted everything by default: nothing opened, add what you need".into(),
                ],
            });
        }
        let mut c = from_ufw(&rd("etc/ufw/user.rules"), &rd("etc/ufw/user6.rules"));
        // ufw's own before.rules lets multicast DNS in; firewalld's mdns service is that exactly
        if rd("etc/ufw/before.rules").contains("224.0.0.251") {
            c.add
                .push((String::new(), "<service name=\"mdns\"/>".into()));
        }
        c.lost
            .push("own edits of ufw before.rules/after.rules are not read".into());
        return Some(c);
    }
    if on("firewalld") {
        let zone = default_zone(old);
        let file = rd(&format!("etc/firewalld/zones/{zone}.xml"));
        let mut c = Carry::default();
        let entries = if !file.is_empty() {
            if file.contains("target=\"ACCEPT\"") {
                c.lost
                    .push(format!("zone {zone} accepted everything: not carried"));
            }
            zone_entries(&file)
        } else if zone == "public" {
            ["ssh", "dhcpv6-client"]
                .iter()
                .map(|s| format!("<service name=\"{s}\"/>"))
                .collect()
        } else {
            c.lost.push(format!(
                "default zone {zone} has no file of its own: its rules are not known"
            ));
            vec![]
        };
        c.add = entries.into_iter().map(|e| (String::new(), e)).collect();
        return Some(c);
    }
    None
}

/// Add the entries to the zone files of `root`; returns the lines that were new.
pub fn apply(root: &Path, carry: &Carry, dry: bool) -> Result<Vec<String>, String> {
    let dir = root.join("etc/firewalld/zones");
    let mut added = Vec::new();
    let mut zones: BTreeSet<&str> = BTreeSet::new();
    zones.extend(carry.add.iter().map(|a| a.0.as_str()));
    for zone in zones {
        let name = if zone.is_empty() {
            default_zone(root)
        } else {
            zone.to_string()
        };
        let path = dir.join(format!("{name}.xml"));
        let mut xml = fs::read_to_string(&path).unwrap_or_else(|_| {
            let base = if zone.is_empty() {
                "  <service name=\"dhcpv6-client\"/>\n"
            } else {
                ""
            };
            format!("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<zone>\n  <short>{name}</short>\n{base}</zone>\n")
        });
        let have: BTreeSet<String> = zone_entries(&xml).into_iter().collect();
        let mut new = String::new();
        for (z, el) in &carry.add {
            if z == zone && !have.contains(el) && !new.contains(el.as_str()) {
                new += &format!("  {el}\n");
                added.push(format!("{name}: {el}"));
            }
        }
        if new.is_empty() || dry {
            continue;
        }
        if xml.trim_end().ends_with("/>") && !xml.contains("</zone>") {
            let end = xml.rfind("/>").unwrap_or(xml.len());
            xml = format!("{}>\n</zone>\n", &xml[..end]);
        }
        let at = xml
            .rfind("</zone>")
            .ok_or_else(|| format!("{}: not a zone file", path.display()))?;
        xml.insert_str(at, &new);
        fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        fs::write(&path, xml).map_err(|e| format!("{}: {e}", path.display()))?;
    }
    Ok(added)
}

#[cfg(test)]
mod tests {
    use super::*;

    const V4: &str = "### tuple ### allow tcp 22 0.0.0.0/0 any 192.168.1.0/24 in\n\
### tuple ### allow tcp 8169 0.0.0.0/0 any 0.0.0.0/0 in comment=6b\n\
### tuple ### allow udp 21027 0.0.0.0/0 any 0.0.0.0/0 in\n\
### tuple ### allow tcp 139,445 0.0.0.0/0 any 0.0.0.0/0 Samba - in\n\
### tuple ### allow any any 0.0.0.0/0 any 0.0.0.0/0 in_tailscale0\n\
### tuple ### allow tcp 5000 0.0.0.0/0 any 0.0.0.0/0 in_eth0\n\
### tuple ### route:allow tcp 1 0.0.0.0/0 any 0.0.0.0/0 in\n\
### tuple ### allow tcp 6000:6010 10.0.0.1 any 0.0.0.0/0 in\n\
### tuple ### allow tcp 80 0.0.0.0/0 any 0.0.0.0/0 out\n";

    #[test]
    fn ufw_rules_keep_their_scope() {
        let v6 = "### tuple ### allow tcp 8169 ::/0 any ::/0 in\n";
        let c = from_ufw(V4, v6);
        let all: String = c.add.iter().map(|a| a.1.as_str()).collect();
        assert!(all.contains("<port port=\"8169\" protocol=\"tcp\"/>"));
        assert!(all.contains("<rule family=\"ipv4\"><port port=\"445\""));
        assert!(all.contains("<source address=\"192.168.1.0/24\"/><port port=\"22\""));
        assert!(!all.contains("\"5000\"") && !all.contains("\"6000") && !all.contains("\"80\""));
        // eth0, route, destination address, every port on the tailnet
        assert_eq!(c.lost.len(), 4, "{:?}", c.lost);
    }

    #[test]
    fn carried_into_the_zone_once() {
        let d = std::env::temp_dir().join(format!("mig-fw-{}", std::process::id()));
        let (old, new) = (d.join("old"), d.join("new"));
        fs::create_dir_all(old.join("etc/ufw")).unwrap();
        fs::create_dir_all(new.join("etc/firewalld/zones")).unwrap();
        fs::write(old.join("etc/ufw/ufw.conf"), "ENABLED=yes\n").unwrap();
        fs::write(old.join("etc/ufw/user.rules"), V4).unwrap();
        let zone = new.join("etc/firewalld/zones/public.xml");
        fs::write(
            &zone,
            "<zone>\n  <service name=\"dhcpv6-client\"/>\n</zone>\n",
        )
        .unwrap();
        let c = read_old(&old, "").unwrap();
        assert!(!apply(&new, &c, false).unwrap().is_empty());
        assert!(apply(&new, &c, false).unwrap().is_empty());
        let xml = fs::read_to_string(&zone).unwrap();
        assert!(xml.contains("8169") && xml.contains("dhcpv6-client") && !xml.contains("\"ssh\""));
        // switched off = it filtered nothing: nothing is opened
        fs::write(old.join("etc/ufw/ufw.conf"), "ENABLED=no\n").unwrap();
        assert!(read_old(&old, "").is_none());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn firewalld_zone_entries_are_read() {
        let x = "<zone>\n<short>P</short>\n<service name=\"samba\"/><port port=\"8169\" protocol=\"tcp\"/>\n<rule family=\"ipv4\">\n <source address=\"10.0.0.0/8\"/>\n <accept/>\n</rule>\n</zone>";
        assert_eq!(zone_entries(x).len(), 3);
    }
}
