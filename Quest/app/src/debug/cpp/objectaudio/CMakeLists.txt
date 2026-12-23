# The object-audio spike's native code (debug builds only; see
# ../../../../main/cpp/CMakeLists.txt). On a desktop it also builds the golden
# tests' tools (Quest/native-tests/objectaudio/run.sh).
cmake_minimum_required(VERSION 3.22.1)
if(NOT DEFINED PROJECT_NAME)
    project(objaudio_host LANGUAGES C CXX)
    set(CMAKE_CXX_STANDARD 17)
endif()
get_filename_component(QUEST "${CMAKE_CURRENT_SOURCE_DIR}/../../../../.." ABSOLUTE)
set(DEPS "${QUEST}/downloads")
if(NOT EXISTS "${DEPS}/steamaudio/include/phonon.h")
    message(WARNING "Object-audio spike left out: run Quest/objectaudio/fetch-deps.sh")
    return()
endif()

# A debug APK still needs optimised audio code.
set(CMAKE_C_FLAGS_DEBUG "-O3 -g")
set(CMAKE_CXX_FLAGS_DEBUG "-O3 -g")
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)
set(BUILD_SHARED_LIBS OFF)
foreach(option BUILD_CXXLIBS BUILD_PROGRAMS BUILD_EXAMPLES BUILD_TESTING BUILD_DOCS INSTALL_MANPAGES WITH_OGG
               OPUS_BUILD_TESTING OPUS_BUILD_PROGRAMS)
    set(${option} OFF)
endforeach()
add_subdirectory("${DEPS}/flac-1.5.0" flac EXCLUDE_FROM_ALL)
add_subdirectory("${DEPS}/opus-1.5.2" opus EXCLUDE_FROM_ALL)

add_library(phonon SHARED IMPORTED)
if(ANDROID)
    set(PHONON "${DEPS}/steamaudio/lib/android-armv8/libphonon.so")
else()
    set(PHONON "${DEPS}/steamaudio/lib/osx/libphonon.dylib")
endif()
set_target_properties(phonon PROPERTIES IMPORTED_LOCATION "${PHONON}" IMPORTED_NO_SONAME TRUE
                      INTERFACE_INCLUDE_DIRECTORIES "${DEPS}/steamaudio/include")

add_library(objaudio_core STATIC codec.cpp store.cpp mixer.cpp)
target_include_directories(objaudio_core PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(objaudio_core PUBLIC phonon PRIVATE FLAC opus)

if(ANDROID)
    add_library(convolution_objaudio SHARED engine_android.cpp)
    target_compile_options(convolution_objaudio PRIVATE -Wall -Wextra)
    target_link_libraries(convolution_objaudio objaudio_core aaudio log)
    # AGP doesn't package an imported library here; it takes what is in the output folder.
    add_custom_command(TARGET convolution_objaudio POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${PHONON}" "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}/libphonon.so")
else()
    set(TESTS "${QUEST}/native-tests/objectaudio")
    add_executable(objaudio_decode "${TESTS}/decode_tool.cpp")
    target_link_libraries(objaudio_decode objaudio_core)
    add_executable(objaudio_test "${TESTS}/test_objaudio.cpp")
    target_link_libraries(objaudio_test objaudio_core FLAC)
endif()
