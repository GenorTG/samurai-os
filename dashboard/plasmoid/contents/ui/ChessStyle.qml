/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Colours and glyphs of the move classifications (board badge, move list, review), the
same visual language as chess.com: teal Brilliant, blue Great, green Best ... red Blunder.
*/
import QtQuick

QtObject {
    function classColor(c) {
        return ({ Brilliant: "#1baca6", Great: "#5c8bb0", Best: "#81b64c", Excellent: "#81b64c",
                  Good: "#77915f", Book: "#a88865", Inaccuracy: "#f7c631", Mistake: "#e58f2a",
                  Blunder: "#ca3431", Miss: "#ee6b55" })[c] || "#888888"
    }
    function classGlyph(c) {
        return ({ Brilliant: "!!", Great: "!", Best: "★", Excellent: "✔", Good: "✓",
                  Book: "▤", Inaccuracy: "?!", Mistake: "?", Blunder: "??", Miss: "✕" })[c] || ""
    }
    readonly property var order: ["Brilliant", "Great", "Best", "Excellent", "Good", "Book",
                                  "Inaccuracy", "Mistake", "Miss", "Blunder"]
}
