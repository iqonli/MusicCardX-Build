cmake_minimum_required(VERSION 3.22.1)
project(mcx_font LANGUAGES C CXX)
include(FetchContent)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
foreach(dep ZLIB BZIP2 PNG HARFBUZZ BROTLI)
  set(FT_DISABLE_${dep} ON CACHE BOOL "" FORCE)
endforeach()
# Pin the exact upstream FreeType 2.13.3 source commit.
FetchContent_Declare(freetype
  GIT_REPOSITORY https://github.com/freetype/freetype.git
  GIT_TAG 42608f77f20749dd6ddc9e0536788eaad70ea4b5
  GIT_PROGRESS TRUE)
FetchContent_MakeAvailable(freetype)
add_library(mcx_font SHARED font_outline.cpp)
target_compile_features(mcx_font PRIVATE cxx_std_17)
target_compile_options(mcx_font PRIVATE -fvisibility=hidden)
target_link_libraries(mcx_font PRIVATE freetype)
