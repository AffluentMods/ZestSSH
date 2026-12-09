cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "crash_report.cpp"
  "d3d11_driver_threads.cpp"
  "flutter_window.cpp"
  "key_grab.cpp"
  "main.cpp"
  "monitor_span.cpp"
  "pointer_hold.cpp"
  "screen_texture.cpp"
  "screen_texture_marks.cpp"
  "single_instance.cpp"
  "starting_window.cpp"
  "utils.cpp"
  "view_windows.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Local crash reports (crash_report.h): the deliberate crash a test asks for
# with --zest-crash-test is compiled into Debug builds only, never a release.
target_compile_definitions(${BINARY_NAME} PRIVATE "$<$<CONFIG:Debug>:ZEST_CRASH_TEST_TRIGGER>")

# Symbols for crash reports: a release's PDB, kept with the release's symbols
# and never shipped. It is written outside the folder the installer and the
# MSIX take files from (build/windows/x64/runner-symbols/<config>), the exe
# names only its file name (/PDBALTPATH: written out, since a % in a link
# option does not reach the linker intact through MSBuild), and /OPT:REF and
# /OPT:ICF keep the code what it is without /DEBUG.
target_compile_options(${BINARY_NAME} PRIVATE "$<$<CONFIG:Release>:/Zi>")
target_link_options(${BINARY_NAME} PRIVATE
  "$<$<CONFIG:Release>:/DEBUG:FULL>"
  "$<$<CONFIG:Release>:/OPT:REF>"
  "$<$<CONFIG:Release>:/OPT:ICF>"
  "$<$<CONFIG:Release>:/PDBALTPATH:${BINARY_NAME}.pdb>")
set_target_properties(${BINARY_NAME} PROPERTIES
  PDB_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/runner-symbols")

# The exe exports two symbols (the graphics drivers' high performance GPU
# hints, main.cpp), so the linker also writes an import library and an export
# file, which name the build folder. They are written outside the folder the
# installer and the MSIX take files from (build/windows/x64/runner-implib/<config>).
set_target_properties(${BINARY_NAME} PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/runner-implib")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
# SetWindowSubclass / DefSubclassProc for the injected-key repair.
target_link_libraries(${BINARY_NAME} PRIVATE "comctl32.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Manually add plugin include directories for plugins with C API headers
# (fixes speech_to_text_windows beta build issue)
if(EXISTS "${CMAKE_SOURCE_DIR}/flutter/ephemeral/.plugin_symlinks/speech_to_text_windows/windows/include")
  target_include_directories(${BINARY_NAME} PRIVATE
    "${CMAKE_SOURCE_DIR}/flutter/ephemeral/.plugin_symlinks/speech_to_text_windows/windows/include")
endif()

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
