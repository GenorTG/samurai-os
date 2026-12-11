// Samurai Migrate: the standalone migration wizard for any Arch-based KDE system
// (docs/MIGRATION.md). The window is MigratePage.qml; every decision and every write is made by
// the `samurai` CLI shipped beside it (scan, answers, fetch + verify, stick writer).
//
// Layout, the same installed or unpacked:  <prefix>/bin/samurai-migrate
//                                           <prefix>/lib/samurai-migrate/{samurai,migrate-helper}
// As a user it elevates only the stick write and the root scan (pkexec + migrate-helper).
// Started as root (sudo / pkexec) it runs the CLI directly and finds the user's display itself.
#include <QApplication>
#include <QCommandLineParser>
#include <QDir>
#include <QFileInfo>
#include <QIcon>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QQmlApplicationEngine>
#include <QQmlNetworkAccessManagerFactory>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>

#include <cstdlib>
#include <dirent.h>
#include <pwd.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

#include "../src/backend.hpp"

namespace {

class NoNetwork : public QNetworkAccessManager
{
public:
    using QNetworkAccessManager::QNetworkAccessManager;

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &, QIODevice *) override
    {
        return QNetworkAccessManager::createRequest(op, QNetworkRequest(QUrl()), nullptr);
    }
};

class NoNetworkFactory : public QQmlNetworkAccessManagerFactory
{
public:
    QNetworkAccessManager *create(QObject *parent) override { return new NoNetwork(parent); }
};

/// The uid that started us through sudo or pkexec, 0 when none.
uid_t invokingUid()
{
    for (const char *var : {"SUDO_UID", "PKEXEC_UID"}) {
        const char *v = std::getenv(var);
        if (v && *v) {
            char *end = nullptr;
            const unsigned long uid = std::strtoul(v, &end, 10);
            if (end && *end == '\0' && uid > 0 && uid < 0x7fffffff) {
                return static_cast<uid_t>(uid);
            }
        }
    }
    return 0;
}

/// Root GUI: sudo and pkexec drop WAYLAND_DISPLAY/DISPLAY. Point Qt at the invoking user's
/// session (its Wayland socket, or X with its Xauthority) before QApplication opens a display.
void adoptUserDisplay()
{
    if (geteuid() != 0 || std::getenv("WAYLAND_DISPLAY") || std::getenv("DISPLAY")) {
        return;
    }
    const uid_t uid = invokingUid();
    if (uid == 0) {
        return;
    }
    const std::string runtime = "/run/user/" + std::to_string(uid);
    struct stat st{};
    if (stat(runtime.c_str(), &st) == 0 && st.st_uid == uid) {
        setenv("XDG_RUNTIME_DIR", runtime.c_str(), 0);
        if (DIR *d = opendir(runtime.c_str())) {
            std::string socket;
            while (const dirent *e = readdir(d)) {
                const std::string name = e->d_name;
                if (name.rfind("wayland-", 0) == 0 && name.find('.') == std::string::npos
                    && (socket.empty() || name < socket)) {
                    socket = name;
                }
            }
            closedir(d);
            if (!socket.empty()) {
                setenv("WAYLAND_DISPLAY", socket.c_str(), 1);
                return;
            }
        }
    }
    // X11 session: the first display, with the user's cookie
    setenv("DISPLAY", ":0", 1);
    if (const passwd *pw = getpwuid(uid); pw && pw->pw_dir && !std::getenv("XAUTHORITY")) {
        const std::string xauth = std::string(pw->pw_dir) + "/.Xauthority";
        setenv("XAUTHORITY", xauth.c_str(), 1);
    }
}

}  // namespace

int main(int argc, char **argv)
{
    adoptUserDisplay();
    QApplication app(argc, argv);
    QApplication::setApplicationName(QStringLiteral("samurai-migrate"));
    QApplication::setApplicationDisplayName(QStringLiteral("Samurai Migrate"));
    QApplication::setDesktopFileName(QStringLiteral("samurai-migrate"));
    QApplication::setWindowIcon(QIcon::fromTheme(QStringLiteral("drive-removable-media")));
    if (qEnvironmentVariableIsEmpty("QT_QUICK_CONTROLS_STYLE")) {
        QQuickStyle::setStyle(QStringLiteral("org.kde.desktop"));
    }

    QCommandLineParser parser;
    parser.setApplicationDescription(
        QStringLiteral("Prepare a USB stick that moves this system to Samurai OS"));
    parser.addHelpOption();
    // tests: save a screenshot of the window to this file after `--grab-after` ms, then quit
    const QCommandLineOption grab(QStringLiteral("grab"), QStringLiteral("Screenshot file."),
                                  QStringLiteral("png"));
    const QCommandLineOption grabAfter(QStringLiteral("grab-after"), {}, QStringLiteral("ms"),
                                       QStringLiteral("4000"));
    // tests and screenshots: open on this wizard step once the scan has answered
    const QCommandLineOption step(QStringLiteral("step"), {}, QStringLiteral("n"),
                                  QStringLiteral("0"));
    // screenshots: items open on their per-entry ticks
    const QCommandLineOption openEntries(QStringLiteral("open-entries"));
    parser.addOptions({grab, grabAfter, step, openEntries});
    parser.process(app);

    // the CLI and the helper live beside the binary: /usr/lib/samurai-migrate or the unpacked folder
    const QDir lib(QApplication::applicationDirPath()
                   + QStringLiteral("/../lib/samurai-migrate"));
    Backend::Programs programs;
    programs.cli = QFileInfo(lib.filePath(QStringLiteral("samurai"))).canonicalFilePath();
    programs.helper = QFileInfo(lib.filePath(QStringLiteral("migrate-helper"))).canonicalFilePath();
    programs.direct = geteuid() == 0;
    if (programs.cli.isEmpty()) {
        qCritical("samurai-migrate: %s/samurai is missing", qPrintable(lib.absolutePath()));
        return 1;
    }

    Backend backend(programs);
    qmlRegisterSingletonInstance("org.samurai.backend", 1, 0, "Backend", &backend);

    NoNetworkFactory noNetwork;
    QQmlApplicationEngine engine;
    engine.setNetworkAccessManagerFactory(&noNetwork);
    engine.setInitialProperties({{QStringLiteral("runningAsRoot"), programs.direct},
                                 {QStringLiteral("startStep"), parser.value(step).toInt()},
                                 {QStringLiteral("openEntries"), parser.isSet(openEntries)}});
    engine.loadFromModule("org.samurai.migrate", "MigrateApp");
    if (engine.rootObjects().isEmpty()) {
        return 1;
    }
    if (parser.isSet(grab)) {
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
        const QString file = parser.value(grab);
        QTimer::singleShot(parser.value(grabAfter).toInt(), &app, [window, file] {
            const bool ok = window && window->grabWindow().save(file);
            QCoreApplication::exit(ok ? 0 : 1);
        });
    }
    return QApplication::exec();
}
