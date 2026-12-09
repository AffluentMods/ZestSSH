cmake_minimum_required(VERSION 3.14)
project(updating LANGUAGES CXX)

# zestssh_updating.exe: the window shown while an update installs after
# "Update and restart" (updating.cpp). It shares the starting window with the
# app (../runner/starting_window.cpp) and loads nothing of Flutter: the app
# copies it, with the C++ runtime beside it, out of the install folder before
# the setup replaces that folder.
add_executable(zestssh_updating WIN32
  "updating.cpp"
  "../runner/starting_window.cpp"
  "updating.rc"
  "updating.exe.manifest"
)
apply_standard_settings(zestssh_updating)
target_compile_definitions(zestssh_updating PRIVATE "NOMINMAX")
target_include_directories(zestssh_updating PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../runner")
target_link_libraries(zestssh_updating PRIVATE "dwmapi.lib" "shcore.lib")
