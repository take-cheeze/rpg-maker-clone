# The engine library and uni-algo are built outside
# (scripts/cardputer/build.bash). The Cardputer's game sources are shared; the
# board's keys and LCD bring-up are this directory's (c5_keys.cxx replaces
# cardputer_keys.cxx).
set(card_src ${CMAKE_CURRENT_LIST_DIR}/../../cardputer/src)
set(m5_src ${CMAKE_CURRENT_LIST_DIR}/../../m5core/src)
set(wio_src ${CMAKE_CURRENT_LIST_DIR}/../../wio/src)
set(mruby_dir $ENV{CARDPUTER_MRUBY_BUILD_DIR})
set(unialgo_dir $ENV{CARDPUTER_UNIALGO_LIB_DIR})

idf_component_register(
  SRCS
  ${card_src}/cardputer_main.cxx
  ${card_src}/cardputer_hal.cxx
  ${card_src}/cardputer_lcd.cxx
  c5_keys.cxx
  c5_board.cxx
  ${m5_src}/m5core_audio.cxx
  ${m5_src}/midi_synth.cxx
  ${card_src}/cardputer_sd.cxx
  ${card_src}/cardputer_sys.cxx
  ${card_src}/cardputer_upload.cxx
  ${card_src}/cardputer_cache.cxx
  ${card_src}/picture_pack.cxx
  ${wio_src}/wio_game.cxx
  ${wio_src}/wio_image_cache.cxx
  ${wio_src}/wio_msg.cxx
  INCLUDE_DIRS
  ${CMAKE_CURRENT_LIST_DIR}
  ../../cardputer/include
  ${card_src}
  ${wio_src}
  ${m5_src}
  ../../wio
  ../../../include
  ${mruby_dir}/include
  REQUIRES
  driver
  esp_driver_i2s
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
# The synth runs for every note of every sample.
set_source_files_properties(${m5_src}/midi_synth.cxx PROPERTIES COMPILE_OPTIONS
                                                                -O2)
