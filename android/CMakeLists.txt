project(NitroMedia)
cmake_minimum_required(VERSION 3.9.0)

set (PACKAGE_NAME NitroMedia)
set (CMAKE_VERBOSE_MAKEFILE ON)
set (CMAKE_CXX_STANDARD 20)

# ---------------------------------------------------------------------------
# NitroMedia: Nitro bindings
# ---------------------------------------------------------------------------
add_library(${PACKAGE_NAME} SHARED
        src/main/cpp/cpp-adapter.cpp
)

# Add Nitrogen specs :)
include(${CMAKE_SOURCE_DIR}/../nitrogen/generated/android/NitroMedia+autolinking.cmake)

# Set up local includes
include_directories(
        "src/main/cpp"
        "../cpp"
)

find_library(LOG_LIB log)

# Link all libraries together
target_link_libraries(
        ${PACKAGE_NAME}
        ${LOG_LIB}
        android                                   # <-- Android core
)

# ---------------------------------------------------------------------------
# Optional MP3 encoder: LAME 3.100 (LGPL), vendored in ../cpp/lame.
#
# OFF by default. Gradle passes -DNITRO_MEDIA_MP3=ON only when the app sets
# NitroMedia_enableMp3=true. With it OFF, no LAME file is compiled and no
# LAME code is in the APK.
#
# When ON, LAME is built as its own shared library (libnitromedialame.so) so
# it stays separately replaceable.
# ---------------------------------------------------------------------------
option(NITRO_MEDIA_MP3 "Build the LAME MP3 encoder (LGPL)" OFF)

if (NITRO_MEDIA_MP3)
  set (LAME_DIR ${CMAKE_SOURCE_DIR}/../cpp/lame)

  add_library(nitromedialame SHARED
          ${LAME_DIR}/libmp3lame/VbrTag.c
          ${LAME_DIR}/libmp3lame/bitstream.c
          ${LAME_DIR}/libmp3lame/encoder.c
          ${LAME_DIR}/libmp3lame/fft.c
          ${LAME_DIR}/libmp3lame/gain_analysis.c
          ${LAME_DIR}/libmp3lame/id3tag.c
          ${LAME_DIR}/libmp3lame/lame.c
          ${LAME_DIR}/libmp3lame/mpglib_interface.c
          ${LAME_DIR}/libmp3lame/newmdct.c
          ${LAME_DIR}/libmp3lame/presets.c
          ${LAME_DIR}/libmp3lame/psymodel.c
          ${LAME_DIR}/libmp3lame/quantize.c
          ${LAME_DIR}/libmp3lame/quantize_pvt.c
          ${LAME_DIR}/libmp3lame/reservoir.c
          ${LAME_DIR}/libmp3lame/set_get.c
          ${LAME_DIR}/libmp3lame/tables.c
          ${LAME_DIR}/libmp3lame/takehiro.c
          ${LAME_DIR}/libmp3lame/util.c
          ${LAME_DIR}/libmp3lame/vbrquantize.c
          ${LAME_DIR}/libmp3lame/version.c
  )
  target_include_directories(nitromedialame
          PUBLIC ${LAME_DIR}/include
          PRIVATE ${LAME_DIR} ${LAME_DIR}/libmp3lame
  )
  target_compile_definitions(nitromedialame PRIVATE HAVE_CONFIG_H)
  # Third-party code: optimise, and keep its warnings out of our build log.
  target_compile_options(nitromedialame PRIVATE -O2 -w)
  target_link_libraries(nitromedialame m)

  # JNI bridge for com.margelo.nitro.media.LameEncoder
  target_sources(${PACKAGE_NAME} PRIVATE src/main/cpp/LameEncoderJni.cpp)
  target_link_libraries(${PACKAGE_NAME} nitromedialame)
endif()
