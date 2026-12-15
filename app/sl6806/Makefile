# The SL6806 game firmware's link (scripts/sl6806/build.bash runs it after building the libmruby):
#   make MRUBY_BUILD_DIR=<build>/wio UNIALGO_DIR=<dir> SL6806_DIR=3rd/sl6806 [GAME_DIR=<game>] [BUILD_DIR=<out>]
# MRBBC=1 links the mrbbc libmruby (scripts/wio/mrbbc_mruby.bash) instead of the bc2cpp one.
# writes BUILD_DIR/sl6806_game.elf, its two halves (payload.bin for the RAM window, xip.bin for flash offset 0x10000)
# and, with GAME_DIR, game.bin: the game image the firmware reads at xip.bin's end.

ROOT        := $(abspath ../..)
SL6806_DIR  ?= $(ROOT)/3rd/sl6806
BUILD_DIR   ?= build
PREFIX      ?= arm-none-eabi-
CC          := $(PREFIX)gcc
CXX         := $(PREFIX)g++
OBJCOPY     := $(PREFIX)objcopy
SIZE        := $(PREFIX)size
F_CPU       ?= 64000000

CORE        := $(SL6806_DIR)/cores/sl6806
VARIANT     := $(SL6806_DIR)/variants/p20_player

# The framework's core less its syscalls.c and cxx_support.cpp: src/sl6806_syscalls.cxx and wio_game.cxx's
# operator new stand in for them.
CORE_C   := wiring_time.c wiring_digital.c wiring_extra.c hal_gpio.c sl6806_console.c sl6806_padctl.c \
            sl6806_lcdc.c sl6806_adc.c sl6806_module.c sl6806_pwm.c sl6806_regfile.c sl6806_hwinit.c \
            sl6806_usbcdc.c sl6806_sd.c sl6806_fat.c startup_payload.c gfx/Framebuffer.c gfx/font5x7.c gfx/LcdBus.c
CORE_CXX := main.cpp Print.cpp Stream.cpp WString.cpp HardwareSerial.cpp gfx/Display.cpp
APP_SRC  := src/sl6806_game_main.cxx src/sl6806_hal.cxx src/sl6806_sd.cxx src/sl6806_syscalls.cxx src/sl6806_update.cxx src/sl6806_profile.cxx src/sl6806_flash.cxx \
            src/sl6806_image_cache.cxx ../wio/src/wio_image_cache.cxx src/sl6806_touch.c src/sl6806_xip_open.c \
            ../wio/src/wio_game.cxx ../wio/src/wio_game_rom.cxx ../wio/src/wio_msg.cxx

ARCH     := -mcpu=cortex-m4 -mthumb -mfpu=fpv4-sp-d16 -mfloat-abi=hard
OPT      := -Os -ffunction-sections -fdata-sections -fno-common -g
# Default: the log on the player's own USB serial port (RUN_MODE usb). DEV=1: poll mode, one engine step per
# monitor poll, the boot ROM's USB kept (src/sl6806_game_main.cxx). Build it into its own
# BUILD_DIR: the objects do not track the flags.
DEV      ?= 0
ifeq ($(DEV),1)
RUN_DEFS := -DSL6806_RUN_MODE=2 -DSL6806_DEV=1
else
# CONSOLE_SIZE: the framework's 64 KiB log ring is the monitor's; USB serial has a ring of its own, so the heap gets it.
RUN_DEFS := -DSL6806_RUN_MODE=3 -DSL6806_DEV=0 -DSL6806_CONSOLE_SIZE=4096
endif
DEFS     := -DF_CPU=$(F_CPU)UL -DSL6806=1 -DSL6806_BUILD_PAYLOAD=1 -DSL6806_BUILD_FIRMWARE=0 $(RUN_DEFS)
# The libmruby's (build_config.rb's wio stanza): they size mrb_state, which sl6806_game_main.cxx checks at boot.
MRB_DEFS := -DWIO_TERMINAL -DRGSS_WIO_EXTERNAL_HAL -DMRB_USE_CUSTOM_RO_DATA_P -DMRB_LINK_TIME_RO_DATA_P -DMRB_NO_FLOAT -DMRB_NO_PRESYM_NAMES -DMRB_ROM_CLASS_GRAPH \
            -DMRB_GRAY_STACK_SIZE=256 -DMRB_METHOD_CACHE_SIZE=64 -DMRB_ROWS_CACHE_SIZE=16 \
            -DWIO_GC_STEP_RATIO=1000 -DWIO_GC_INTERVAL_RATIO=110
