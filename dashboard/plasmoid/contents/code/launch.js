.pragma library
// Saved launches: "open a terminal there, go to this folder, run this". Pure string building.

var TARGET = /^([A-Za-z0-9._-]+@)?[A-Za-z0-9._][A-Za-z0-9._-]*(:[0-9]{1,5})?$/

function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }

// "~" and "~/x" must reach the shell that runs it unquoted-home, everything else verbatim
function folder(dir) {
    if (dir === "~") return "\"$HOME\""
    if (dir.indexOf("~/") === 0) return "\"$HOME\"/" + q(dir.slice(2))
    return q(dir)
}

function validHost(host) {
    var h = String(host || "").trim()
    return h === "" || (h.charAt(0) !== "-" && TARGET.test(h))
}

// What the terminal shows after the command ends: a shell in the same folder
function inner(launch) {
    var dir = String(launch.dir || "").trim(), run = String(launch.run || "").trim()
    var first = dir === "" ? run : "cd " + folder(dir) + (run === "" ? "" : " && " + run)
    return (first === "" ? "" : first + "; ") + "exec \"$SHELL\" -l"
}

// The tab's command. An interactive login shell runs it, so PATH additions (~/.local/bin) apply.
function command(launch) {
    var host = String(launch.host || "").trim()
    if (!validHost(host)) return ""
    var run = "exec \"$SHELL\" -lic " + q(inner(launch))
    if (host === "") return run
    var port = "", m = host.match(/^(.*):([0-9]{1,5})$/)
    if (m) { host = m[1]; port = "-p " + m[2] + " " }
    return "ssh " + port + "-t " + host + " " + q(run)
}

function summary(launch) {
    var parts = [String(launch.host || "").trim() || "this computer"]
    if (String(launch.dir || "").trim() !== "") parts.push(String(launch.dir).trim())
    if (String(launch.run || "").trim() !== "") parts.push(String(launch.run).trim())
    return parts.join("  ›  ")
}
