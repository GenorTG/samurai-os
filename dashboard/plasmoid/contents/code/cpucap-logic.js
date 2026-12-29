.pragma library

// CPU Speed Cap logic (from the standalone cpucap widget, GenorTG/cpucap).
// Frequencies are kHz as in sysfs; speed steps are GHz strings such as "3.4".
var FALLBACK_LIMIT = 95
var DEFAULT_STEPS = "3.0, 3.2, 3.4, 3.6, 3.8"

function formatGhz(khz) {
    var s = (khz / 1000000).toFixed(2)
    return s.charAt(s.length - 1) === "0" ? s.slice(0, -1) : s
}

function toKhz(ghz) {
    return Math.round(Number(ghz) * 1000000)
}

function parseReading(text) {
    var r = { cpus: [], temp: null, crit: null, offset: 0 }
    text.split("\n").forEach(function (line) {
        var p = line.trim().split(/\s+/)
        var n = Number(p[1])
        if (p[0] === "freq")
            r.cpus.push({ cur: n, top: Number(p[2]), low: Number(p[3]) })
        else if (p[0] === "temp")
            r.temp = r.temp === null ? n / 1000 : Math.max(r.temp, n / 1000)
        else if (p[0] === "crit")
            r.crit = r.crit === null ? n / 1000 : Math.min(r.crit, n / 1000)
        else if (p[0] === "offset")
            r.offset = Math.max(r.offset, n)
    })
    return r
}

function ceiling(r) {
    return Math.max.apply(null, r.cpus.map(function (c) { return c.cur }))
}

// "uncap", a GHz string, "mixed", or "" when nothing was read
function currentState(r) {
    if (!r.cpus.length)
        return ""
    if (r.cpus.every(function (c) { return c.cur >= c.top }))
        return "uncap"
    var cap = ceiling(r)
    var even = r.cpus.every(function (c) { return c.cur === Math.min(cap, c.top) })
    return even ? formatGhz(cap) : "mixed"
}

// What the button shows: the cap the user CHOSE (stored by the app), never the clock. sysfs
// scaling_max_freq also drops when the kernel throttles for heat (2.93 GHz, "mixed" values), so
// reading it back as "the cap" made the badge jump around and left no menu entry ticked.
// The stored choice is trusted unless the CPU's limit is now ABOVE it (reboot reset it, or
// something raised it): the app then re-applies the cap (hold = still trying), and only after it
// gave up is what is really in force shown. "" until the first read.
function shownCap(r, stored, hold) {
    if (!r.cpus.length)
        return ""
    var eff = ceiling(r)
    var top = Math.max.apply(null, r.cpus.map(function (c) { return c.top }))
    if (stored && stored !== "uncap" && toKhz(stored) < top) {
        if (eff <= toKhz(stored) + 10000)
            return formatGhz(toKhz(stored))
        if (hold)
            return formatGhz(toKhz(stored))      // something raised the limit; the app is putting the cap back
        return eff >= top ? "uncap" : formatGhz(eff)
    }
    return "uncap"
}

// Accepts "3.0, 3.2 3.45"; decimals use a dot
function parseSteps(text) {
    var steps = [], invalid = []
    String(text).split(/[\s,;]+/).filter(Boolean).forEach(function (item) {
        if (!/^[0-9](\.[0-9]{1,2})?$/.test(item) || Number(item) < 0.4) {
            invalid.push(item)
            return
        }
        var s = formatGhz(toKhz(item))
        if (steps.indexOf(s) < 0)
            steps.push(s)
    })
    steps.sort(function (a, b) { return a - b })
    return { steps: steps, invalid: invalid }
}

// Drops steps this CPU cannot use
function usableSteps(steps, r) {
    if (!r.cpus.length)
        return steps
    var top = Math.max.apply(null, r.cpus.map(function (c) { return c.top }))
    var low = Math.min.apply(null, r.cpus.map(function (c) { return c.low }))
    return steps.filter(function (s) { return toKhz(s) >= low && toKhz(s) < top })
}

// limit is what to show; trigger is the temperature that counts as a hit
function throttleLimit(r, useCustom, custom) {
    if (useCustom)
        return { limit: custom, trigger: custom, source: "custom" }
    var known = r.crit !== null
    var limit = (known ? r.crit : FALLBACK_LIMIT) - r.offset
    // a throttling CPU hovers just under its limit, so allow 1 degree
    return { limit: limit, trigger: limit - 1, source: known ? "sensor" : "assumed" }
}

// The highest step below the present limit, or null at the bottom
function nextStepDown(r, steps, capGhz) {
    var cap = ceiling(r)
    if (capGhz && capGhz !== "uncap")
        cap = toKhz(capGhz)      // step down from the chosen cap, not from a heat-clamped reading
    var lower = usableSteps(steps, r).filter(function (s) { return toKhz(s) < cap })
    return lower.length ? lower[lower.length - 1] : null
}

// One step back up towards the cap the user picked (top, "uncap" or GHz), or null when there
function nextStepUp(r, steps, capGhz, top) {
    if (!capGhz || capGhz === "uncap")
        return null
    var cur = toKhz(capGhz)
    var limit = top === "uncap" ? Infinity : toKhz(top)
    if (cur >= limit)
        return null
    var higher = usableSteps(steps, r).filter(function (s) { return toKhz(s) > cur && toKhz(s) < limit })
    return higher.length ? higher[0] : top
}

function isHit(r, trigger, now, lastChange, delaySeconds) {
    return r.temp !== null && r.temp >= trigger && now - lastChange >= delaySeconds * 1000
}
