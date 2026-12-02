// A section title inside a page: small, bold, muted, with room above so groups read as groups.
import QtQuick

PlainLabel {
    font.bold: true
    font.pointSize: Theme.fsSection
    color: Theme.muted
    topPadding: Theme.s3
    bottomPadding: 0
}
