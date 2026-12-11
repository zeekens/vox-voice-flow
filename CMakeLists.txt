cmake_minimum_required(VERSION 3.21)
project(vox LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

find_package(Qt6 REQUIRED COMPONENTS Core Gui OpenGL Network Qml Quick QuickControls2 Test)
if(WIN32)
  find_package(Qt6 REQUIRED COMPONENTS Widgets Multimedia ShaderTools Svg)
else()
  find_package(Qt6 QUIET COMPONENTS Widgets Svg)
  find_package(LayerShellQt QUIET)
endif()

# Everything but main.cpp, shared by the app and the tests, so each source
# compiles once and a new file in src/ needs no line here.
file(GLOB vox_sources CONFIGURE_DEPENDS src/*.cpp src/*.h)
list(REMOVE_ITEM vox_sources ${CMAKE_SOURCE_DIR}/src/main.cpp)
if(NOT WIN32)
  list(REMOVE_ITEM vox_sources
    ${CMAKE_SOURCE_DIR}/src/winhotkeys.cpp
    ${CMAKE_SOURCE_DIR}/src/winhotkeys.h
  )
  if(NOT Qt6Widgets_FOUND)
    list(REMOVE_ITEM vox_sources
      ${CMAKE_SOURCE_DIR}/src/wintray.cpp
      ${CMAKE_SOURCE_DIR}/src/wintray.h
    )
  endif()
endif()
add_library(vox_core STATIC ${vox_sources})
target_include_directories(vox_core PUBLIC src)
target_link_libraries(vox_core PUBLIC
  Qt6::Core Qt6::Gui Qt6::OpenGL Qt6::Network Qt6::Qml Qt6::Quick Qt6::QuickControls2)
if(WIN32)
  target_link_libraries(vox_core PUBLIC
    Qt6::Widgets Qt6::Multimedia Qt6::Svg
    user32 dwmapi crypt32 advapi32 shell32 ole32)
  target_compile_definitions(vox_core PUBLIC VOX_HAS_TRAY=1)
else()
  if(Qt6Widgets_FOUND)
    target_link_libraries(vox_core PUBLIC Qt6::Widgets)
    target_compile_definitions(vox_core PUBLIC VOX_HAS_TRAY=1)
  endif()
  if(Qt6Svg_FOUND)
    target_link_libraries(vox_core PUBLIC Qt6::Svg)
  endif()
  if(LayerShellQt_FOUND)
    target_link_libraries(vox_core PUBLIC LayerShellQt::Interface)
    target_compile_definitions(vox_core PUBLIC VOX_HAS_LAYERSHELL=1)
  endif()
endif()
if(MSVC)
  target_compile_options(vox_core PUBLIC /W3 /utf-8 /DNOMINMAX)
else()
  target_compile_options(vox_core PUBLIC -Wall -Wextra)
endif()

add_executable(vox src/main.cpp src/resources.qrc)
target_link_libraries(vox PRIVATE vox_core)
if(WIN32)
  target_sources(vox PRIVATE share/vox.rc)
  set_target_properties(vox PROPERTIES WIN32_EXECUTABLE TRUE)
  if(MSVC)
    target_link_options(vox PRIVATE /ENTRY:mainCRTStartup)
  endif()
endif()

# The tests load the real Main.qml, so they carry the resources too.
enable_testing()
add_executable(vox_tests tests/vox_tests.cpp src/resources.qrc)
target_link_libraries(vox_tests PRIVATE vox_core Qt6::Test)

if(WIN32)
  qt_add_shaders(vox "vox_shaders"
    PREFIX "/shaders"
    BASE "src/shaders"
    FILES src/shaders/storm.frag
  )
  qt_add_shaders(vox_tests "vox_tests_shaders"
    PREFIX "/shaders"
    BASE "src/shaders"
    FILES src/shaders/storm.frag
  )
endif()

add_test(NAME vox_tests COMMAND vox_tests)
set_tests_properties(vox_tests PROPERTIES ENVIRONMENT QT_QPA_PLATFORM=offscreen)
if(WIN32)
  add_test(NAME windows_lightning COMMAND vox_tests glowOverlayLoadsCleanly)
  set_tests_properties(windows_lightning PROPERTIES ENVIRONMENT
    "QT_QPA_PLATFORM=windows;QSG_RHI_BACKEND=d3d11;QSG_RHI_PREFER_SOFTWARE_RENDERER=1")
endif()

# `cmake --install build --prefix ~/.local` puts the app in the launcher
# before it is packaged; a package installs the same files under /usr.
include(GNUInstallDirs)
install(TARGETS vox RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES share/vox.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES share/vox.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)
install(FILES LICENSE DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/vox)
