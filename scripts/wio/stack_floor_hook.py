# Renode hook for scripts/wio/stack_floor.rb, run at every _sbrk call: at a new lowest stack pointer, prints the live
# stack (sp up to the stack top).
import __builtin__ as b
sp = cpu.SP.RawValue
if sp < getattr(b, 'wio_min_sp', 0x20030000):
    b.wio_min_sp = sp
    bus = cpu.Bus
    print 'SBRKSP %x' % sp
    print 'SBRKW ' + ' '.join(['%x' % bus.ReadDoubleWord(a) for a in range(sp, 0x20030000, 4)])
