// runs code/launch.js in node and really executes a local launch with sh
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, chmodSync } from "node:fs"
import { execFileSync } from "node:child_process"
import { tmpdir } from "node:os"
import { join } from "node:path"
import assert from "node:assert/strict"

const src = readFileSync(new URL("../../dashboard/plasmoid/contents/code/launch.js", import.meta.url), "utf8")
const L = new Function(src.replace(".pragma library", "") + "\nreturn { command, validHost, summary }")()

const home = mkdtempSync(join(tmpdir(), "launch-"))
const dir = "it's a dir"
mkdirSync(join(home, dir))
// stands in for the user's login shell: `-lic X` runs X, `-l` just reports where it is
const shell = join(home, "myshell")
writeFileSync(shell, '#!/bin/sh\nif [ "$1" = -lic ]; then exec sh -c "$2"; fi\necho "shell-in:$PWD"\n')
chmodSync(shell, 0o755)
const env = { PATH: process.env.PATH, HOME: home, SHELL: shell }
const out = execFileSync("sh", ["-c", L.command({ dir: "~/" + dir, run: "pwd" })], { env, encoding: "utf8" })
assert.equal(out, `${home}/${dir}\nshell-in:${home}/${dir}\n`)

const remote = L.command({ host: "me@box:2222", dir: "~/p", run: "claude" })
assert.match(remote, /^ssh -p 2222 -t me@box '/)
// the remote side receives exactly the local form of the same launch
const sent = execFileSync("sh", ["-c", "printf %s " + remote.slice(remote.indexOf("'"))], { encoding: "utf8" })
assert.equal(sent, L.command({ dir: "~/p", run: "claude" }))

for (const bad of ["-oProxyCommand=x", "a b", "h;rm", "$(x)"]) {
    assert.equal(L.validHost(bad), false, bad)
    assert.equal(L.command({ host: bad }), "")
}
assert.equal(L.summary({ run: "claude" }), "this computer  ›  claude")
console.log("ok")
