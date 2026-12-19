// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Where an embedded app's menu goes (xdg_positioner rules; Qt's compositor applies none of them).
// All coordinates are relative to the parent's window geometry.
.pragma library

// One axis. anchor and gravity are -1 (left/top), 0 (centre) or 1 (right/bottom).
function axis(start, length, anchor, gravity, offset, size, lo, hi, flip, resize) {
    function at(s) { return start + length * (s * anchor + 1) / 2 + size * (s * gravity - 1) / 2 + s * offset }
    function fits(p) { return p >= lo && p + size <= hi }
    let p = at(1)
    if (!fits(p) && flip && fits(at(-1))) p = at(-1)
    // slide even when the app did not ask: a menu past the widget's edge is invisible
    if (!fits(p)) p = Math.max(lo, Math.min(p, hi - size))
    if (resize && size > hi - lo) size = hi - lo
    return [Math.round(p), Math.round(size)]
}

// rule: {anchorRect, size, offset, anchorX, anchorY, gravityX, gravityY, flipX, flipY, resizeX, resizeY}
function place(rule, bounds) {
    const a = rule.anchorRect
    const x = axis(a.x, a.width, rule.anchorX, rule.gravityX, rule.offset.x, rule.size.width,
                   bounds.x, bounds.x + bounds.width, rule.flipX, rule.resizeX)
    const y = axis(a.y, a.height, rule.anchorY, rule.gravityY, rule.offset.y, rule.size.height,
                   bounds.y, bounds.y + bounds.height, rule.flipY, rule.resizeY)
    return { x: x[0], y: y[0], width: x[1], height: y[1] }
}
