/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

Chess sounds, loaded by ChessPane through a Loader: if QtMultimedia is missing only the
sounds go quiet; a failed import inside ChessPane itself would take the whole desktop
down (one QML error replaces it with an error page).
*/
import QtQuick
import QtMultimedia

Item {
    id: snd
    // SoundEffect is no Item: `parent` is undefined inside it, so paths go through the id
    readonly property string dir: Qt.resolvedUrl("../images/chess/sounds/")
    SoundEffect { id: mv; source: snd.dir + "move.wav"; volume: 0.6 }
    SoundEffect { id: cap; source: snd.dir + "capture.wav"; volume: 0.6 }
    SoundEffect { id: chk; source: snd.dir + "check.wav"; volume: 0.5 }
    SoundEffect { id: end; source: snd.dir + "end.wav"; volume: 0.5 }
    SoundEffect { id: bad; source: snd.dir + "illegal.wav"; volume: 0.5 }
    function play(kind) {
        ({ move: mv, capture: cap, check: chk, end: end, illegal: bad })[kind].play()
    }
}
