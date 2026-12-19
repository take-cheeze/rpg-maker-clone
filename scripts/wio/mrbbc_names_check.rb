#!/usr/bin/env ruby
# frozen_string_literal: true

# scripts/wio/mrbbc_names.rb names an mrbbc world's functions from mrbbc_lower's IR: each form of def (a def table row,
# def_in_mode with a name or a symbol-table index, a singleton def, a DEF_ROM node's run of rows), a nested class's body
# (class_in names it in full), and blocks, nested ones too.
#
#   ruby scripts/wio/mrbbc_names_check.rb      # pure Ruby
require 'tmpdir'
require_relative 'mrbbc_names'

$failures = 0
def check(name, ok, detail = nil)
  puts "#{ok ? 'ok  ' : 'FAIL'} #{name}#{!ok && detail ? " -- #{detail}" : ''}"
  $failures += 1 unless ok
end

# module Outer; class Inner; def a; def b; def c; def self.d; end; end; def e (a block, which makes one); end
IR = <<~'IR'
  (data "mrbbc_sym1" (const (array 6 (const char))) (string "Outer\000"))
  (data "mrbbc_sym2" (const (array 6 (const char))) (string "Inner\000"))
  (data "mrbbc_sym3" (const (array 2 (const char))) (string "a\000"))
  (data "mrbbc_sym4" (const (array 2 (const char))) (string "b\000"))
  (data "mrbbc_sym5" (const (array 2 (const char))) (string "c\000"))
  (data "mrbbc_sym6" (const (array 2 (const char))) (string "d\000"))
  (data "mrbbc_sym7" (const (array 2 (const char))) (string "e\000"))
  (data "mrbbc_defi" (const (array 9 (const char))) (string "\000\000\000\001\000\001\000\000\000"))
  (data "mrbbc_defs" (const (array 13 (const char))) (string "\000\000\007\000\001\000\011\000\002\000\010\000\000"))
  (global "mrbbc_symtab" (const (array 3 (ptr char))) 12 4 (static) (init (addr 0 (ptr char) @"mrbbc_sym3" 0) (addr 4 (ptr char) @"mrbbc_sym4" 0) (addr 8 (ptr char) @"mrbbc_sym5" 0)))
  (global "mrbbc_drom0" (const (array 32 char)) 32 8 (static) (init (scalar 0 int (const int 20)) (addr 16 (ptr char) @"mrbbc_defi" 0)))
  (function "mrb_irep_0" (ret void) (params))
    (eval (call void &"mrbbc_module" %7 %7 @"mrbbc_sym1" %7))
    (eval (call void &"mrb_k0" %7 %8 %9))
  (function "mrb_k0" (ret void) (params))
    (eval (call void &"mrbbc_class" %7 %7 %8 @"mrbbc_sym2" %7))
    (eval (call void &"mrb_k1" %7 %8 %9))
    (eval (call void &"mrbbc_def_in_mode" %6 @"mrbbc_sym7" (const int 12) (const long 0) (const long 0) (const int 2) %3))
  (function "mrb_k1" (ret void) (params))
    (eval (call void &"mrbbc_def_rom" %6 @"mrbbc_drom0" %32 (const int 0) (const long 0) (const long 2) (const int 0)))
    (eval (call void &"mrbbc_def_in_mode_i" %6 (const int 2) (const int 10) (const long 0) (const long 0) (const int 2) %36))
    (eval (call void &"mrbbc_def_singleton" %7 @"mrbbc_sym6" (const int 11) (const long 1) (const long 1) (const int 2)))
  (function "mrb_m12" (ret void) (params))
    (eval (call void &"mrbbc_block" %12 %24 (const long 3) %6 %23 %23))
  (function "mrb_b3" (ret void) (params))
    (eval (call void &"mrbbc_block_nested" %10 %63 (const long 4) %6 %54 %4 %3 %5 (const long 0)))
IR

got = MrbbcNames.names(IR.lines)
want = { 'mrb_m7' => 'Outer::Inner#a', 'mrb_m9' => 'Outer::Inner#b', 'mrb_m10' => 'Outer::Inner#c',
         'mrb_m11' => 'Outer::Inner.d', 'mrb_m12' => 'Outer#e', 'mrb_b3' => 'Outer#e/b0', 'mrb_b4' => 'Outer#e/b0/b0' }
want.each { |fn, name| check("#{fn} is #{name}", got[fn] == name, got[fn].inspect) }
check('no other function is named', got.keys.sort == want.keys.sort, got.keys.sort.inspect)

# The symbol table as a blob: "a", "b" and "c" at their offsets in it.
table = <<~'TABLE'
  (data "mrbbc_symblob" (const (array 7 (const char))) (string "c\000a\000b\000\000"))
  (data "mrbbc_symoffs" (const (array 7 (const char))) (string "\002\000\004\000\000\000\000"))
  (function "mrb_init" (ret void) (params))
    (eval (call void &"mrbbc_symtab_init_blob" @"mrbbc_symblob" @"mrbbc_symoffs" (const long 3) (const long 3) (const long 0)))
