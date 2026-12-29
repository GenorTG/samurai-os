// SPDX-FileCopyrightText: 2026 Samurai OS contributors
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Suffix that makes a command of Plasma's "executable" engine run again. The engine's
// consumers keep a property for every source name ever seen and rebuild their meta object
// for each new one, so names must come from a small set: a time stamp there froze the
// desktop for seconds after some hours (2026-12-29).
.pragma library
var last = 0
function next() { last = (last + 1) % 16; return last }
