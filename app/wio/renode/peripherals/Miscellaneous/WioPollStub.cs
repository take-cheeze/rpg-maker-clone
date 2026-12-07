//
// Copyright (c) 2010-2026 Antmicro
//
// This file is licensed under the MIT License.
// Full license text is available in 'licenses/MIT.txt'.
//
// The clock-tree "wait until ready" registers of wio_terminal.repl, in C#. They
// were Renode's scripts/pydev/flipflop.py and counter.py on a PythonPeripheral,
// which runs the IronPython engine on every access; this keeps their exact
// behaviour, one state for the whole range, at every access width:
//   Flipflop: every access (a read or a write) toggles the value between
//             0x00000000 and 0xFFFFFFFF; a read returns the new value, so the
//             first read is all ones.
//   Counter:  every read returns the next integer, 0 first; writes do nothing.
using Antmicro.Renode.Core;
using Antmicro.Renode.Logging;
using Antmicro.Renode.Peripherals.Bus;

namespace Antmicro.Renode.Peripherals.Miscellaneous
{
    public class WioPollStub : IBytePeripheral, IWordPeripheral, IDoubleWordPeripheral, IKnownSize
    {
        public WioPollStub(long size = 0x4, Mode mode = Mode.Flipflop)
        {
            Size = size;
            this.mode = mode;
            Reset();
        }

        public void Reset()
        {
            value = mode == Mode.Counter ? uint.MaxValue : 0;
        }

        public long Size { get; }

        public uint ReadDoubleWord(long offset) => Read(offset);

        public void WriteDoubleWord(long offset, uint value) => Write(offset, value);

        public ushort ReadWord(long offset) => (ushort)Read(offset);

        public void WriteWord(long offset, ushort value) => Write(offset, value);

        public byte ReadByte(long offset) => (byte)Read(offset);

        public void WriteByte(long offset, byte value) => Write(offset, value);

        private uint Read(long offset)
        {
            if(mode == Mode.Counter)
            {
                value++;
            }
            else
            {
                value = ~value;
            }
            this.NoisyLog("Read on {0} at 0x{1:X}, value 0x{2:X}", mode, offset, value);
            return value;
        }

        private void Write(long offset, uint written)
        {
            if(mode == Mode.Flipflop)
            {
                value = ~value;
            }
            this.NoisyLog("Write on {0} at 0x{1:X}, value 0x{2:X}", mode, offset, written);
        }

        private readonly Mode mode;
        private uint value;

        public enum Mode
        {
            Flipflop,
            Counter,
        }
    }
}