TABLE
blob = MrbbcNames.names((table + IR.sub(/^\(global "mrbbc_symtab".*\n/, '')).lines)
check('a blob symbol table names the same functions', blob == got, blob.inspect)

sliced = IR.sub('(const int 0) (const long 0) (const long 2)', '(const int 4) (const long 1) (const long 1)')
slice_names = MrbbcNames.names(sliced.lines)
check('only the selected row is a singleton method', slice_names == want.reject { |k, _| k == 'mrb_m7' }.merge('mrb_m9' => 'Outer::Inner.b'))

# A node's run starts at byte 3 * first row of mrbbc_defi; a site's rows follow its offset.
# module Outer; class Inner < Base; def f; def g; end; end (Inner made by class_in, whose last argument is its full name)
ROM = <<~'IR'
  (data "mrbbc_sym1" (const (array 6 (const char))) (string "Outer\000"))
  (data "mrbbc_sym2" (const (array 6 (const char))) (string "Inner\000"))
  (data "mrbbc_sym3" (const (array 8 (const char))) (string "Outer::Inner\000"))
  (data "mrbbc_sym4" (const (array 2 (const char))) (string "x\000"))
  (data "mrbbc_sym5" (const (array 2 (const char))) (string "f\000"))
  (data "mrbbc_sym6" (const (array 2 (const char))) (string "g\000"))
  (data "mrbbc_defi" (const (array 9 (const char))) (string "\000\000\000\001\000\000\002\000\000"))
  (data "mrbbc_defs" (const (array 5 (const char))) (string "\000\000\007\000\000"))
  (global "mrbbc_symtab" (const (array 3 (ptr char))) 12 4 (static) (init (addr 0 (ptr char) @"mrbbc_sym4" 0) (addr 4 (ptr char) @"mrbbc_sym5" 0) (addr 8 (ptr char) @"mrbbc_sym6" 0)))
  (global "mrbbc_drom0" (const (array 32 char)) 32 8 (static) (init (scalar 0 int (const int 20)) (addr 16 (ptr char) @"mrbbc_defi" 3)))
  (function "mrb_irep_0" (ret void) (params))
    (eval (call void &"mrbbc_module" %7 %7 @"mrbbc_sym1" %7))
    (eval (call void &"mrb_k0" %7 %8 %9))
  (function "mrb_k0" (ret void) (params))
    (eval (call void &"mrbbc_class_in" %7 %7 %8 @"mrbbc_sym2" %6 @"mrbbc_sym3"))
    (eval (call void &"mrb_k1" %7 %8 %9))
  (function "mrb_k1" (ret void) (params))
    (eval (call void &"mrbbc_def_rom" %6 @"mrbbc_drom0" %26 (const int 0) (const long 0) (const long 2) (const int 0)))
IR
rom = MrbbcNames.names(ROM.lines)
check('a DEF_ROM run names its rows', rom == { 'mrb_m8' => 'Outer::Inner#f', 'mrb_m9' => 'Outer::Inner#g' }, rom.inspect)

Dir.mktmpdir do |dir|
  File.write("#{dir}/world.ir", IR)
  File.write("#{dir}/hot.txt", "# a comment\nOuter::Inner.d\nOuter#e/b0\nNot::There#x\n")
  out = IO.popen(['ruby', File.join(__dir__, 'mrbbc_names.rb'), 'place', "#{dir}/world.ir", "#{dir}/hot.txt",
                  "#{dir}/out.txt"], &:read)
  check('place writes an internal line per name the world has', File.read("#{dir}/out.txt") == "internal mrb_m11\ninternal mrb_b3\n",
        File.read("#{dir}/out.txt").inspect)
  check('place says how many names it found', out.include?('2 of 3 names'), out)
end

relocations = <<~RELOCS
  RELOCATION RECORDS FOR [.text.mrb_m11]:
  00000010 R_ARM_THM_CALL    OUTLINED_FUNCTION_1
  RELOCATION RECORDS FOR [.text.mrb_k1]:
  00000000 R_ARM_THM_CALL    OUTLINED_FUNCTION_2
  RELOCATION RECORDS FOR [.text.mrbbc_user_yield]:
  00000000 R_ARM_THM_JUMP24  outlined_ir_func_3
  RELOCATION RECORDS FOR [.text.OUTLINED_FUNCTION_1]:
  00000000 R_ARM_THM_CALL    .text.OUTLINED_FUNCTION_4
  RELOCATION RECORDS FOR [.ARM.exidx.text.OUTLINED_FUNCTION_1]:
  00000000 R_ARM_PREL31      OUTLINED_FUNCTION_5
RELOCS
internal = MrbbcNames.internal_outlines(relocations, ['mrb_m11'])
check('hot Ruby and internal dispatch pin the outlines they call transitively',
      internal == %w[OUTLINED_FUNCTION_1 OUTLINED_FUNCTION_4 outlined_ir_func_3], internal.inspect)

exit($failures.zero? ? 0 : 1)
