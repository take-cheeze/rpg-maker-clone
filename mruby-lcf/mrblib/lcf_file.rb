# The LCF file classes (LCF::Database/.ldb, LCF::MapTree/.lmt,
# LCF::MapUnit/.lmu, LCF::SaveData/.lsd) and their shared LCF::File base.
#
# Split out of schema.rb: these are real, hand-written
# behavior -- #initialize's read path, #to_lcf's write path, #rpg2003?,
# #terminate_root? -- not schema *data*, so they were never something
# gen_schema_blob.rb's data-only generator should have owned. schema.rb
# itself is entirely replaced by a generated blob (mrbgem.rake's own
# spec.rbfiles swap); keeping these classes in that same file meant they
# silently stopped compiling into every target the moment that swap
# landed, since nothing carried them into the replacement.
module LCF
  class File
    def initialize io = nil
      # No stream builds an empty, writable file from scratch: an empty root of
      # the schema's type, ready to populate via #[]= and serialise with #to_lcf
      # / #save_to. Multi-section (Array-schema) files are not yet buildable.
      if io.nil?
        raise 'section-based file construction not implemented' if schema.is_a? Array
        @root = build_root('', schema)
        return
      end
      return read_bytes(io) if io.is_a?(String)

      bytes = mapped_bytes(io)
      if bytes
        # MAPPED_LCF: nothing reads the stream any more, so its buffer and descriptor go now rather than at a GC.
        io.close
        return read_bytes(bytes)
      end

      @io = io
      h_len = LCF.read_ber io
      h = io.read h_len
      raise "Invalid header: #{h} (expected: #{header})" if h != header
      if schema.is_a? Array
        sections = LCF::Sections.new
        i = 0
        while i < schema.size
          s = schema[i]
          sections.add LCF.sget(s, :name), LCF.read_section(io, s, lazy_io(io))
          i += 1
        end
        @root = sections
      else
        @root = build_root(io, schema)
      end
    end

    # LAZY_CHUNKS: the file a root record may leave chunks in (Array1D#initialize),
    # or nil. Only a file whose object is the one live reader of its path, and
    # writes it only through #save_to.
    def lazy_io(_io) nil end

    # MAPPED_LCF: the file's bytes where the platform holds them (LCF.mapped_file), for a class whose object reads
    # them in place, or nil to read +io+.
    def mapped_bytes(_io) nil end

    # A file from its bytes, +s+ (a String): the root record reads its chunks in place (LAZY_RECORD), and a
    # multi-section file's sections are slices of +s+ (LCF.bytes_section).
    def read_bytes s
      h_len = LCF.ber_at s, 0
      pos = LCF.ber_next s, 0
      h = h_len >= 0 && h_len <= s.bytesize - pos ? s.byteslice(pos, h_len) : nil
      raise "Invalid header: #{h} (expected: #{header})" if h != header

      pos += h_len
      return @root = build_root(s.byteslice(pos, s.bytesize - pos), schema) unless schema.is_a? Array

      sections = LCF::Sections.new
      i = 0
      while i < schema.size
        sec = schema[i]
        stop = LCF.section_end s, pos, sec
        sections.add LCF.sget(sec, :name), LCF.bytes_section(s.byteslice(pos, stop - pos), sec)
        pos = stop
        i += 1
      end
      @root = sections
    end

    def header; raise end
    def schema; raise end

    def build_root(io, root_schema)
      case LCF.sget(root_schema, :type)
      when :Array1D then Array1D.new(io, root_schema, lazy_io(io))
      when :Array2D then Array2D.new(io, root_schema)
      else raise NameError, "uninitialized constant LCF::#{LCF.sget(root_schema, :type)}"
      end
    end

    # Forward straight to the root record/section (Array1D/Sections' own
    # #[]/#[]= accept both a chunk id and a Symbol field/section name). These
    # are the whole of a file's field access: `db[:system]`, `tree[:initial]`,
    # `save[:hero]`. There is no dotted `db.system` form and no catch-all
    # forwarding of other names to the root; a root method a
    # caller needs through the file gets its own forwarder here.
    def [] idx ; @root[idx] end
    def []= idx, value ; @root[idx] = value end
    def key? idx ; @root.key?(idx) end
    # Whether the root's schema declares field/section +sym+ (see
    # Array1D#field? / Sections#field?).
    def field? sym ; @root.field?(sym) end
    # Drop a root chunk (Array1D#delete), e.g. to write a save that predates
    # a chunk. A section-based root has no chunks to drop and raises
    # NoMethodError, as before.
    def delete idx ; @root.delete(idx) end

    # Whether the root chunk list ends with a trailing 0x00 terminator.
    # `.lsd` (SaveData) and `.ldb` (Database) do not -- confirmed by a
    # byte-exact round-trip of a genuine RPG_RT.ldb and Save01.lsd with no
    # appended byte -- so this defaults to false. `.lmu` (MapUnit) is the one
    # exception: overridden below.
    def terminate_root?; false end

    # Serialise the whole file back to bytes: the BER-length-prefixed header
    # string followed by the root object's own serialisation. The inverse of
    # #initialize; a file read and written back without edits reproduces it
    # byte-for-byte. Multi-section (Array-schema) files are not yet writable.
    def to_lcf
      raise 'section-based file serialization not implemented' if schema.is_a? Array
      root = @root.is_a?(LCF::Array1D) ? @root.to_lcf(terminate_root?) : @root.to_lcf
      LCF.write_ber(header.bytesize) + LCF.binstr(header) + LCF.binstr(root)
    end

    # Write #to_lcf to a path (binary). Uses ::File since LCF::File shadows it.
    def save_to path
      bytes = to_lcf
      @root.load_lazy if @root.is_a?(LCF::Array1D)
      ::File.open(path, 'wb') { |f| f.write bytes }
    end
  end

  class Database < File
    def header; "LcfDataBase" end
    def schema; LCF::Schema::DATABASE end

    # RPG2k#initialize's @db is the one Database, and only Scene::ChipsetEditor
    # writes it back. A host defines LCF_EAGER_DATABASE true to read it whole.
    def lazy_io(io)
      io.is_a?(::File) && !LCF::Database.eager? ? io : nil
    end

    def self.eager?
      LCF_EAGER_DATABASE ? true : false
    rescue NameError
      false
    end

    def mapped_bytes(io) LCF.map_io(io) end

    # EXTERNAL_CHUNKS (include/lcf_file_map.h): the tables the platform left out of the bytes it mapped are read from
    # the file a row at a time, as LAZY_CHUNKS reads them.
    def read_bytes s
      super
      ext = LCF.external_chunks(s)
      return unless ext

      @external = true
      io = LCF::PagedFile.new(ext[0], ext[1])
      i = 2
      while i < ext.size
        @root.bind_table(ext[i], io, ext[i + 1])
        i += 2
      end
    end

    # The bytes it was built from lack those tables, so writing them would drop them.
    def to_lcf
      raise 'a database with tables left in its file cannot be written' if @external

      super
    end

    # RPG Maker 2003 databases carry a Classes (職業) section, chunk 30, that
    # RPG2000 never writes. Its presence is the file-level signal that a project
    # was authored in 2003, independent of the compile-time LCF::MODE default.
    def rpg2003?
      @root.key? 30
    end

    # Editor edition that wrote this database: 2003 or 2000.
    def maker
      rpg2003? ? 2003 : 2000
    end
  end

  class MapTree < File
    def header; "LcfMapTree" end
    def schema; LCF::Schema::MAP_TREE end

    # LAZY_MAP_TREE: the map properties rows stay in the file until a scene
    # reads one. Sound because a multi-section file is never written (#to_lcf)
    # and this object is the one reader of its open file. A host defines
    # LCF_EAGER_MAP_TREE true to read them whole.
    def lazy_io(io)
      io.is_a?(::File) && !LCF::MapTree.eager? ? io : nil
    end

    def self.eager?
      LCF_EAGER_MAP_TREE ? true : false
    rescue NameError
      false
    end
  end

  class MapUnit < File
    def header; "LcfMapUnit" end
    def schema; LCF::Schema::MAP_UNIT end

    # Unlike .lsd/.ldb, a genuine .lmu carries a trailing 0x00 root
    # terminator -- confirmed by round-tripping real Nepheshel Map*.lmu
    # files: every one came out exactly one byte short without this, and
    # byte-identical to the original with it. Confirmed to matter at
    # runtime too: a genuine RPG_RT.exe hangs on a black screen loading a
    # map file written without this byte, and loads it correctly once
    # appended.
    def terminate_root?; true end

    def mapped_bytes(io) LCF.map_io(io) end
  end

  class SaveData < File
    def header; "LcfSaveData" end
    def schema; LCF::Schema::SAVE_DATA end

    # A save read from a stream is checked field by field against its schema
    # types before it is returned: a field whose bytes do not
    # decode as its declared type raises LCF::SaveTypeError, naming the field.
    # A save built from scratch (no stream) has nothing to check yet.
    def initialize io = nil
      super
      SaveTyped::Save.new(@root, 'Save').check! unless io.nil?
    end

    # TITLE_ONLY: the file-select record (chunk 100) of the save in +io+, as #[] returns it, or nil when the file has
    # none. The rest of the file is skipped, not decoded: a list of every slot reads about a hundred bytes of each.
    def self.title io
      h = io.read(LCF.read_ber(io))
      raise "Invalid header: #{h} (expected: LcfSaveData)" if h != 'LcfSaveData'

      until io.eof?
        idx = LCF.read_ber io
        break if idx == 0

        len = LCF.read_ber io
        if idx == TITLE_CHUNK
          d = io.read len
          raise "truncated chunk #{idx}: #{len} bytes declared" if len < 0 || d.nil? || d.bytesize != len

          return new(LCF.write_ber(h.bytesize) + h + LCF.write_ber(idx) + LCF.write_ber(len) + d)[idx]
        end
        raise "truncated chunk #{idx}: #{len} bytes declared" if len < 0

        io.seek(io.pos + len)
      end
      nil
    end
    TITLE_CHUNK = 100

    # The typed view of this save: one accessor per saved field, each
    # returning the field's value as its declared class (save_typed_accessors.rb).
    def typed; SaveTyped::Save.new(@root, 'Save') end
  end
end
