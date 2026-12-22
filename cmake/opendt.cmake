# OpenDT (github.com/MaxSignal/OpenDT, MIT): the RPG Tsukuru Dante98 and Dante98
# II engines src/dante98.cxx runs. Its engine sources only: its own
# CMakeLists.txt defines targets as generic as `core` and looks for its own SDL.
set(OPENDT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/3rd/opendt)
file(
  GLOB
  opendt_sources
  CONFIGURE_DEPENDS
  ${OPENDT_DIR}/src/core/*.cpp
  ${OPENDT_DIR}/src/music/*.cpp
  ${OPENDT_DIR}/src/d1/*.cpp
  ${OPENDT_DIR}/src/d2/*.cpp)
add_library(
  opendt STATIC EXCLUDE_FROM_ALL
  ${opendt_sources}
  ${OPENDT_DIR}/src/app/games.cpp
  ${OPENDT_DIR}/third_party/ymfm/src/ymfm_adpcm.cpp
  ${OPENDT_DIR}/third_party/ymfm/src/ymfm_misc.cpp
  ${OPENDT_DIR}/third_party/ymfm/src/ymfm_opn.cpp
  ${OPENDT_DIR}/third_party/ymfm/src/ymfm_ssg.cpp)
target_include_directories(opendt PUBLIC ${OPENDT_DIR}/src)
target_include_directories(opendt PRIVATE ${OPENDT_DIR}/third_party/ymfm/src)
target_compile_features(opendt PUBLIC cxx_std_17)
find_package(Threads REQUIRED)
target_link_libraries(opendt PUBLIC Threads::Threads)
