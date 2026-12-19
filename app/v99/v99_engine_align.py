#!/usr/bin/env python3
"""Tell GCC the alignment of the mrbbc world's packed loads: CK803 faults on unaligned words.

Usage: v99_engine_align.py WORLD_C
"""
import sys
p=sys.argv[1]; s=open(p).read()
old="#define MRBBC_C_LDST(sfx, T) \\\n"
assert old in s
new='''/* C-SKY GCC calls memcpy unless it knows the alignment; CK803 faults on unaligned words anyway */
#if defined(__csky__)
#define MRBBC_C_AT(p, T) __builtin_assume_aligned((p), __alignof__(T) > 4 ? 4 : __alignof__(T))
#else
#define MRBBC_C_AT(p, T) (p)
#endif
''' + old
s=s.replace(old,new,1)
s=s.replace("memcpy(&v, p, sizeof v)","memcpy(&v, MRBBC_C_AT(p, T), sizeof v)").replace("memcpy(p, &v, sizeof v)","memcpy(MRBBC_C_AT(p, T), &v, sizeof v)")
open(p,'w').write(s)
