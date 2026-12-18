#!/usr/bin/env ruby
# frozen_string_literal: true

# QSPI_XIP's work for app/wio/qspi_xip.py, the PlatformIO hook that runs the cold code from the external QSPI flash.
#   qspi_xip.rb ldscript BUILD_DIR [RAM_LENGTH]  writes BUILD_DIR/qspi_xip.ld and its three INCLUDE fragments
#   qspi_xip.rb image FIRMWARE.elf OBJCOPY       writes FIRMWARE_qspi.bin (header filled in) and the header into the ELF
#   qspi_xip.rb sections                         the sections the internal-flash image leaves out, one per line
require 'open3'
require 'zlib'
require_relative 'wio_elf'

module QspiXip
  QSPI_START = 0x0400_0000
  QSPI_END = 0x0440_0000
  MAGIC = 0x5049_5857 # WIO_QSPI_MAGIC (app/wio/src/wio_qspi.h)
  HEADER_SIZE = 32
  BLOCK = 256
  # Everything qspi_xip.ld places in QSPI.
  QSPI_SECTIONS = %w[.qspi_header .qspi_text .qspi_rodata .ARM.extab .ARM.exidx].freeze
  LIBMRUBY = ['*.ltrans.o', '*libmruby.a:*'].freeze
  # Objects that go to QSPI whole: the microSD card's FAT driver (app/wio/wio_sd.py builds it there), which runs only
  # while a game file is opened or read, and the QSPI cache (app/wio/src/wio_image_cache*.cxx), which runs when a
  # bitmap or file is fetched; its flash writes are QSPI_WRITE's, which stay internal.
  # What no traced frame runs and no frame before the window opens does: libm's pow, fmod, sqrt and argument reduction,
  # newlib's strtod, scanf, fclose, fseeko, setvbuf and strerror, and the C++
  # runtime's exception personality and type_info, whose unwind index is in QSPI too. newlib's float formatting
  # (dtoa, mprec), strtoul, fflush and stdio's init stay internal: constructors and operator new's out-of-memory stop
  # print through them.
  COLD_OBJECTS = (['*/wio_sd/*.o', '*/src/wio_image_cache*.o', '*/src/wio_msg*.o'] +
                  %w[e_pow w_pow e_fmod w_fmod e_sqrt e_rem_pio2 k_rem_pio2 ef_rem_pio2 kf_rem_pio2 kf_cos kf_sin].map { |m| "*libm.a:libm_a-#{m}.o" } +
                  %w[nano-svfscanf nano-vfscanf_i fclose gdtoa-gethex gdtoa-hexnan setvbuf strerror strtod fseeko refill].map { |m| "*libc_nano.a:libc_a-#{m}.o" } +
                  %w[eh_personality eh_catch class_type_info eh_arm tree].map { |m| "*libstdc++_nano.a:#{m}.o" }).freeze
  # wio_game.cxx is not in the LTO unit, so the placement file's globs miss its copy of mruby_compat's presym table and
  # names (18 KB). It runs only once the window is open (qspi_xip_check.rb).
  COLD_RODATA = ['*/src/wio_game.cxx.o(.rodata.str1.1 .rodata.nfcx_presym_names)'].freeze
  HERE = File.expand_path('../../app/wio', __dir__)
  # A pinned function stays internal whatever GCC's guess about it, and so do its string literals, which
  # -fdata-sections names after it. `data` pins read-only data to internal flash the way `internal` pins functions.
  FORMS = { 'internal' => ['.text.%s', '.text.hot.%s', '.text.unlikely.%s', '.rodata.%s.str1.*'],
            'data' => ['.rodata.%s'], 'text' => ['.text.%s'], 'rodata' => ['.rodata.%s'] }.freeze
  # Only libmruby's code moves (its LTO unit, or its members with WIO_LTO=0): the Arduino core, the USB stack, the
  # LCD driver and newlib stay internal whatever their names.
  FILES = { 'internal' => ['*'], 'data' => ['*'], 'text' => LIBMRUBY, 'rodata' => LIBMRUBY }.freeze

  module_function

  # [where, glob] per line of a placement file: `internal`, `text`, `rodata` or `data`, then an ld section glob.
  def patterns(path)
    File.readlines(path).each_with_index.filter_map do |line, i|
      line = line.split('#', 2)[0].strip
      next if line.empty?

      where, _, glob = line.partition(' ')
      glob = glob.strip
      unless %w[internal text rodata data].include?(where) && !glob.empty? && !glob.include?(' ')
        abort "qspi_xip: #{path}:#{i + 1}: expected `internal|text|rodata|data GLOB`"
      end
      [where, glob]
    end
  end

  def write_fragments(build)
    rules = patterns(File.join(HERE, 'qspi_xip_placement.txt'))
    # WIO_QSPI_HOT=0: no profile-chosen pins or cold functions, the build scripts/wio/qspi_xip_hot.rb picks them from.
    hot = ENV['WIO_QSPI_HOT'] != '0'
    rules += patterns(File.join(HERE, 'qspi_xip_hot.txt')).map { |_, g| ['internal', g] } if hot
    rules += patterns(File.join(HERE, 'qspi_xip_cold.txt')) if hot
    # mrbbc functions and outlined sequences are numbered per build.
    mrbbc_hot = File.join(ENV.fetch('WIO_MRUBY_BUILD_DIR', ''), 'qspi_xip_hot_mrbbc.txt')
    rules += patterns(mrbbc_hot) if ENV['WIO_MRUBY_BUILD_DIR'] && File.file?(mrbbc_hot)
    %w[internal text rodata].each do |where|
      kinds = where == 'internal' ? %w[internal data] : [where]
      lines = rules.select { |w, _| kinds.include?(w) }.flat_map do |w, g|
        FILES[w].map { |f| "#{f}(#{FORMS[w].map { |p| format(p, g) }.join(' ')})" }
      end
      lines += COLD_OBJECTS.map { |o| "#{o}(.#{where} .#{where}.*)" } unless where == 'internal'
      lines += COLD_RODATA if where == 'rodata'
      File.write(File.join(build, "qspi_xip_#{where}.ld"), "#{lines.join("\n")}\n")
    end
  end

  def write_ldscript(build, ram)
    text = File.read(File.join(HERE, 'qspi_xip.ld'))
    unless ram.to_s.empty?
      re = /(RAM \(rwx\) : ORIGIN = 0x20000000, LENGTH = )0x[0-9a-fA-F]+/
      abort 'qspi_xip: qspi_xip.ld has no single RAM line to widen' unless text.scan(re).size == 1
      text = text.sub(re) { "#{::Regexp.last_match(1)}#{ram}" }
    end
    File.write(File.join(build, 'qspi_xip.ld'), text)
  end

  # A step coprime with +blocks+, near its golden section, so consecutive blocks are far apart.
  def stride(blocks)
    return blocks == 2 ? 1 : 0 if blocks < 3

    s = [1, (blocks * 0.618).to_i].max
    s += 1 until s.gcd(blocks) == 1
    s
  end

  def crc(payload, stride)
    blocks = (payload.bytesize + BLOCK - 1) / BLOCK
    (0...blocks).reduce(0) { |c, i| Zlib.crc32(payload.byteslice(i * stride % blocks * BLOCK, BLOCK), c) }
  end

  def image(elf_path, objcopy)
    elf = WioElf.new(elf_path)
    placed = elf.sections.values.select do |s|
      s.addr >= QSPI_START && s.addr < QSPI_END && s.type != 8 && s.size.positive? # not NOBITS
    end
    placed = placed.sort_by { |s| [s.addr, s.name] }
    unless placed.all? { |s| QSPI_SECTIONS.include?(s.name) } && placed.first&.name == '.qspi_header'
      abort "qspi_xip: unexpected QSPI sections #{placed.map(&:name)}"
    end
    image = +''.b
    placed.each do |s|
      image << ("\0".b * [s.addr - QSPI_START - image.bytesize, 0].max) # alignment padding
      image << elf.body(s)
    end
    note = elf.body(elf['.note.gnu.build-id'])
    namesz, descsz, kind = note.unpack('V3')
    abort "qspi_xip: #{elf_path} has no build-id note" if kind != 3 || descsz < 16 # NT_GNU_BUILD_ID
    build_id = note.byteslice(12 + ((namesz + 3) & ~3), 16)
    payload = image.byteslice(HEADER_SIZE..)
    step = stride((payload.bytesize + BLOCK - 1) / BLOCK)
    header = [MAGIC, payload.bytesize, crc(payload, step), step, build_id].pack('V4a16')
    image[0, HEADER_SIZE] = header
    base = elf_path.delete_suffix('.elf')
    File.binwrite("#{base}_qspi.bin", image)
    # The ELF carries the filled header too, so loading it (Renode) is the same as programming both images.
    File.binwrite("#{base}_qspi_header.bin", header)
    system(objcopy, '--update-section', ".qspi_header=#{base}_qspi_header.bin", elf_path, exception: true)
    printf("QSPI image: %s_qspi.bin (%d bytes of %d, game ROM at 0x%08x)\n",
           base, image.bytesize, QSPI_END - QSPI_START, game_rom_base(elf_path, objcopy))
  end

  def game_rom_base(elf, objcopy)
    nm = objcopy.gsub('objcopy', 'nm')
    out, st = Open3.capture2(nm, elf)
    abort "qspi_xip: #{nm} #{elf} failed" unless st.success?
    out.each_line do |line|
      f = line.split
      return f[0].to_i(16) if f.size == 3 && f[2] == '__wio_game_rom_base'
    end
    abort "qspi_xip: no __wio_game_rom_base in #{elf}"
  end
end

if $PROGRAM_NAME == __FILE__
  case ARGV[0]
  when 'ldscript'
    QspiXip.write_fragments(ARGV[1])
    QspiXip.write_ldscript(ARGV[1], ARGV[2])
  when 'image' then QspiXip.image(ARGV[1], ARGV[2])
  when 'sections' then puts QspiXip::QSPI_SECTIONS
  else abort "usage: #{$PROGRAM_NAME} ldscript BUILD_DIR [RAM_LENGTH] | image FIRMWARE.elf OBJCOPY | sections"
  end
end
