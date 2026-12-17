using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Glossa.App.Interop;

internal static class LookupMouseInput
{
    internal const int WM_INPUT = 0x00FF;
    private const uint RIDEV_REMOVE = 0x00000001;
    private const uint RIDEV_INPUTSINK = 0x00000100;
    private const uint RID_INPUT = 0x10000003;
    private const uint RIM_TYPEMOUSE = 0;
    private const uint GA_ROOTOWNER = 3;
    private const ushort ButtonDownMask = 0x0001 | 0x0004 | 0x0010 | 0x0040 | 0x0100;
    private static readonly uint HeaderSize = (uint)Marshal.SizeOf<RawInputHeader>();
    private static readonly uint PacketSize = (uint)Marshal.SizeOf<MousePacket>();

    // WHY: The foreground app keeps focus and gets the original click. Only the single
    // reusable lookup window registers for mouse input, and only while dismissible.
    internal static void SetTarget(nint hwnd)
    {
        var mouse = new RawInputDevice
        {
            UsagePage = 0x01,
            Usage = 0x02,
            Flags = hwnd == 0 ? RIDEV_REMOVE : RIDEV_INPUTSINK,
            Target = hwnd
        };
        if (!RegisterRawInputDevices(in mouse, 1, (uint)Marshal.SizeOf<RawInputDevice>()))
            Debug.WriteLine($"Lookup mouse registration failed ({Marshal.GetLastWin32Error()}).");
    }

    internal static nint? ReadPressTarget(nint input)
    {
        uint size = PacketSize;
        if (GetRawInputData(input, RID_INPUT, out var packet, ref size, HeaderSize) != PacketSize ||
            packet.Header.Type != RIM_TYPEMOUSE || (packet.Mouse.ButtonFlags & ButtonDownMask) == 0)
            return null;

        // WHY: A queued press can precede a drag. Use the signed screen coordinates
        // from that message and count owned menus as part of the lookup.
        uint position = GetMessagePos();
        var point = new Win32Interop.POINT { X = (short)position, Y = (short)(position >> 16) };
        return GetAncestor(WindowFromPoint(point), GA_ROOTOWNER);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawInputDevice
    {
        public ushort UsagePage;
        public ushort Usage;
        public uint Flags;
        public nint Target;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RawInputHeader
    {
        public uint Type;
        public uint Size;
        public nint Device;
        public nint WParam;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct RawMouse
    {
        [FieldOffset(4)] public ushort ButtonFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MousePacket
    {
        public RawInputHeader Header;
        public RawMouse Mouse;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterRawInputDevices(in RawInputDevice device, uint count, uint size);

    [DllImport("user32.dll")]
    private static extern uint GetRawInputData(nint input, uint command, out MousePacket packet, ref uint size, uint headerSize);

    [DllImport("user32.dll")]
    private static extern uint GetMessagePos();

    [DllImport("user32.dll")]
    private static extern nint WindowFromPoint(Win32Interop.POINT point);

    [DllImport("user32.dll")]
    private static extern nint GetAncestor(nint hwnd, uint flags);
}
