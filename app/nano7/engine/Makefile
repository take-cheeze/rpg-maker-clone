# The RPG2000/2003 engine as a relocatable app for the nano7-untethered loader;
# scripts/nano7/engine_build.bash builds the two libraries and runs this.

NANOAPPS    ?= $(error set NANOAPPS to the nano7-untethered nanoapps directory)
MRUBY_BUILD ?= $(error set MRUBY_BUILD to scripts/wio/mrbbc_mruby.bash's directory)
UNIALGO     ?= $(error set UNIALGO to the libuni-algo.a directory)
BUILD       ?= build

ROOT := $(abspath ../../..)
SDK  := $(NANOAPPS)/sdk

CC  := arm-none-eabi-gcc
CXX := arm-none-eabi-g++

# The loader rebases 32-bit words only, hence -mword-relocations everywhere.
ARCH := -mcpu=cortex-a8 -mthumb -mfloat-abi=soft -mword-relocations -fno-pic
# newlib and libstdc++ come from the plain Thumb multilib: its code has no
# movw/movt address pairs, which the v7-a multilib's does.
LIBARCH := -mthumb -mfloat-abi=soft

COMMON := $(ARCH) -O2 -ffunction-sections -fdata-sections -fno-common -I$(SDK) -I.
SDK_CFLAGS := $(COMMON) -fno-builtin -ffreestanding -fno-jump-tables -I$(SDK)/freestanding
APP_CFLAGS := $(COMMON) -std=gnu11
APP_CXXFLAGS := $(COMMON) -std=gnu++17 -fno-exceptions -fno-rtti -fno-threadsafe-statics \
                -fno-use-cxa-atexit -DNANO7_BUILD -DWIO_TERMINAL -DRGSS_WIO_EXTERNAL_HAL \
                -DWIO_GC_STEP_RATIO=200 -DWIO_GC_INTERVAL_RATIO=200 -DWIO_FILE_CACHE_LDB=0 \
                -I$(ROOT)/include -I$(ROOT)/app/wio -I$(ROOT)/app/wio/src -I$(MRUBY_BUILD)/wio/include

SDK_SRCS := hb_surface_input.c hb_touch_mb.c hb_touch.c hb_fs.c hb_heap.c hb_time.c \
            hb_font.c hb_shared.c
OBJS := $(BUILD)/nano7_main.o $(BUILD)/nano7_libc.o $(BUILD)/nano7_malloc.o \
        $(BUILD)/wio_game.o $(BUILD)/wio_msg.o \
        $(SDK_SRCS:%.c=$(BUILD)/sdk/%.o)

libpath = $(shell $(CC) $(LIBARCH) -print-file-name=$(1))
LIBS := $(MRUBY_BUILD)/wio/lib/libmruby.a $(UNIALGO)/libuni-algo.a \
        $(call libpath,libstdc++.a) $(call libpath,libm.a) $(call libpath,libc.a) \
        $(shell $(CC) $(LIBARCH) -print-libgcc-file-name)

vpath %.cxx . $(ROOT)/app/wio/src

all: $(BUILD)/rpg2k.hbapp

$(BUILD)/sdk/%.o: $(SDK)/%.c
	@mkdir -p $(@D)
	$(CC) $(SDK_CFLAGS) -c $< -o $@

$(BUILD)/%.o: %.c nano7_engine.h
	@mkdir -p $(@D)
	$(CC) $(APP_CFLAGS) -c $< -o $@

# Without -fno-builtin, calloc's malloc+memset becomes a call to calloc.
$(BUILD)/nano7_malloc.o: APP_CFLAGS += -fno-builtin

$(BUILD)/%.o: %.cxx nano7_engine.h
	@mkdir -p $(@D)
	$(CXX) $(APP_CXXFLAGS) -c $< -o $@

# Base 0 with relocations kept (-q): pack_hbapp.py turns the ELF into the
# loader's image + rebase table.
$(BUILD)/rpg2k.elf: $(OBJS) $(MRUBY_BUILD)/wio/lib/libmruby.a
	$(CXX) $(ARCH) -nostdlib -Wl,--gc-sections -Wl,--build-id=none -Wl,-q -Wl,--target2=rel \
	  -Wl,-e,payload_entry -Wl,-Ttext,0 -Wl,-Map,$(BUILD)/rpg2k.map \
	  -o $@ $(OBJS) -Wl,--start-group $(LIBS) -Wl,--end-group
	arm-none-eabi-size $@

$(BUILD)/rpg2k.hbapp: $(BUILD)/rpg2k.elf $(ROOT)/scripts/nano7/pack_hbapp.py
	python3 $(ROOT)/scripts/nano7/pack_hbapp.py $< $@ payload_entry

# The same objects under qemu-arm, sim/sim.c standing in for the SDK.
sim: $(BUILD)/rpg2k_sim.elf

$(BUILD)/sim.o: sim/sim.c
	@mkdir -p $(@D)
	$(CC) $(APP_CFLAGS) -c $< -o $@

SIM_OBJS := $(filter-out $(BUILD)/sdk/%,$(OBJS)) $(BUILD)/sim.o
$(BUILD)/rpg2k_sim.elf: $(SIM_OBJS) $(MRUBY_BUILD)/wio/lib/libmruby.a
	$(CXX) $(ARCH) -nostdlib -Wl,--gc-sections -Wl,-e,_start \
	  -o $@ $(SIM_OBJS) -Wl,--start-group $(LIBS) -Wl,--end-group

clean:
	rm -rf $(BUILD)

.PHONY: all sim clean
