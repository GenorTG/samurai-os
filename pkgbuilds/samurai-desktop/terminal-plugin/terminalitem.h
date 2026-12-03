/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
*/
#pragma once

#include <QPointer>
#include <QQuickItem>

class QEvent;
class QKeyEvent;
class QQuickWindow;
class QWidget;
class QWindow;

namespace KParts {
class ReadOnlyPart;
}

/**
 * SamuraiTerminal: a QML item that embeds Konsole's KPart (the real terminal
 * component Konsole itself uses) into the Plasma scene. The part's native
 * widget window is reparented under the item's QQuickWindow and kept in
 * place by hand — the same approach the KDE "terminal on the desktop"
 * widgets use, because Qt cannot mix QWidget and Qt Quick trees directly.
 *
 * QML: `SamuraiTerminal { command: "ssh host" }`, then `start()`.
 * A `partAvailable` property tells the tile whether Konsole's part is
 * installed; without it the tile must open a real Konsole window instead
 * of drawing a fake terminal.
 */
class SamuraiTerminal : public QQuickItem {
    Q_OBJECT
    QML_ELEMENT
    /// program to run in the session ("" = the login shell in the home dir)
    Q_PROPERTY(QString command READ command WRITE setCommand NOTIFY commandChanged)
    Q_PROPERTY(QString workingDirectory READ workingDirectory WRITE setWorkingDirectory
                   NOTIFY workingDirectoryChanged)
    Q_PROPERTY(bool running READ running NOTIFY runningChanged)
    /// true when the konsolepart KPart is installed on this system
    Q_PROPERTY(bool partAvailable READ partAvailable CONSTANT)
public:
    explicit SamuraiTerminal(QQuickItem *parent = nullptr);
    ~SamuraiTerminal() override;

    [[nodiscard]] QString command() const;
    void setCommand(const QString &command);
    [[nodiscard]] QString workingDirectory() const;
    void setWorkingDirectory(const QString &directory);
    [[nodiscard]] bool running() const;
    static bool partAvailable();

    Q_INVOKABLE void start();
    Q_INVOKABLE void shutdown();

Q_SIGNALS:
    void commandChanged();
    void workingDirectoryChanged();
    void runningChanged();
    /// the session ended (shell exited); the tile may close the tab
    void exited();

protected:
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    void itemChange(ItemChange change, const ItemChangeData &data) override;
    void keyPressEvent(QKeyEvent *event) override;
    void keyReleaseEvent(QKeyEvent *event) override;
    void focusInEvent(QFocusEvent *event) override;
    void mousePressEvent(QMouseEvent *event) override;
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    void embedWidget();
    void detachWidget();
    void syncWidgetGeometry();
    QWidget *terminalDisplay() const;
    void forwardKey(QKeyEvent *event);

    QPointer<KParts::ReadOnlyPart> m_part;
    QPointer<QWidget> m_partWidget;
    QPointer<QWidget> m_termDisplay;
    QPointer<QWindow> m_embeddedWindow;
    QString m_command;
    QString m_workingDirectory;
    bool m_started = false;
};
