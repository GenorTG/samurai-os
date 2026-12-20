cmake_minimum_required(VERSION 3.24)
project(samurai-toolbox-gui VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

option(SAMURAI_GUI_DEVTOOLS "Test build: --cli, --pkexec and --grab options" OFF)
# toolbox: Samurai Toolbox (samurai-toolbox-gui); migrate: Samurai Migrate, the standalone
# migration wizard for any Arch-based KDE system (samurai-migrate package, no-install tarball)
set(SAMURAI_APP "toolbox" CACHE STRING "toolbox | migrate")

# Washi look (docs: Smart Knife DESIGN.md): the token singleton, the styled controls and the bundled
# SIL OFL fonts (licences beside them) and brand mark
set(washi_controls
    qml/components/WBusy.qml qml/components/WButton.qml qml/components/WCheck.qml
    qml/components/WField.qml qml/components/WFrame.qml qml/components/WHeading.qml
    qml/components/WLabel.qml qml/components/WNotice.qml qml/components/WRadio.qml
    qml/components/Badge.qml)
set(washi_assets
    qml/components/assets/ibm-plex-sans.woff2 qml/components/assets/shippori-mincho-700.woff2
    qml/components/assets/smart-samurai-icon.svg)
set(washi_files ${washi_controls} ${washi_assets})
set_source_files_properties(qml/components/Washi.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

find_package(Qt6 6.7 REQUIRED COMPONENTS Core Gui Widgets Network Qml Quick QuickControls2)
qt_standard_project_setup(REQUIRES 6.7)
include(GNUInstallDirs)

# the privileged operation table: shared by the app (display, early refusal) and the root helper
add_library(samurai-operations STATIC common/operations.cpp)

if(SAMURAI_APP STREQUAL "migrate")
    qt_add_executable(samurai-migrate migrate/main.cpp src/backend.cpp src/logmodel.cpp)
    set(migrate_qml
        migrate/MigrateApp.qml
        qml/components/Washi.qml
        ${washi_files}
        qml/components/Card.qml
        qml/components/ConfirmDialog.qml
        qml/components/LogPanel.qml
        qml/components/Plain.qml
        qml/components/PageBody.qml
        qml/pages/MigratePage.qml
    )
    foreach(file IN LISTS migrate_qml)
        get_filename_component(name ${file} NAME)
        set_source_files_properties(${file} PROPERTIES QT_RESOURCE_ALIAS ${name})
    endforeach()
    qt_add_qml_module(samurai-migrate
        URI org.samurai.migrate
        VERSION 1.0
        NO_PLUGIN
        QML_FILES ${migrate_qml}
    )
    target_link_libraries(samurai-migrate PRIVATE
        samurai-operations Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Network Qt6::Qml Qt6::Quick
        Qt6::QuickControls2)
    # root helper: migrate-* verbs only, runs the `samurai` beside itself
    add_executable(migrate-helper helper/main.cpp)
    target_link_libraries(migrate-helper PRIVATE samurai-operations)
    target_compile_definitions(migrate-helper PRIVATE SAMURAI_CLI_BESIDE=1
        SAMURAI_VERB_PREFIX="migrate-")
    set_target_properties(migrate-helper PROPERTIES AUTOMOC OFF)
    install(TARGETS samurai-migrate RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
    install(TARGETS migrate-helper RUNTIME DESTINATION ${CMAKE_INSTALL_PREFIX}/lib/samurai-migrate)
    install(FILES data/org.samurai.migrate.policy DESTINATION ${CMAKE_INSTALL_DATADIR}/polkit-1/actions)
    install(FILES data/samurai-migrate.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
    return()
endif()

qt_add_executable(samurai-toolbox src/main.cpp src/backend.cpp src/logmodel.cpp)
set(qml_files
    qml/Main.qml
    qml/components/Washi.qml
    ${washi_files}
    qml/components/Card.qml
    qml/components/ActionRow.qml
    qml/components/ConfirmDialog.qml
    qml/components/LogPanel.qml
    qml/components/Plain.qml
    qml/components/PageBody.qml
    qml/pages/OverviewPage.qml
    qml/pages/HealthPage.qml
    qml/pages/AppsPage.qml
    qml/pages/CleanupPage.qml
    qml/pages/MaintenancePage.qml
    qml/pages/PerformancePage.qml
    qml/pages/ServicesPage.qml
    qml/pages/NetworkPage.qml
    qml/pages/TailscalePage.qml
    qml/pages/DesktopPage.qml
    qml/pages/KernelsPage.qml
    qml/pages/UpdatesPage.qml
    qml/pages/SnapshotsPage.qml
    qml/pages/DiagnosticsPage.qml
    qml/pages/HardwarePage.qml
    qml/pages/WebPage.qml
    qml/pages/WelcomePage.qml
    qml/pages/MigratePage.qml
)
# one flat module: every file can name every other one without per-directory imports
foreach(file IN LISTS qml_files)
    get_filename_component(name ${file} NAME)
    set_source_files_properties(${file} PROPERTIES QT_RESOURCE_ALIAS ${name})
endforeach()
qt_add_qml_module(samurai-toolbox
    URI org.samurai.toolbox
    VERSION 1.0
    NO_PLUGIN
    QML_FILES ${qml_files}
)
target_link_libraries(samurai-toolbox PRIVATE
    samurai-operations Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Network Qt6::Qml Qt6::Quick
    Qt6::QuickControls2)
if(SAMURAI_GUI_DEVTOOLS)
    target_compile_definitions(samurai-toolbox PRIVATE SAMURAI_GUI_DEVTOOLS)
endif()

# runs as root through pkexec: no Qt, only the standard library
add_executable(gui-helper helper/main.cpp)
target_link_libraries(gui-helper PRIVATE samurai-operations)
set_target_properties(gui-helper PROPERTIES AUTOMOC OFF)

install(TARGETS samurai-toolbox RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
# the polkit policy names this exact path
install(TARGETS gui-helper RUNTIME DESTINATION ${CMAKE_INSTALL_PREFIX}/lib/samurai)
install(FILES data/org.samurai.toolbox.policy DESTINATION ${CMAKE_INSTALL_DATADIR}/polkit-1/actions)
install(FILES data/samurai-toolbox.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
# the welcome window, once per user (samurai welcome --autostart records that it ran)
install(FILES data/samurai-welcome.desktop DESTINATION /etc/xdg/autostart)
