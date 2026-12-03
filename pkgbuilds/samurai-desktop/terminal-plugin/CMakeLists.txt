cmake_minimum_required(VERSION 3.24)
project(samurai-terminal-plugin LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(ECM REQUIRED NO_MODULE)
set(CMAKE_MODULE_PATH ${ECM_MODULE_PATH} ${CMAKE_MODULE_PATH})
include(KDEInstallDirs)
include(KDECMakeSettings)

find_package(Qt6 REQUIRED COMPONENTS Quick Qml)
find_package(KF6 REQUIRED COMPONENTS Parts)

# install into Qt's import path (Arch: /usr/lib/qt6/qml), not ECM's guess
set(SAMURAI_QMLDIR "${QT6_INSTALL_QML}")
if(SAMURAI_QMLDIR STREQUAL "")
    message(FATAL_ERROR "QT6_INSTALL_QML is empty — cannot find Qt's QML import path")
endif()
# destination must be relative to the install prefix so DESTDIR (makepkg's
# $pkgdir) works; Qt reports the dir relative on some versions, absolute on others
if(IS_ABSOLUTE "${SAMURAI_QMLDIR}")
    file(RELATIVE_PATH SAMURAI_QMLDIR_REL "${CMAKE_INSTALL_PREFIX}" "${SAMURAI_QMLDIR}")
else()
    set(SAMURAI_QMLDIR_REL "${SAMURAI_QMLDIR}")
endif()

qt_standard_project_setup()

# a shared-library QML module: the backing plugin carries the registered
# SamuraiTerminal type; qmldir + plugin are installed into the QML import
# path, like Kirigami and the other Plasma-facing modules ship
qt_add_qml_module(samurai_terminal_plugin
    URI org.samurai.desktop.terminal
    VERSION 1.0
    SOURCES terminalitem.cpp terminalitem.h
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal
)
target_link_libraries(samurai_terminal_plugin PUBLIC Qt6::Quick KF6::Parts)
target_link_libraries(samurai_terminal_pluginplugin PRIVATE Qt6::Quick KF6::Parts)

install(TARGETS samurai_terminal_pluginplugin
        DESTINATION ${SAMURAI_QMLDIR_REL}/org/samurai/desktop/terminal)
install(FILES ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal/qmldir
              ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal/samurai_terminal_plugin.qmltypes
        DESTINATION ${SAMURAI_QMLDIR_REL}/org/samurai/desktop/terminal)
