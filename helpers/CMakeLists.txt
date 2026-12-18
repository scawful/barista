# Helpers CMakeLists.txt
# Builds every native helper into one multi-call binary, barista-core.
# Each helper name is a symlink to it, so callers keep using bin/<helper>.

# Helpers that only need POSIX and build on any host.
set(BARISTA_CORE_PORTABLE_SOURCES
  clock_widget.c
  file_lock.c
  menu_action.cpp
  perf_clock.c
  popup_anchor.c
  popup_hover.c
  space_manager.c
  submenu_hover.c
)
set(BARISTA_CORE_PORTABLE_HELPERS
  clock_widget
  file_lock
  menu_action
  perf_clock
  popup_anchor
  popup_hover
  space_manager
  submenu_hover
)

# Helpers that use macOS frameworks.
set(BARISTA_CORE_DARWIN_SOURCES
  popup_manager.c
  system_info_widget.c
  widget_manager.c
  runtime_context_helper.m
  space_visual_helper.m
  volume_popup_helper.m
)
set(BARISTA_CORE_DARWIN_HELPERS
  popup_manager
  popup_switch
  system_info_widget
  system_info_popup_helper
  widget_manager
  runtime_context_helper
  space_visual_helper
  volume_popup_helper
)

set(BARISTA_CORE_SOURCES barista_core.c ${BARISTA_CORE_PORTABLE_SOURCES})
set(BARISTA_CORE_HELPERS ${BARISTA_CORE_PORTABLE_HELPERS})
if(APPLE)
  list(APPEND BARISTA_CORE_SOURCES ${BARISTA_CORE_DARWIN_SOURCES})
  list(APPEND BARISTA_CORE_HELPERS ${BARISTA_CORE_DARWIN_HELPERS})
endif()
set(BARISTA_CORE_HELPERS ${BARISTA_CORE_HELPERS} PARENT_SCOPE)

add_executable(barista-core ${BARISTA_CORE_SOURCES})
target_compile_definitions(barista-core PRIVATE
  BARISTA_CORE_MULTICALL
  BARISTA_CORE_VERSION="${PROJECT_VERSION}"
)
set_target_properties(barista-core PROPERTIES
  LINKER_LANGUAGE CXX
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin
)

if(APPLE)
  set_source_files_properties(
    runtime_context_helper.m
    space_visual_helper.m
    volume_popup_helper.m
    PROPERTIES COMPILE_OPTIONS "-fobjc-arc"
  )
  find_library(COREFOUNDATION_LIB CoreFoundation)
  find_library(IOKIT_LIB IOKit)
  find_library(SYSTEMCONFIGURATION_LIB SystemConfiguration)
  find_library(COREAUDIO_LIB CoreAudio)
  find_library(AUDIOTOOLBOX_LIB AudioToolbox)
  find_library(COCOA_LIB Cocoa)
  find_library(FOUNDATION_LIB Foundation)
  target_link_libraries(barista-core PRIVATE
    ${COREFOUNDATION_LIB}
    ${IOKIT_LIB}
    ${SYSTEMCONFIGURATION_LIB}
    ${COREAUDIO_LIB}
    ${AUDIOTOOLBOX_LIB}
    ${COCOA_LIB}
    ${FOUNDATION_LIB}
    pthread
  )
endif()

# build/bin/<helper> -> barista-core
foreach(HELPER ${BARISTA_CORE_HELPERS})
  add_custom_command(TARGET barista-core POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E rm -f ${CMAKE_BINARY_DIR}/bin/${HELPER}
    COMMAND ${CMAKE_COMMAND} -E create_symlink barista-core ${CMAKE_BINARY_DIR}/bin/${HELPER}
    VERBATIM
  )
endforeach()

install(TARGETS barista-core RUNTIME DESTINATION bin)
foreach(HELPER ${BARISTA_CORE_HELPERS})
  install(CODE "
    file(REMOVE \"\$ENV{DESTDIR}\${CMAKE_INSTALL_PREFIX}/bin/${HELPER}\")
    file(CREATE_LINK barista-core \"\$ENV{DESTDIR}\${CMAKE_INSTALL_PREFIX}/bin/${HELPER}\" SYMBOLIC)
  ")
endforeach()
