/*
SPDX-FileCopyrightText: 2026 Samurai OS contributors
SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
*/
#include "terminalitem.h"

#include <KParts/PartLoader>
#include <KParts/ReadOnlyPart>
#include <kde_terminal_interface.h>

#include <QCoreApplication>
#include <QDebug>
#include <QDir>
#include <QFocusEvent>
#include <QKeyEvent>
#include <QMetaObject>
#include <QMouseEvent>
#include <QPointer>
#include <QQuickWindow>
#include <QWidget>
#include <QWindow>

bool SamuraiTerminal::partAvailable()
{
    return KPluginMetaData(QStringLiteral("kf6/parts/konsolepart")).isValid();
}

SamuraiTerminal::SamuraiTerminal(QQuickItem *parent)
    : QQuickItem(parent)
{
    setFlag(ItemAcceptsInputMethod, true);
    setAcceptedMouseButtons(Qt::AllButtons);
    setActiveFocusOnTab(true);
}

SamuraiTerminal::~SamuraiTerminal()
{
    // do not emit exited() while tearing the item down
    if (m_part) {
        disconnect(m_part, &QObject::destroyed, this, nullptr);
        detachWidget();
        delete m_part;
    }
}

QString SamuraiTerminal::command() const
{
    return m_command;
}

void SamuraiTerminal::setCommand(const QString &command)
{
    if (m_command == command) {
        return;
    }
    m_command = command;
    Q_EMIT commandChanged();
}

QString SamuraiTerminal::workingDirectory() const
{
    return m_workingDirectory;
}

void SamuraiTerminal::setWorkingDirectory(const QString &directory)
{
    if (m_workingDirectory == directory) {
        return;
    }
    m_workingDirectory = directory;
    Q_EMIT workingDirectoryChanged();
}

bool SamuraiTerminal::running() const
{
    return m_started;
}

static QString resolvePath(const QString &path)
{
    QString result = path;
    if (result.startsWith(QLatin1Char('~'))) {
        result.prepend(QDir::homePath());
    }
    return result;
}

void SamuraiTerminal::start()
{
    if (m_part || !partAvailable()) {
        if (!partAvailable()) {
            qWarning() << "samurai-desktop: konsolepart is not installed";
        }
        return;
    }

    const KPluginMetaData metadata(QStringLiteral("kf6/parts/konsolepart"));
    auto result = KParts::PartLoader::instantiatePart<KParts::ReadOnlyPart>(metadata, nullptr, this);
    if (!result.plugin) {
        qWarning() << "samurai-desktop: konsolepart failed to load:" << result.errorString;
        return;
    }
    m_part = result.plugin;
    m_partWidget = m_part->widget();
    if (!m_partWidget) {
        qWarning() << "samurai-desktop: konsolepart has no widget";
        delete m_part;
        m_part = nullptr;
        return;
    }

    if (auto *interface = qobject_cast<TerminalInterface *>(m_part)) {
        const QString directory = resolvePath(m_workingDirectory.isEmpty()
                                                  ? QDir::homePath()
                                                  : m_workingDirectory);
        if (m_command.isEmpty()) {
            interface->showShellInDir(directory);
        } else {
            // startProgram() cannot set the working directory, so cd first;
            // -l keeps the login environment (user PATH additions).
            const QString shell = qEnvironmentVariable("SHELL", QStringLiteral("/bin/sh"));
            QString command = resolvePath(m_command);
            command.replace(QLatin1Char('\''), QLatin1String("'\\''"));
            interface->startProgram(shell,
                                    {shell, QStringLiteral("-lic"),
                                     QStringLiteral("cd '%1' && exec %2").arg(directory, command)});
        }
    } else {
        qWarning() << "samurai-desktop: konsolepart lacks TerminalInterface";
    }

    // see eventFilter(): hide the widget before Qt decides whether to quit
    QCoreApplication::instance()->installEventFilter(this);

    connect(m_part, &QObject::destroyed, this, [this]() {
        QCoreApplication::instance()->removeEventFilter(this);
        detachWidget();
        m_part = nullptr;
        m_started = false;
        Q_EMIT runningChanged();
        Q_EMIT exited();
    });

    m_started = true;
    Q_EMIT runningChanged();

    if (window()) {
        embedWidget();
    }
}

void SamuraiTerminal::shutdown()
{
    QCoreApplication::instance()->removeEventFilter(this);
    detachWidget();
    if (m_part) {
        disconnect(m_part, &QObject::destroyed, this, nullptr);
        delete m_part;
        m_part = nullptr;
        m_started = false;
        Q_EMIT runningChanged();
    }
}