MRBBC    ?= 0
# The mrbbc libmruby's include/ is mruby_compat's: no 3rd/mruby headers.
MRUBY_INC := $(if $(filter 1,$(MRBBC)),,-I$(ROOT)/3rd/mruby/include)
INCS     := -I$(CORE) -I$(VARIANT) -Isrc -I../wio/src -I../wio -I$(ROOT)/include $(MRUBY_INC) \
            -I$(MRUBY_BUILD_DIR)/include
CFLAGS   := $(ARCH) $(OPT) $(DEFS) $(INCS) -std=gnu11
CXXFLAGS := $(ARCH) $(OPT) $(DEFS) $(INCS) -std=gnu++17 -fno-exceptions -fno-rtti -fno-threadsafe-statics \
            -fno-use-cxa-atexit
# RUBY_ENTRY: a Ruby raise is a C++ throw through wio_game.cxx's mrb_protect_error bodies.
APP_CXXFLAGS := $(CXXFLAGS) $(MRB_DEFS) -DWIO_SD=1 -funwind-tables
# PROFILE_HZ=500: the sampling profiler (src/sl6806_profile.cxx), "[PROF]" lines for scripts/wio/profile_report.rb.
# Build it into its own BUILD_DIR: the objects do not track the flags.
ifneq ($(PROFILE_HZ),)
APP_CXXFLAGS += -DWIO_PROFILE_HZ=$(PROFILE_HZ)
endif
# -ffunction-sections reaches the LTO partitions only from the link line, and HOT_RAM picks functions by section.
LDFLAGS  := $(ARCH) -ffunction-sections -fdata-sections -Tsl6806.ld -nostartfiles -Wl,--gc-sections -Wl,-Map=$(BUILD_DIR)/sl6806_game.map \
            -Wl,--print-memory-usage
# The mrbbc world keeps Floats, and its natives format them with printf.
ifeq ($(MRBBC),1)
LDFLAGS  += -Wl,-u,_printf_float
endif
LIBS     := $(wildcard $(MRUBY_BUILD_DIR)/lib/rom_graph.o) -L$(MRUBY_BUILD_DIR)/lib -L$(UNIALGO_DIR) \
            -Wl,--start-group -lmruby -luni-algo -lstdc++ -lsupc++ -lm -lc -lgcc -Wl,--end-group

