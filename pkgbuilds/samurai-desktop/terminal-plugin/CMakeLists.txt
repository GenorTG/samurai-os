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

# a shared-library QML module whose backing library IS the plugin (the
# Kirigami shape). With the default split (library + separate plugin target)
# the module's embedded resource went into the uninstalled library and the
# qmldir's `prefer :/...` pointed at nothing: the engine failed the import
# silently and every tile lost its terminal (found 2026-12-04).
qt_add_library(samurai_terminal_plugin MODULE)
qt_add_qml_module(samurai_terminal_plugin
    URI org.samurai.desktop.terminal
    VERSION 1.0
    SOURCES terminalitem.cpp terminalitem.h
    PLUGIN_TARGET samurai_terminal_plugin
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal
)
target_link_libraries(samurai_terminal_plugin PRIVATE Qt6::Quick KF6::Parts)

# the generated qmldir carries `prefer :/org/samurai/desktop/terminal/`, but a
# sources-only module's resource does not contain the qmldir itself: the engine
# then refuses the disk-based qmldir and the import fails silently (rc 2,
# "Did not load any objects"). Strip the line at install time so both makepkg
# ($pkgdir) and DESTDIR staging ship the directory-based qmldir.
# the QML engine only dlopens `lib<name>.so`: qt_add_qml_module names the
# plugin artefact without the lib prefix, and the import then fails with
# 'plugin "samurai_terminal_plugin" not found' even though the file is there
# (proven 2026-12-04: with a lib-prefixed copy the plugin loads)
install(FILES ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal/samurai_terminal_plugin.so
        RENAME libsamurai_terminal_plugin.so
        DESTINATION ${SAMURAI_QMLDIR_REL}/org/samurai/desktop/terminal)
install(CODE "
    file(CHMOD \"\$ENV{DESTDIR}\${CMAKE_INSTALL_PREFIX}/${SAMURAI_QMLDIR_REL}/org/samurai/desktop/terminal/libsamurai_terminal_plugin.so\"
         PERMISSIONS OWNER_READ OWNER_WRITE GROUP_READ WORLD_READ WORLD_EXECUTE)
")
install(FILES ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal/qmldir
              ${CMAKE_BINARY_DIR}/org/samurai/desktop/terminal/samurai_terminal_plugin.qmltypes
        DESTINATION ${SAMURAI_QMLDIR_REL}/org/samurai/desktop/terminal)
install(CODE "
    set(_d \"\$ENV{DESTDIR}\${CMAKE_INSTALL_PREFIX}/${SAMURAI_QMLDIR_REL}/org/samurai/desktop/terminal/qmldir\")
    if(EXISTS \"\$_d\")
        file(READ \"\$_d\" _q)
        string(REGEX REPLACE \"prefer [^\n]*\" \"\" _q \"\${_q}\")
        file(WRITE \"\$_d\" \"\${_q}\")
    endif()
")
