// Headings: Shippori Mincho, headings only (body text stays IBM Plex Sans).
import QtQuick
import QtQuick.Controls as QQC2

QQC2.Label {
    property int level: 2   // 1 page title, 2 section, 3 card

    color: Washi.ink
    font.family: Washi.displayFamily
    font.weight: Font.Bold
    font.pixelSize: level <= 1 ? Washi.textH1 : level === 2 ? Washi.textH2 : Washi.textH3
    wrapMode: Text.Wrap
}
