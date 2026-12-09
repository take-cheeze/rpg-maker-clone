# frozen_string_literal: true

# Extends the K210 linker script's `ram` region from 6MB to 8MB by folding in the KPU's 2MB "AI RAM" bank
# (AI_RAM_BASE_ADDR 0x80600000 in the SDK's platform.h), which sits right after it and which no firmware here
# uses. `_heap_end = _ram_end`, so this is what bounds newlib's heap; on a real Amigo the free heap grows by
# exactly 2MB. Run by patch_kendryte_ram_size.py (the PlatformIO pre-script) with framework-maixduino's dir.
#
#   ruby app/maix/patch_kendryte_ram_size.rb FRAMEWORK_DIR

MARKER = 'LENGTH = (8 * 1024 * 1024)'
OLD = 'ram (wxa!ri) : ORIGIN = 0x80000000, LENGTH = (6 * 1024 * 1024)'
NEW = 'ram (wxa!ri) : ORIGIN = 0x80000000, LENGTH = (8 * 1024 * 1024)'

ld_path = File.join(ARGV.fetch(0), 'cores', 'arduino', 'kendryte-standalone-sdk', 'lds', 'kendryte.ld')
exit unless File.file?(ld_path)

content = File.binread(ld_path)
exit if content.include?(MARKER) # already patched

abort "kendryte.ld's `ram` region line not found -- framework version changed?" unless content.include?(OLD)

File.binwrite(ld_path, content.sub(OLD) { NEW })