OBJ := $(BUILD_DIR)/obj
OBJS := $(addprefix $(OBJ)/core/,$(CORE_C:.c=.o) $(CORE_CXX:.cpp=.o)) \
        $(patsubst $(VARIANT)/%.c,$(OBJ)/variant/%.o,$(wildcard $(VARIANT)/*.c)) \
        $(addprefix $(OBJ)/app/,$(notdir $(addsuffix .o,$(basename $(APP_SRC)))))

vpath %.cxx src ../wio/src
vpath %.c src

ELF := $(BUILD_DIR)/sl6806_game.elf

.PHONY: all clean
all: $(BUILD_DIR)/payload.bin $(BUILD_DIR)/xip.bin $(if $(GAME_DIR),$(BUILD_DIR)/game.bin)

$(OBJ)/core/%.o: $(CORE)/%.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@
$(OBJ)/core/%.o: $(CORE)/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@
$(OBJ)/variant/%.o: $(VARIANT)/%.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@
$(OBJ)/app/%.o: %.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@
$(OBJ)/app/%.o: %.cxx
	@mkdir -p $(dir $@)
	$(CXX) $(APP_CXXFLAGS) -c $< -o $@

# HOT_RAM (sl6806.ld): the Wio's list of hot functions, as input-section patterns, with the suffixes LTO gives the
# copies it makes (name.lto_priv.0, name.isra.0).
# HOT_SWAP: and the framework's USB callback with what it calls, so it is neither in the flash an upload rewrites nor
# in the payload bytes an upload replaces.
HOT_SWAP_OBJS := startup_payload sl6806_console wiring_time main
# SD_FIFO: and the SD driver, whose drain loop has to keep up with the card's FIFO; from the flash it falls behind and the
# block never arrives.
# The panel's bus and controller driver and the keys' and touch panel's reads run every frame: from the flash they took
# a quarter of it, and a full redraw 2 s.
RAM_CORE_OBJS := $(HOT_SWAP_OBJS) sl6806_sd sl6806_fat sl6806_usbcdc sl6806_padctl sl6806_adc gfx/LcdBus sl6806_lcdc
# UPDATE: sl6806_update runs while the flash is erased and programmed, so none of it may be fetched from there.
RAM_APP_OBJS  := sl6806_update sl6806_flash sl6806_hal sl6806_touch sl6806_profile
# and the library code those call: millis()'s 64-bit division, and the USB driver's memcpy.
RAM_LIB_OBJS  := libgcc.a:_aeabi_uldivmod.o libgcc.a:_udivmoddi4.o libc.a:libc_a-memcpy.o
# MRBBC_HOT: and the mrbbc world's hot Ruby functions, numbered per build (scripts/wio/mrbbc_names.rb).
MRBBC_HOT := $(if $(filter 1,$(MRBBC)),$(wildcard $(MRUBY_BUILD_DIR)/qspi_xip_hot_mrbbc.txt))
$(BUILD_DIR)/ramtext.ld: ../wio/qspi_xip_hot.txt ram_hot.txt $(MRBBC_HOT) Makefile
	@mkdir -p $(dir $@)
	awk '$$1 == "internal" { g = $$2; printf "*(.text.%s .text.%s.* .text.hot.%s .text.hot.%s.* .text.unlikely.%s)\n", g, g, g, g, g }' ../wio/qspi_xip_hot.txt ram_hot.txt $(MRBBC_HOT) > $@
	for o in $(RAM_CORE_OBJS); do echo "*core/$$o.o(.text .text.* .rodata .rodata.*)" >> $@; done
	for o in $(RAM_APP_OBJS); do echo "*app/$$o.o(.text .text.* .rodata .rodata.*)" >> $@; done
	for o in $(RAM_LIB_OBJS); do echo "*$$o(.text .text.*)" >> $@; done
	@# GCC's switch tables: a hot function's table read from the flash costs it an SPI read a call (pixel_size).
	echo "*(.rodata.CSWTCH.*)" >> $@

$(ELF): $(OBJS) sl6806.ld $(BUILD_DIR)/ramtext.ld $(MRUBY_BUILD_DIR)/lib/libmruby.a
	$(CXX) $(LDFLAGS) -L$(BUILD_DIR) $(OBJS) $(LIBS) -o $@
	$(SIZE) -A $@ | grep -E '^\.(payload|data|bss|text|ARM)'

$(BUILD_DIR)/payload.bin: $(ELF)
	$(OBJCOPY) -O binary -j .payload -j .data $< $@
$(BUILD_DIR)/xip.bin: $(ELF)
	$(OBJCOPY) -O binary -j .text -j .ARM.extab -j .ARM.exidx -j .ramtext $< $@

# The kanji face the libmruby leaves out of its own image (build_config.rb, SHINONOME_GOTHIC_SD_FILE).
ifeq ($(MRBBC),1)
GOTHIC ?= $(MRUBY_BUILD_DIR)/../mrbbc/gen_rgss/gothic.bin
else
GOTHIC ?= $(MRUBY_BUILD_DIR)/mrbgems/mruby-rgss/gothic.bin
endif

# The game image, padded to whole 4 KiB sectors, with the room the flash has left after the code. CXX: the image
# decoder it builds runs here, and make exports its own CXX over the environment's.
HOST_CXX ?= c++
$(BUILD_DIR)/game.bin: $(BUILD_DIR)/xip.bin $(ROOT)/scripts/wio/game_rom.rb
	CXX=$(HOST_CXX) ruby $(ROOT)/scripts/wio/game_rom.rb $@ $(GAME_DIR) \
	  $(if $(wildcard $(GOTHIC)),--add $(GOTHIC):/gothic.bin) \
	  --limit $$(( 0x3E9000 - ($$(stat -c %s $(BUILD_DIR)/xip.bin) + 4095) / 4096 * 4096 ))

clean:
	rm -rf $(BUILD_DIR)
