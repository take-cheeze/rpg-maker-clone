//
// Copyright (c) 2010-2026 Antmicro
//
// This file is licensed under the MIT License.
// Full license text is available in 'licenses/MIT.txt'.
//
// The Wio Terminal runs' (scripts/wio/renode_play.bash, renode_game.bash) CPU
// hooks and play driver, in C#. They used to be Python: an address hook with a
// Python body runs the IronPython engine on every call, and the NO_DMAC hook
// pushed a whole frame to the LCD one Python->C# call per byte (153,600 per
// 320x240 RGB565 frame). Here each one is a plain delegate.
//
// Every method is a Monitor command on `machine` (an extension method, like
// PyDevFromFile), e.g.
//   machine WioFaultHook 0x1234 "HardFault_Handler"
// Addresses are the function's, Thumb bit cleared.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Text;

using Antmicro.Renode.Core;
using Antmicro.Renode.Peripherals.CPU;
using Antmicro.Renode.Peripherals.SPI;

namespace Antmicro.Renode.Peripherals.Miscellaneous
{
    public static class WioHarnessExtensions
    {
        // FAULT: prints "=== FAULT <name> LR=0x..." the first time the CPU reaches the handler.
        public static void WioFaultHook(this Machine machine, ulong address, string name)
        {
            Cpu(machine).AddHook(address, (cpu, pc) =>
            {
                Print($"=== FAULT {name} LR=0x{cpu.GetRegister(LR).RawValue:x}");
                cpu.RemoveHooksAt(pc);
            });
        }

        // Prints TEXT the first time the CPU reaches ADDRESS (NOMEMORY).
        public static void WioPrintOnceHook(this Machine machine, ulong address, string text)
        {
            Cpu(machine).AddHook(address, (cpu, pc) =>
            {
                Print(text);
                cpu.RemoveHooksAt(pc);
            });
        }

        // NO_DMAC: the platform has no DMA controller, and SPIClass::transfer(const void*, void*, size_t, bool) (the
        // LCD's pushColors) waits for one. The hook sends the buffer (r1, r3 bytes) to DEVICE and returns to the caller.
        public static void WioSpiTransferHook(this Machine machine, ulong address, string device)
        {
            var spi = (ISPIPeripheral)machine[device];
            var bus = machine.SystemBus;
            Cpu(machine).AddHook(address, (cpu, pc) =>
            {
                var buffer = cpu.GetRegister(1).RawValue;
                var count = (int)cpu.GetRegister(3).RawValue;
                if(buffer != 0 && count != 0)
                {
                    foreach(var b in bus.ReadBytes(buffer, count))
                    {
                        spi.Transmit(b);
                    }
                }
                Return(cpu);
            });
        }

        // SERIAL_LOG: what the firmware sends the USB serial port, wio_log_write(const char*, size_t), appended to PATH.
        // A WioPlay driver on the same machine also reads it from memory.
        public static void WioSerialLogHook(this Machine machine, ulong address, string path)
        {
            var state = Play(machine);
            state.LogPath = path;
            var bus = machine.SystemBus;
            Cpu(machine).AddHook(address, (cpu, pc) =>
            {
                var count = (int)cpu.GetRegister(1).RawValue;
                var bytes = bus.ReadBytes(cpu.GetRegister(0).RawValue, count);
                using(var f = new FileStream(path, FileMode.Append, FileAccess.Write))
                {
                    f.Write(bytes, 0, count);
                }
                state.Log.Write(bytes, 0, count);
            });
        }

        // HEAPWALK: heapwalk_flush(slot, out_len, heap, heap_len) saves the output window and the heap as snapshot
        // `slot` in DIR.
        public static void WioHeapwalkHook(this Machine machine, ulong address, string dir, ulong outWindow)
        {
            var bus = machine.SystemBus;
            Cpu(machine).AddHook(address, (cpu, pc) =>
            {
                var r = Enumerable.Range(0, 4).Select(i => cpu.GetRegister(i).RawValue).ToArray();
                File.WriteAllBytes(Path.Combine(dir, $"snap-{r[0]:D4}.out"), bus.ReadBytes(outWindow, (int)r[1]));
                File.WriteAllBytes(Path.Combine(dir, $"snap-{r[0]:D4}.heap"), bus.ReadBytes(r[2], (int)r[3]));
            });
        }

        // ROM_GRAPH: rom_graph_flush(len) writes [WINDOW, +len) to PATH.
        public static void WioDumpHook(this Machine machine, ulong address, string path, ulong window)
        {
            var bus = machine.SystemBus;
            Cpu(machine).AddHook(address, (cpu, pc) =>
                File.WriteAllBytes(path, bus.ReadBytes(window, (int)cpu.GetRegister(0).RawValue)));
        }

