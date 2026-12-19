# The engine library and uni-algo are built outside
# (scripts/cardputer/build.bash).
set(wio_src ${CMAKE_CURRENT_LIST_DIR}/../../wio/src)
set(mruby_dir $ENV{CARDPUTER_MRUBY_BUILD_DIR})
set(unialgo_dir $ENV{CARDPUTER_UNIALGO_LIB_DIR})

idf_component_register(
  SRCS
  cardputer_main.cxx
  cardputer_hal.cxx
  cardputer_lcd.cxx
  cardputer_keys.cxx
  cardputer_sd.cxx
  cardputer_sys.cxx
  cardputer_upload.cxx
  cardputer_cache.cxx
  picture_pack.cxx
  ${wio_src}/wio_game.cxx
  ${wio_src}/wio_image_cache.cxx
  ${wio_src}/wio_msg.cxx
  INCLUDE_DIRS
  ../include
  ${wio_src}
  ../../wio
  ../../../include
  ${mruby_dir}/include
  REQUIRES
  driver
  esp_timer
  fatfs
  sdmmc
  vfs
  esp_partition
  esp_rom)

target_link_directories(${COMPONENT_LIB} PUBLIC ${mruby_dir}/lib ${unialgo_dir})
target_link_libraries(${COMPONENT_LIB} PUBLIC -Wl,--start-group mruby uni-algo
                                              -Wl,--end-group)
target_compile_options(${COMPONENT_LIB} PRIVATE -fno-rtti
                                                -fno-threadsafe-statics)
