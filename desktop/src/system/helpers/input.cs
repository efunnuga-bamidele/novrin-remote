// Moves the mouse and types on Windows. Reads the lines that sink.js describes and refuses every other one.
// The compiler inside Windows knows only C# 5: no $"", no ?., no => members, no out var. Only ASCII in this file.
// No keyboard hook: that somebody is at the computer is seen from the time of the last input and from the place of the pointer.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace Novrin
{
    public static class Input
    {
        [StructLayout(LayoutKind.Sequential)] struct MouseInput { public int X, Y; public uint Data, Flags, Time; public IntPtr Extra; }
        [StructLayout(LayoutKind.Sequential)] struct KeyInput { public ushort Key, Scan; public uint Flags, Time; public IntPtr Extra; }
        [StructLayout(LayoutKind.Explicit)] struct Either { [FieldOffset(0)] public MouseInput Mouse; [FieldOffset(0)] public KeyInput Key; }
        [StructLayout(LayoutKind.Sequential)] struct Packet { public uint Type; public Either What; }
        [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Time; }
        [StructLayout(LayoutKind.Sequential)] struct Place { public int X, Y; }

        [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint count, Packet[] packets, int size);
        [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput info);
        [DllImport("user32.dll")] static extern bool GetCursorPos(out Place place);
        [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("kernel32.dll")] static extern uint GetTickCount();

        const uint Extended = 1, Up = 2, Unicode = 4, Scan = 8;
        const uint Settle = 40, Wins = 1000;
        const int Tries = 10, Pause = 100; // together less than the time after which sink.js kills
        static readonly Regex Line = new Regex(@"^(?:m ([0-9]{1,5}) ([0-9]{1,5})|b ([0-2]) ([01])|s (-?[0-9]{1,5}) (-?[0-9]{1,5})|k ([0-9]{1,5}) ([01])|u ([0-9A-F]{2,6}))\z", RegexOptions.CultureInvariant);
        static readonly uint[] Buttons = new uint[] { 0x0002, 0x0008, 0x0020 };
        static readonly object Gate = new object();
        // What is down. True: it is to be let go, but Windows refused, as it does while a window of an administrator or the lock screen is in front.
        static readonly Dictionary<int, bool> Keys = new Dictionary<int, bool>(), Pressed = new Dictionary<int, bool>();
        static readonly Queue<Place> Targets = new Queue<Place>();
        static readonly Queue<string> Waiting = new Queue<string>();
        static volatile bool over;
        static uint own, seen, localAt, toldAt;
        static bool settled = true, moved, wasLocal, told;

        public static void Run()
        {
            Physical();
            seen = LastTime();
            own = GetTickCount() - Settle;
            Thread watch = new Thread(Watch);
            watch.IsBackground = true;
            watch.Start();
            Thread read = new Thread(Read);
            read.IsBackground = true;
            read.Start();
            Say("ready");
            try
            {
                string line;
                while ((line = Next()) != null) { lock (Gate) { if (!over) Do(line); } }
            }
            finally { lock (Gate) { ReleaseAll(); } }
        }

        // A thread of its own, so that the end is seen in the middle of a long text. What still waits then is not done.
        static void Read()
        {
            try
            {
                using (StreamReader input = new StreamReader(Console.OpenStandardInput(), Encoding.ASCII))
                {
                    char[] some = new char[4096];
                    StringBuilder line = new StringBuilder(); // ReadLine would give a line that was cut off too
                    int count;
                    while ((count = input.Read(some, 0, some.Length)) > 0)
                    {
                        for (int i = 0; i < count; i++)
                        {
                            if (some[i] != '\n') { line.Append(some[i]); continue; }
                            lock (Waiting) { Waiting.Enqueue(line.ToString()); Monitor.Pulse(Waiting); }
                            line.Length = 0;
                        }
                    }
                }
            }
            catch (IOException) { }
            finally { lock (Waiting) { over = true; Monitor.Pulse(Waiting); } }
        }

        static string Next()
        {
            lock (Waiting)
            {
                while (!over && Waiting.Count == 0) Monitor.Wait(Waiting);
                return over ? null : Waiting.Dequeue();
            }
        }

        static void Say(string word) { try { Console.Out.WriteLine(word); Console.Out.Flush(); } catch (IOException) { } }

        // Real pixels, whatever the scaling of each screen is. Windows before 1607 does not know it.
        static void Physical() { try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (EntryPointNotFoundException) { } }

        static int Number(Group group) { return int.Parse(group.Value, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture); }

        // One line. False when it was refused, here or by Windows, or when somebody at the computer itself is faster.
        static bool Do(string line)
        {
            Match found = Line.Match(line);
            if (!found.Success) return false;
            GroupCollection part = found.Groups;
            if (part[3].Success && part[4].Value == "0") return Button(Number(part[3]), false);
            if (part[7].Success && part[8].Value == "0") return Key(Number(part[7]), false);
            if (Local()) return false;
            if (part[1].Success) return Move(Number(part[1]), Number(part[2]));
            if (part[3].Success) return Button(Number(part[3]), true);
            if (part[5].Success) { Wheel(0x1000, Number(part[5])); Wheel(0x0800, Number(part[6])); return true; }
            if (part[7].Success) return Key(Number(part[7]), true);
            return Text(int.Parse(part[9].Value, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture));
        }

        static bool Move(int x, int y)
        {
            if (x > 65535 || y > 65535) return false;
            if (!Send(Mouse(0x0001 | 0x4000 | 0x8000, x, y, 0))) return false;
            Place target, after;
            target.X = GetSystemMetrics(76) + (int)((long)x * GetSystemMetrics(78) / 65536);
            target.Y = GetSystemMetrics(77) + (int)((long)y * GetSystemMetrics(79) / 65536);
            Targets.Enqueue(target);
            if (GetCursorPos(out after)) Targets.Enqueue(after);
            while (Targets.Count > 16) Targets.Dequeue();
            moved = true;
            return true;
        }

        // Nothing gets on the list that Windows refused, and nothing leaves it before Windows took it.
        static bool Change(Dictionary<int, bool> list, int what, bool down, Packet packet)
        {
            bool done = Send(packet);
            if (!done) { if (!down) list[what] = true; }
            else if (down) list[what] = false;
            else list.Remove(what);
            return done;
        }

        static bool Button(int which, bool down)
        {
            bool late;
            bool held = Pressed.TryGetValue(which, out late);
            if (down && late) { if (!Button(which, false)) return false; }
            else if (down == held) return true;
            // Where the owner swapped the buttons, Windows swaps them once more.
            int real = which < 2 && GetSystemMetrics(23) != 0 ? 1 - which : which;
            return Change(Pressed, which, down, Mouse(down ? Buttons[real] : Buttons[real] << 1, 0, 0, 0));
        }

        static void Wheel(uint flags, int units) { if (units != 0) Send(Mouse(flags, 0, 0, unchecked((uint)units))); }

        static bool Key(int code, bool down)
        {
            int low = code & 0xFF, high = code >> 8;
            if (low == 0 || low > 0x7F || (high != 0 && high != 0xE0)) return false;
            bool late;
            bool held = Keys.TryGetValue(code, out late);
            if (down && late && !Key(code, false)) return false;
            if (!down && !held) return true;
            uint flags = (high != 0 ? Extended : 0) | (down ? 0 : Up);
            // NumLock and Pause share a scan code, so these two go by name.
            return Change(Keys, code, down, low == 0x45 ? Board((ushort)(high != 0 ? 0x90 : 0x13), 0x45, flags) : Board(0, (ushort)low, flags | Scan));
        }

        static bool Text(int point)
        {
            if (point < 32 || (point >= 127 && point < 160) || (point >= 0xD800 && point < 0xE000) || point > 0x10FFFF) return false;
            List<Packet> all = new List<Packet>();
            foreach (char unit in char.ConvertFromUtf32(point)) { all.Add(Board(0, unit, Unicode)); all.Add(Board(0, unit, Unicode | Up)); }
            return Send(all.ToArray());
        }

        // Everything, or only what Windows refused to let go before.
        static void LetGo(bool all)
        {
            foreach (int code in new List<int>(Keys.Keys)) { if (all || Keys[code]) Key(code, false); }
            foreach (int which in new List<int>(Pressed.Keys)) { if (all || Pressed[which]) Button(which, false); }
        }
        static void ReleaseAll()
        {
            LetGo(true);
            for (int left = Tries; left > 0 && Keys.Count + Pressed.Count > 0; left--) { Thread.Sleep(Pause); LetGo(true); }
        }

        static Packet Mouse(uint flags, int x, int y, uint data)
        {
            Packet packet = new Packet();
            packet.Type = 0;
            packet.What.Mouse.X = x; packet.What.Mouse.Y = y; packet.What.Mouse.Flags = flags; packet.What.Mouse.Data = data;
            return packet;
        }
        static Packet Board(ushort key, ushort scan, uint flags)
        {
            Packet packet = new Packet();
            packet.Type = 1;
            packet.What.Key.Key = key; packet.What.Key.Scan = scan; packet.What.Key.Flags = flags;
            return packet;
        }
        // False when Windows did not take all of it. What it took nothing of is no input of ours: else trying again would hide the person at the computer.
        static bool Send(params Packet[] packets)
        {
            uint count = SendInput((uint)packets.Length, packets, Marshal.SizeOf(typeof(Packet)));
            if (count > 0)
            {
                own = GetTickCount();
                settled = false;
                moved = false;
            }
            return count == packets.Length;
        }

        static uint LastTime()
        {
            LastInput info = new LastInput();
            info.Size = (uint)Marshal.SizeOf(typeof(LastInput));
            return GetLastInputInfo(ref info) ? info.Time : seen;
        }

        // Whether somebody at the computer itself moved the mouse or typed within the last second.
        // Own input counts as "last input" too. So while the viewer goes on without a break, only a pointer that is where nobody sent it tells;
        // typing at the computer is noticed at the next break of 40 ms.
        static bool Local()
        {
            uint now = GetTickCount(), last = LastTime();
            bool other = false;
            if (now - own >= Settle)
            {
                other = settled ? last != seen : (int)(last - own) > 30;
                settled = true;
                seen = last;
                Targets.Clear();
            }
            else if (moved)
            {
                Place here;
                if (GetCursorPos(out here))
                {
                    other = true;
                    foreach (Place one in Targets) if (Math.Abs(one.X - here.X) <= 3 && Math.Abs(one.Y - here.Y) <= 3) other = false;
                }
            }
            if (other) { wasLocal = true; localAt = now; }
            if (wasLocal && now - localAt >= Wins) wasLocal = false;
            if (other && (!told || now - toldAt >= 200)) { told = true; toldAt = now; Say("local"); }
            return wasLocal;
        }

        static void Watch()
        {
            Physical();
            while (true)
            {
                bool busy;
                lock (Gate) { Local(); LetGo(false); busy = GetTickCount() - own < 5000; }
                Thread.Sleep(busy ? 40 : 250);
            }
        }
    }
}