        // Writes [ADDRESS, +COUNT) to PATH now (the QSPI flash at the end of a run). COUNT 0: the u32 at LENGTH_AT is
        // the count.
        public static void WioDump(this Machine machine, string path, ulong address, ulong count, ulong lengthAt = 0)
        {
            var bus = machine.SystemBus;
            if(count == 0)
            {
                count = bus.ReadDoubleWord(lengthAt);
            }
            File.WriteAllBytes(path, bus.ReadBytes(address, (int)count));
        }

        // STEP: the play driver, run between two slices of virtual time (a tick). STEPS is a file of lines
        // "<text>><key> <key>..": wait for <text> in the serial log (after the last match), then press and release each
        // key in turn (held 2 ticks, 3 ticks before the next). Once every step is done, or the log says
        // "[Wio] STOPPED", it writes "step N of M" to DONE and halts the CPU. Needs WioSerialLogHook.
        public static void WioPlayStart(this Machine machine, string steps, string done)
        {
            var state = Play(machine);
            state.Steps = File.ReadAllLines(steps).Where(l => l.Length > 0).ToArray();
            state.DonePath = done;
        }

        public static void WioPlayStep(this Machine machine)
        {
            var s = Play(machine);
            if(s.Finished)
            {
                return;
            }
            var text = Encoding.UTF8.GetString(s.Log.GetBuffer(), 0, (int)s.Log.Length);
            if(s.Step >= s.Steps.Length || text.Contains("[Wio] STOPPED"))
            {
                File.WriteAllText(s.DonePath, $"step {s.Step} of {s.Steps.Length}\n");
                Cpu(machine).IsHalted = true;
                s.Finished = true;
                return;
            }
            var parts = s.Steps[s.Step].Split(new[] { '>' }, 2);
            var want = parts[0];
            var keys = parts[1].Split((char[])null, StringSplitOptions.RemoveEmptyEntries);
            if(s.Wait > 0)
            {
                s.Wait--;
            }
            else if(s.Key < 0)
            {
                var at = text.IndexOf(want, s.Offset, StringComparison.Ordinal);
                if(at >= 0)
                {
                    s.Offset = at + want.Length;
                    s.Key = 0;
                }
            }
            else if(s.Key < 2 * keys.Length)
            {
                Gpio(machine, keys[s.Key / 2], s.Key % 2 == 1);
                s.Wait = s.Key % 2 == 0 ? 2 : 3;
                s.Key++;
            }
            if(s.Key >= 0 && s.Key >= 2 * keys.Length && s.Wait == 0)
            {
                s.Step++;
                s.Key = -1;
            }
        }

        // The buttons and the 5-way switch, active low: level false presses the key.
        private static void Gpio(Machine machine, string key, bool level)
        {
            if(key == "none")
            {
                return;
            }
            if(!Pins.TryGetValue(key, out var pin))
            {
                throw new ArgumentException($"WioPlay: no key '{key}'");
            }
            ((IGPIOReceiver)machine["sysbus." + pin.Item1]).OnGPIO(pin.Item2, level);
        }

        // Returns from the hooked function: PC = LR, Thumb bit cleared.
        private static void Return(ICpuSupportingGdb cpu)
        {
            cpu.PC = RegisterValue.Create(cpu.GetRegister(LR).RawValue & ~1UL, 32);
        }

        private static ICpuSupportingGdb Cpu(Machine machine)
        {
            return (ICpuSupportingGdb)machine["sysbus.cpu0"];
        }

        private static PlayState Play(Machine machine)
        {
            return States.GetValue(machine, _ => new PlayState());
        }

        // To Renode's stdout, where the Python hooks' print() went: the scripts grep it for "=== ".
        private static void Print(string text)
        {
            Console.Out.WriteLine(text);
            Console.Out.Flush();
        }

        private const int LR = 14;

        private static readonly Dictionary<string, Tuple<string, int>> Pins = new Dictionary<string, Tuple<string, int>>
        {
            ["up"] = Tuple.Create("portd", 20),
            ["left"] = Tuple.Create("portd", 12),
            ["right"] = Tuple.Create("portd", 9),
            ["down"] = Tuple.Create("portd", 8),
            ["press"] = Tuple.Create("portd", 10),
            ["a"] = Tuple.Create("portc", 26),
            ["b"] = Tuple.Create("portc", 27),
            ["c"] = Tuple.Create("portc", 28),
        };

        private static readonly ConditionalWeakTable<Machine, PlayState> States = new ConditionalWeakTable<Machine, PlayState>();

        private class PlayState
        {
            public readonly MemoryStream Log = new MemoryStream();
            public string LogPath;
            public string[] Steps = new string[0];
            public string DonePath;
            public int Step;
            public int Key = -1;
            public int Offset;
            public int Wait;
            public bool Finished;
        }
    }
}