QWidget *SamuraiTerminal::terminalDisplay() const
{
    if (!m_partWidget) {
        return nullptr;
    }
    for (auto *child : m_partWidget->findChildren<QWidget *>()) {
        if (QString::fromUtf8(child->metaObject()->className()).contains(
                QLatin1String("TerminalDisplay"))) {
            return child;
        }
    }
    return m_partWidget;
}

void SamuraiTerminal::embedWidget()
{
    if (!m_partWidget || !window() || m_embeddedWindow) {
        return;
    }
    m_partWidget->winId();   // force the platform window into existence
    QWindow *widgetWindow = m_partWidget->windowHandle();
    if (!widgetWindow) {
        qWarning() << "samurai-desktop: terminal widget has no window handle";
        return;
    }
    widgetWindow->setParent(window());
    m_embeddedWindow = widgetWindow;
    syncWidgetGeometry();
    if (isVisible()) {
        m_partWidget->show();
        forceActiveFocus(Qt::OtherFocusReason);
    }
}

void SamuraiTerminal::detachWidget()
{
    if (m_embeddedWindow) {
        m_embeddedWindow->setParent(nullptr);
        m_embeddedWindow = nullptr;
    }
    if (m_partWidget) {
        m_partWidget->hide();
    }
    m_termDisplay = nullptr;
}

void SamuraiTerminal::syncWidgetGeometry()
{
    if (!m_embeddedWindow || !window()) {
        return;
    }
    const QPointF scenePosition = mapToScene(QPointF(0, 0));
    m_embeddedWindow->setGeometry(QRect(scenePosition.toPoint(),
                                        QSize(int(width()), int(height()))));
}

void SamuraiTerminal::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    syncWidgetGeometry();
}

void SamuraiTerminal::itemChange(ItemChange change, const ItemChangeData &data)
{
    QQuickItem::itemChange(change, data);
    if (change == ItemSceneChange) {
        if (!data.window) {
            detachWidget();
        } else if (m_started) {
            if (m_embeddedWindow) {
                // the window object changed: re-parent under the new one
                m_embeddedWindow->setParent(data.window);
                syncWidgetGeometry();
            } else {
                embedWidget();
            }
        }
    } else if (change == ItemVisibleHasChanged && m_partWidget) {
        // tab switching (StackLayout hides the inactive items): show/hide so
        // an inactive session's surface cannot sit on top of the active one
        if (data.boolValue) {
            m_partWidget->show();
            syncWidgetGeometry();
            forceActiveFocus(Qt::OtherFocusReason);
            m_termDisplay = terminalDisplay();
        } else {
            m_partWidget->hide();
        }
    }
}

void SamuraiTerminal::keyPressEvent(QKeyEvent *event)
{
    forwardKey(event);
}

void SamuraiTerminal::keyReleaseEvent(QKeyEvent *event)
{
    forwardKey(event);
}

void SamuraiTerminal::forwardKey(QKeyEvent *event)
{
    if (!m_termDisplay) {
        m_termDisplay = terminalDisplay();
    }
    if (!m_termDisplay) {
        QQuickItem::keyPressEvent(event);
        return;
    }
    auto *clone = new QKeyEvent(event->type(), event->key(), event->modifiers(), event->text(),
                                event->isAutoRepeat(), event->count());
    QCoreApplication::postEvent(m_termDisplay, clone);
    event->accept();
}

void SamuraiTerminal::focusInEvent(QFocusEvent *event)
{
    QQuickItem::focusInEvent(event);
    if (!m_termDisplay) {
        m_termDisplay = terminalDisplay();
    }
    if (m_termDisplay) {
        QFocusEvent focusIn(QEvent::FocusIn, Qt::OtherFocusReason);
        QCoreApplication::sendEvent(m_termDisplay, &focusIn);
    }
}

void SamuraiTerminal::mousePressEvent(QMouseEvent *event)
{
    forceActiveFocus(Qt::MouseFocusReason);
    event->accept();
}

bool SamuraiTerminal::eventFilter(QObject *watched, QEvent *event)
{
    if (event->type() == QEvent::Quit && watched == QCoreApplication::instance()) {
        // On QEvent::Quit Qt closes every visible top-level widget; ours is no
        // longer top-level (it lives under the QQuickWindow) and a refused
        // close would block plasmashell's logout. Hiding is enough and the
        // quit carries on.
        if (m_partWidget) {
            m_partWidget->hide();
        }
        return false;
    }
    return QQuickItem::eventFilter(watched, event);
}

#include "moc_terminalitem.cpp"
