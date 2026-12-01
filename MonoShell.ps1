# MonoShell - glass island, welcome greeting, page-flip close and the Orbit start screen.
# Runs hidden in the background. Started and stopped from MonoGlass.
param([int]$Retry = 0)
$ErrorActionPreference = 'Stop'
$AppDir     = Join-Path $env:LOCALAPPDATA 'MonoGlass'
$ConfigFile = Join-Path $AppDir 'shell.json'
$PinFile    = Join-Path $AppDir 'pins.json'
$ErrorLog   = Join-Path $AppDir 'shell-error.log'
New-Item -ItemType Directory -Force -Path $AppDir | Out-Null

trap {
    ($_ | Out-String) + $_.ScriptStackTrace | Set-Content -LiteralPath $ErrorLog
    # Restart by itself up to two times before giving up.
    if ($Retry -lt 2) {
        try { $mutex.ReleaseMutex(); $mutex.Dispose() } catch { }
        Start-Sleep -Seconds 2
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`" -Retry $($Retry + 1)"
        exit 1
    }
    Add-Type -AssemblyName PresentationFramework
    [void][System.Windows.MessageBox]::Show("The island stopped: $($_.Exception.Message)`n`nDetails: $ErrorLog", 'MonoGlass')
    exit 1
}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\MonoShell', [ref]$created)
if (-not $created) { exit }
$stopSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, 'Local\MonoShellStop')

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Drawing, System.Windows.Forms, Microsoft.VisualBasic, System.Data

Add-Type -ReferencedAssemblies System.Windows.Forms, System -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Threading;
using Microsoft.Win32;

public class HotkeySink : NativeWindow {
    public static int Pressed = 0;
    public HotkeySink() { CreateHandle(new CreateParams()); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312) Pressed = m.WParam.ToInt32();
        base.WndProc(ref m);
    }
}
// Opens Orbit from the Windows key or Start button. Nothing typed is stored or sent.
public static class StartHook {
    public static volatile bool Requested = false;
    delegate IntPtr Proc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, Proc proc, IntPtr module, uint thread);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    static Proc keys = OnKey, mouse = OnMouse;
    static bool winDown = false, combined = false, swallow = false;
    public static void Start() {
        Thread t = new Thread(delegate() {
            IntPtr module = GetModuleHandle(null);
            SetWindowsHookEx(13, keys, module, 0);
            SetWindowsHookEx(14, mouse, module, 0);
            Application.Run();
        });
        t.IsBackground = true;
        t.Start();
    }
    static IntPtr OnKey(int code, IntPtr w, IntPtr l) {
        if (code >= 0 && (Marshal.ReadInt32(l, 8) & 0x10) == 0) {
            int key = Marshal.ReadInt32(l);
            bool down = w.ToInt32() == 0x100 || w.ToInt32() == 0x104;
            if (key == 0x5B || key == 0x5C) {
                if (down) {
                    if (!winDown) {
                        winDown = true;
                        combined = GetAsyncKeyState(0x10) < 0 || GetAsyncKeyState(0x11) < 0 || GetAsyncKeyState(0x12) < 0;
                    }
                } else {
                    bool lone = winDown && !combined;
                    winDown = false;
                    if (lone) {
                        // Replace the real release with: unused key, then release. Windows then keeps Start closed.
                        MS.keybd_event(0xE8, 0, 0, UIntPtr.Zero);
                        MS.keybd_event(0xE8, 0, 2, UIntPtr.Zero);
                        MS.keybd_event((byte)key, 0, 3, UIntPtr.Zero);
                        Requested = true;
                        return new IntPtr(1);
                    }
                }
            } else if (down && winDown) combined = true;
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }
    static IntPtr OnMouse(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            int msg = w.ToInt32();
            if (msg == 0x201) {
                POINT p = new POINT(); p.X = Marshal.ReadInt32(l); p.Y = Marshal.ReadInt32(l, 4);
                IntPtr tray = MS.FindWindow("Shell_TrayWnd", null);
                IntPtr button = MS.FindWindowEx(tray, IntPtr.Zero, "Start", null);
                MS.RECT r;
                if (button != IntPtr.Zero && MS.GetWindowRect(button, out r) && p.X >= r.Left && p.X < r.Right && p.Y >= r.Top && p.Y < r.Bottom
                    && GetAncestor(WindowFromPoint(p), 2) == tray) {
                    swallow = true; Requested = true; return new IntPtr(1);
                }
            } else if (msg == 0x202 && swallow) { swallow = false; return new IntPtr(1); }
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }
}
// Gets the icon of any app, including Microsoft Store apps.
public static class ShellIcon {
    public static void Desaturate(byte[] px) {
        for (int i = 0; i < px.Length; i += 4) {
            byte v = (byte)Math.Min(255, (0.114 * px[i] + 0.587 * px[i + 1] + 0.299 * px[i + 2]) * 0.85 + px[i + 3] * 0.15);
            px[i] = v; px[i + 1] = v; px[i + 2] = v;
        }
    }
    [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int W, H; }
    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr bitmap); }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHCreateItemFromParsingName(string path, IntPtr bind, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory item);
    [StructLayout(LayoutKind.Sequential)] struct HEADER {
        public int Size, Width, Height; public short Planes, Bits; public int Compression, ImageSize, XPels, YPels, Used, Important;
        public int Pad1, Pad2, Pad3, Pad4;
    }
    [DllImport("gdi32.dll")] static extern int GetDIBits(IntPtr dc, IntPtr bmp, uint start, uint lines, byte[] bits, ref HEADER header, uint usage);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    // Returns square grey pixels (premultiplied BGRA) cropped to the symbol, or null.
    public static byte[] Grey(string path, int size, bool plate) {
        Guid iid = typeof(IShellItemImageFactory).GUID;
        IShellItemImageFactory item;
        if (SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out item) != 0) return null;
        SIZE s = new SIZE(); s.W = size; s.H = size;
        IntPtr bmp;
        if (item.GetImage(s, 4, out bmp) != 0) return null;
        byte[] px = new byte[size * size * 4];
        HEADER h = new HEADER(); h.Size = 40; h.Width = size; h.Height = -size; h.Planes = 1; h.Bits = 32;
        IntPtr dc = GetDC(IntPtr.Zero);
        int lines = GetDIBits(dc, bmp, 0, (uint)size, px, ref h, 0);
        ReleaseDC(IntPtr.Zero, dc);
        MS.DeleteObject(bmp);
        if (lines == 0) return null;
        if (plate) RemovePlate(px, size);
        for (int i = 0; i < px.Length; i += 4) {
            double grey = 0.114 * px[i] + 0.587 * px[i + 1] + 0.299 * px[i + 2];
            byte v = (byte)Math.Min(255, grey * 0.85 + px[i + 3] * 0.15);
            px[i] = v; px[i + 1] = v; px[i + 2] = v;
        }
        return Crop(px, size);
    }
    static int[] Box(byte[] px, int size) {
        int[] b = new int[] { size, size, -1, -1 };
        for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) if (px[(y * size + x) * 4 + 3] > 24) {
            if (x < b[0]) b[0] = x; if (y < b[1]) b[1] = y; if (x > b[2]) b[2] = x; if (y > b[3]) b[3] = y;
        }
        return b;
    }
    // Store apps draw a small symbol on a solid square. Make that square see-through.
    static void RemovePlate(byte[] px, int size) {
        int[] b = Box(px, size);
        if (b[2] - b[0] < 12 || b[3] - b[1] < 12) return;
        int[] at = new int[] { ((b[1] + 3) * size + b[0] + 3) * 4, ((b[1] + 3) * size + b[2] - 3) * 4,
                               ((b[3] - 3) * size + b[0] + 3) * 4, ((b[3] - 3) * size + b[2] - 3) * 4 };
        foreach (int i in at) {
            if (px[i + 3] < 240) return;
            for (int c = 0; c < 3; c++) if (Math.Abs(px[i + c] - px[at[0] + c]) > 14) return;
        }
        int blue = px[at[0]], green = px[at[0] + 1], red = px[at[0] + 2];
        byte[] result = (byte[])px.Clone();
        for (int i = 0; i < result.Length; i += 4) {
            int far = Math.Max(Math.Abs(result[i] - blue), Math.Max(Math.Abs(result[i + 1] - green), Math.Abs(result[i + 2] - red)));
            double keep = Math.Max(0, Math.Min(1, (far - 10) / 60.0));
            for (int c = 0; c < 4; c++) result[i + c] = (byte)(result[i + c] * keep);
        }
        int[] left = Box(result, size);
        if (left[2] - left[0] > 12 || left[3] - left[1] > 12) Array.Copy(result, px, px.Length);
    }
    static byte[] Crop(byte[] px, int size) {
        int[] b = Box(px, size);
        if (b[2] < 0) return px;
        int w = b[2] - b[0] + 1, h = b[3] - b[1] + 1, side = Math.Max(w, h);
        byte[] result = new byte[side * side * 4];
        for (int y = 0; y < h; y++)
            Array.Copy(px, ((b[1] + y) * size + b[0]) * 4, result, ((y + (side - h) / 2) * side + (side - w) / 2) * 4, w * 4);
        return result;
    }
}
// Reads and sets the speaker volume.
[ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IAudioEndpointVolume {
    int RegisterNotify(IntPtr n); int UnregisterNotify(IntPtr n); int GetChannelCount(out int c);
    int SetLevel(float db, IntPtr ctx); int SetScalar(float level, IntPtr ctx); int GetLevel(out float db); int GetScalar(out float level);
    int SetChannelLevel(uint ch, float db, IntPtr ctx); int SetChannelScalar(uint ch, float level, IntPtr ctx);
    int GetChannelLevel(uint ch, out float db); int GetChannelScalar(uint ch, out float level);
    int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, IntPtr ctx); int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
}
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMMDevice { int Activate(ref Guid id, int context, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMMDeviceEnumerator { int EnumEndpoints(int flow, int mask, IntPtr list); int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device); }
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] public class MMDeviceEnumeratorClass { }
public static class Speaker {
    static IAudioEndpointVolume volume; static int opened = 0;
    static IAudioEndpointVolume Get() {
        // Reopen every few seconds so headphones being plugged in are noticed.
        if (volume == null || unchecked(Environment.TickCount - opened) > 3000) {
            IMMDeviceEnumerator list = (IMMDeviceEnumerator)(new MMDeviceEnumeratorClass());
            IMMDevice device; Marshal.ThrowExceptionForHR(list.GetDefaultAudioEndpoint(0, 1, out device));
            Guid id = typeof(IAudioEndpointVolume).GUID; object o;
            Marshal.ThrowExceptionForHR(device.Activate(ref id, 23, IntPtr.Zero, out o));
            volume = (IAudioEndpointVolume)o; opened = Environment.TickCount;
        }
        return volume;
    }
    // 0 to 100, or -1 when muted, or -2 when there is no speaker.
    public static int Level() {
        try { bool muted; Get().GetMute(out muted); if (muted) return -1; float v; Get().GetScalar(out v); return (int)Math.Round(v * 100); }
        catch { volume = null; return -2; }
    }
    public static void Set(float level) { try { Get().SetMute(false, IntPtr.Zero); Get().SetScalar(Math.Max(0f, Math.Min(1f, level)), IntPtr.Zero); } catch { volume = null; } }
}
public static class MS {
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hwnd, int command);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int max);
    [StructLayout(LayoutKind.Sequential)] struct APPBARDATA { public int Size; public IntPtr Window; public uint Message; public uint Edge; public RECT Area; public IntPtr Param; }
    [DllImport("shell32.dll")] static extern IntPtr SHAppBarMessage(uint msg, ref APPBARDATA data);
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(uint action, uint param, ref RECT area, uint flags);
    public static void Show(IntPtr hwnd, int command) { ShowWindow(hwnd, command); }
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int w, int h, uint flags);
    // Moves a window directly behind another without taking focus.
    public static void PutBehind(IntPtr hwnd, IntPtr other) { SetWindowPos(hwnd, other, 0, 0, 0, 0, 0x13); }
    public static string Title(IntPtr hwnd) { StringBuilder b = new StringBuilder(256); GetWindowText(hwnd, b, 256); return b.ToString(); }
    [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint key, byte alpha, uint flags);
    [DllImport("user32.dll")] static extern bool GetLayeredWindowAttributes(IntPtr hwnd, out uint key, out byte alpha, out uint flags);
    [DllImport("gdi32.dll")] static extern IntPtr CreateRectRgn(int left, int top, int right, int bottom);
    [DllImport("user32.dll")] static extern int SetWindowRgn(IntPtr hwnd, IntPtr region, bool redraw);
    [DllImport("user32.dll")] static extern int GetWindowRgnBox(IntPtr hwnd, out RECT box);
    // An empty shape plus full transparency: nothing of the taskbar, not even its blur,
    // can be drawn or clicked when Windows slides it out.
    static void Fade(IntPtr h, bool show) {
        int style = GetWindowLong(h, -20);
        RECT box;
        if (!show && GetWindowRgnBox(h, out box) != 1) {
            Blur(h, 0, 0);
            SetWindowRgn(h, CreateRectRgn(0, 0, 0, 0), true);
        }
        if (show) {
            SetWindowRgn(h, IntPtr.Zero, true);
            if ((style & 0x80000) != 0) { SetLayeredWindowAttributes(h, 0, 255, 2); SetWindowLong(h, -20, style & ~0x80000); }
            ShowWindow(h, 5);
        } else {
            uint key, flags; byte alpha;
            if ((style & 0x80000) == 0) SetWindowLong(h, -20, style | 0x80000);
            else if (GetLayeredWindowAttributes(h, out key, out alpha, out flags) && alpha == 0 && (flags & 2) != 0) return;
            SetLayeredWindowAttributes(h, 0, 0, 2);
        }
    }
    public static void Taskbar(bool show) {
        IntPtr main = FindWindow("Shell_TrayWnd", null);
        if (main != IntPtr.Zero) Fade(main, show);
        IntPtr next = FindWindowEx(IntPtr.Zero, IntPtr.Zero, "Shell_SecondaryTrayWnd", null);
        while (next != IntPtr.Zero) { Fade(next, show); next = FindWindowEx(IntPtr.Zero, next, "Shell_SecondaryTrayWnd", null); }
    }
    public static bool GetAutoHide() { APPBARDATA d = new APPBARDATA(); d.Size = Marshal.SizeOf(typeof(APPBARDATA)); return (SHAppBarMessage(4, ref d).ToInt64() & 1) != 0; }
    public static void SetAutoHide(bool on) {
        APPBARDATA d = new APPBARDATA(); d.Size = Marshal.SizeOf(typeof(APPBARDATA));
        d.Window = FindWindow("Shell_TrayWnd", null); d.Param = new IntPtr(on ? 1 : 2); SHAppBarMessage(10, ref d);
    }
    // The part of the screen that maximised windows may use. Not saved to the user profile.
    public static RECT GetWorkArea() { RECT r = new RECT(); SystemParametersInfo(0x30, 0, ref r, 0); return r; }
    public static void SetWorkArea(int left, int top, int right, int bottom) {
        RECT r = new RECT(); r.Left = left; r.Top = top; r.Right = right; r.Bottom = bottom; SystemParametersInfo(0x2F, 0, ref r, 2);
    }
    // The Windows 10 volume pop-up. 6 hides it, 9 brings it back.
    public static void VolumeFlyout(int command) {
        IntPtr h = FindWindowEx(IntPtr.Zero, IntPtr.Zero, "NativeHWNDHost", null);
        while (h != IntPtr.Zero) {
            if ((GetWindowLong(h, -20) & 0x8) != 0 && FindWindowEx(h, IntPtr.Zero, "DirectUIHWND", null) != IntPtr.Zero
                && (command == 9 || !IsIconic(h))) ShowWindow(h, command);
            h = FindWindowEx(IntPtr.Zero, h, "NativeHWNDHost", null);
        }
    }
    public static bool IsShown(IntPtr hwnd) {
        int cloaked = 0;
        return hwnd != IntPtr.Zero && IsWindowVisible(hwnd) && (DwmGetInt(hwnd, 14, out cloaked, 4) != 0 || cloaked == 0);
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUT { public uint Size; public uint Time; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUT info);
    public static int IdleSeconds() {
        LASTINPUT i = new LASTINPUT(); i.Size = 8;
        if (!GetLastInputInfo(ref i)) return 0;
        return (int)(unchecked((uint)Environment.TickCount - i.Time) / 1000);
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    public static void Focus(IntPtr hwnd) {
        uint pid; uint other = GetWindowThreadProcessId(GetForegroundWindow(), out pid); uint me = GetCurrentThreadId();
        keybd_event(0xE8, 0, 0, UIntPtr.Zero); keybd_event(0xE8, 0, 2, UIntPtr.Zero);
        if (other != me) AttachThreadInput(me, other, true);
        SetForegroundWindow(hwnd);
        if (other != me) AttachThreadInput(me, other, false);
    }
    public static bool Unlocked = false;
    public static void WatchSession() {
        SystemEvents.SessionSwitch += delegate(object s, SessionSwitchEventArgs e) {
            if (e.Reason == SessionSwitchReason.SessionUnlock) Unlocked = true;
        };
    }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct AccentPolicy { public int State; public int Flags; public uint Color; public int Animation; }
    [StructLayout(LayoutKind.Sequential)] struct CompositionData { public int Attribute; public IntPtr Data; public int Size; }
    [DllImport("user32.dll")] static extern int SetWindowCompositionAttribute(IntPtr hwnd, ref CompositionData data);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hwnd, int id, uint mods, uint key);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hwnd, int id);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("dwmapi.dll", EntryPoint = "DwmGetWindowAttribute")] static extern int DwmGetInt(IntPtr hwnd, int attr, out int value, int size);
    delegate bool EnumProc(IntPtr hwnd, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct ANIMATIONINFO { public uint Size; public int MinAnimate; }
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(uint action, uint param, ref ANIMATIONINFO info, uint flags);
    // Flags 0 means the change is temporary and never saved to the user profile.
    public static int SwapAnimation(int on) {
        ANIMATIONINFO a = new ANIMATIONINFO(); a.Size = (uint)Marshal.SizeOf(typeof(ANIMATIONINFO));
        SystemParametersInfo(0x48, a.Size, ref a, 0);
        int old = a.MinAnimate; a.MinAnimate = on;
        SystemParametersInfo(0x49, a.Size, ref a, 0);
        return old;
    }
    // A normal app window: visible, not a dialog or tool window, with a title bar or minimise button.
    public static bool IsAppWindow(IntPtr hwnd) {
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd) || GetWindow(hwnd, 4) != IntPtr.Zero) return false;
        if ((GetWindowLong(hwnd, -20) & 0x80) != 0) return false;
        int style = GetWindowLong(hwnd, -16);
        if ((style & 0x00C00000) != 0x00C00000 && (style & 0x00020000) == 0) return false;
        int cloaked = 0;
        if (DwmGetInt(hwnd, 14, out cloaked, 4) == 0 && cloaked != 0) return false;
        string c = ClassOf(hwnd);
        if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd") return false;
        if (IsIconic(hwnd)) return true;
        RECT r = Bounds(hwnd);
        return r.Right - r.Left >= 250 && r.Bottom - r.Top >= 180;
    }
    public static long[] AppWindows() {
        System.Collections.Generic.List<long> list = new System.Collections.Generic.List<long>();
        EnumWindows(delegate(IntPtr h, IntPtr l) { if (IsAppWindow(h)) list.Add(h.ToInt64()); return true; }, IntPtr.Zero);
        return list.ToArray();
    }
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder name, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out RECT r, int size);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hwnd, int index, int value);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool LockWorkStation();
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr o);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint PrivateExtractIcons(string file, int index, int cx, int cy, IntPtr[] icons, uint[] ids, uint count, uint flags);

    public static string ClassOf(IntPtr hwnd) { StringBuilder b = new StringBuilder(256); GetClassName(hwnd, b, 256); return b.ToString(); }
    public static RECT Bounds(IntPtr hwnd) {
        RECT r;
        if (DwmGetWindowAttribute(hwnd, 9, out r, Marshal.SizeOf(typeof(RECT))) != 0) GetWindowRect(hwnd, out r);
        return r;
    }
    public static IntPtr ExtractIcon(string file, int index) {
        IntPtr[] h = new IntPtr[1]; uint[] id = new uint[1];
        uint n = PrivateExtractIcons(file, index, 128, 128, h, id, 1, 0);
        if (n == 0 || n == 0xFFFFFFFF) return IntPtr.Zero;
        return h[0];
    }
    public static void MediaKey(byte key) { keybd_event(key, 0, 1, UIntPtr.Zero); keybd_event(key, 0, 3, UIntPtr.Zero); }
    public static void Blur(IntPtr hwnd, int state, uint color) {
        AccentPolicy p = new AccentPolicy(); p.State = state; p.Flags = 2; p.Color = color;
        int size = Marshal.SizeOf(p); IntPtr ptr = Marshal.AllocHGlobal(size);
        try {
            Marshal.StructureToPtr(p, ptr, false);
            CompositionData d = new CompositionData(); d.Attribute = 19; d.Data = ptr; d.Size = size;
            SetWindowCompositionAttribute(hwnd, ref d);
        } finally { Marshal.FreeHGlobal(ptr); }
    }
}
'@
[MS]::SetProcessDPIAware() | Out-Null

$config = @{ Name = 'Wesh'; Island = $true; Welcome = $true; Animate = $true; ReplaceStart = $true; ReplaceVolume = $true; Glow = $true; Dock = $true }
if (Test-Path -LiteralPath $ConfigFile) {
    $read = Get-Content -LiteralPath $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($p in $read.PSObject.Properties) { $config[$p.Name] = $p.Value }
}

function New-Window([string]$body) {
    $text = '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" WindowStyle="None" ResizeMode="NoResize" AllowsTransparency="True" Background="Transparent" Topmost="True" ShowInTaskbar="False" FontFamily="Segoe UI" Foreground="White">' + $body + '</Window>'
    return [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$text)))
}
function Get-Handle($window) { return (New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle }
# While something is animating, slow background work waits so frames are not dropped.
$script:busyUntil = [datetime]::MinValue
function Start-Anim($target, $property, [double]$to, [int]$ms, [switch]$Bounce) {
    $end = (Get-Date).AddMilliseconds($ms + 60)
    if ($end -gt $script:busyUntil) { $script:busyUntil = $end }
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation
    $a.To = $to
    $a.Duration = [System.Windows.Duration][TimeSpan]::FromMilliseconds($ms)
    if ($Bounce) { $e = New-Object System.Windows.Media.Animation.BackEase; $e.Amplitude = 0.35 }
    else { $e = New-Object System.Windows.Media.Animation.CubicEase }
    $e.EasingMode = 'EaseOut'
    $a.EasingFunction = $e
    $target.BeginAnimation($property, $a)
}
function Get-Greeting {
    $h = (Get-Date).Hour
    if ($h -lt 12) { return 'Good morning' }
    if ($h -lt 17) { return 'Good afternoon' }
    return 'Good evening'
}

# ------------------------------------------------------------------ WinRT media info
$script:media = $null
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $script:asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    $task = $script:asTask.MakeGenericMethod($managerType).Invoke($null, @($managerType::RequestAsync()))
    if ($task.Wait(3000)) { $script:media = $task.Result }
} catch { }
function Get-NowPlaying {
    if ($null -eq $script:media) { return $null }
    try {
        $session = $script:media.GetCurrentSession()
        if ($null -eq $session) { return $null }
        $type = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
        $task = $script:asTask.MakeGenericMethod($type).Invoke($null, @($session.TryGetMediaPropertiesAsync()))
        if (-not $task.Wait(300) -or -not $task.Result.Title) { return $null }
        return @{ Title = $task.Result.Title; Artist = $task.Result.Artist }
    } catch { return $null }
}

# ------------------------------------------------------------------ frosted glass
# Blurs a grey copy of whatever is on screen, so the glass shows on any PC.
function Get-FrostBrush([int]$x, [int]$y, [int]$width, [int]$height) {
    try {
        $full = New-Object System.Drawing.Bitmap($width, $height)
        $g = [System.Drawing.Graphics]::FromImage($full)
        $g.CopyFromScreen($x, $y, 0, 0, $full.Size)
        $g.Dispose()
        $m = New-Object System.Drawing.Imaging.ColorMatrix
        $m.Matrix00 = 0.299; $m.Matrix01 = 0.299; $m.Matrix02 = 0.299
        $m.Matrix10 = 0.587; $m.Matrix11 = 0.587; $m.Matrix12 = 0.587
        $m.Matrix20 = 0.114; $m.Matrix21 = 0.114; $m.Matrix22 = 0.114
        $attr = New-Object System.Drawing.Imaging.ImageAttributes
        $attr.SetColorMatrix($m)
        $attr.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
        $w = [int][math]::Max(1, $width / 14); $h = [int][math]::Max(1, $height / 14)
        $tiny = New-Object System.Drawing.Bitmap($w, $h)
        $g = [System.Drawing.Graphics]::FromImage($tiny)
        $g.InterpolationMode = 'HighQualityBilinear'
        $dest = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
        $g.DrawImage($full, $dest, 0, 0, $width, $height, [System.Drawing.GraphicsUnit]::Pixel, $attr)
        $g.Dispose(); $attr.Dispose(); $full.Dispose()
        $source = ConvertTo-ImageSource $tiny
        $tiny.Dispose()
        $brush = New-Object System.Windows.Media.ImageBrush($source)
        $brush.Stretch = 'Fill'
        return $brush
    } catch { return $null }
}
$bubbleGlass = [Windows.Markup.XamlReader]::Parse('<LinearGradientBrush xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" StartPoint="0.1,0" EndPoint="0.7,1"><GradientStop Color="#99FFFFFF" Offset="0"/><GradientStop Color="#22FFFFFF" Offset="0.45"/><GradientStop Color="#12FFFFFF" Offset="0.75"/><GradientStop Color="#55FFFFFF" Offset="1"/></LinearGradientBrush>')
$bubbleEdge = [Windows.Markup.XamlReader]::Parse('<LinearGradientBrush xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#FFFFFFFF" Offset="0"/><GradientStop Color="#22FFFFFF" Offset="0.5"/><GradientStop Color="#BBFFFFFF" Offset="1"/></LinearGradientBrush>')

# ------------------------------------------------------------------ animated clock and welcome screen
# Shown after unlock and when idle. It is not a security lock: use Win+L for that.
$script:cover = $null
function Set-Loop($target, $property, [double]$from, [double]$to, [double]$seconds) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($from, $to, [System.Windows.Duration][TimeSpan]::FromSeconds($seconds))
    $a.AutoReverse = $true
    $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $a.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
    $a.EasingFunction.EasingMode = 'EaseInOut'
    $target.BeginAnimation($property, $a)
}
# Each digit rolls up into place when it changes.
function Update-CoverClock($w, [bool]$first) {
    $now = Get-Date
    $text = $now.ToString('HHmm', [Globalization.CultureInfo]::InvariantCulture)
    for ($i = 0; $i -lt 4; $i++) {
        $digit = $w.FindName("D$i")
        $new = [string]$text[$i]
        if ($digit.Text -eq $new) { continue }
        $digit.Text = $new
        $move = $digit.RenderTransform
        $delay = 0; if ($first) { $delay = 3300 + 110 * $i }
        $roll = New-Object System.Windows.Media.Animation.DoubleAnimation(190, 0, [System.Windows.Duration][TimeSpan]::FromMilliseconds(700))
        $roll.BeginTime = [TimeSpan]::FromMilliseconds($delay)
        $roll.EasingFunction = New-Object System.Windows.Media.Animation.BackEase
        $roll.EasingFunction.Amplitude = 0.4
        $roll.EasingFunction.EasingMode = 'EaseOut'
        if ($first) { $move.Y = 190 }
        $move.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $roll)
    }
    $w.FindName('Date').Text = $now.ToString('dddd, d MMMM')
    Start-Anim $w.FindName('Seconds') ([System.Windows.FrameworkElement]::WidthProperty) (420 * $now.Second / 59) 450
}
function Close-Cover {
    $w = $script:cover
    if ($null -eq $w -or $w.Tag.Closing) { return }
    $w.Tag.Closing = $true
    $w.Tag.Timer.Stop()
    Start-Anim $w.FindName('Slide') ([System.Windows.Media.TranslateTransform]::YProperty) (-$w.Height) 450
    Start-Anim $w.FindName('Root') ([System.Windows.UIElement]::OpacityProperty) 0 450
    $done = New-Object System.Windows.Threading.DispatcherTimer
    $done.Interval = [TimeSpan]::FromMilliseconds(470)
    $done.Tag = $w
    $done.Add_Tick({ $this.Stop(); $this.Tag.Close(); if ($script:cover -eq $this.Tag) { $script:cover = $null } })
    $done.Start()
}
function Show-Welcome {
    if ($null -ne $script:cover) { $script:cover.Tag.Timer.Stop(); $script:cover.Close(); $script:cover = $null }
    $digits = ''
    foreach ($i in 0..3) {
        if ($i -eq 2) { $digits += '<TextBlock Text=":" FontSize="170" FontFamily="Segoe UI Light" Margin="4,-14,4,14"/>' }
        $digits += "<Border Width=`"102`" Height=`"230`" ClipToBounds=`"True`"><TextBlock x:Name=`"D$i`" FontSize=`"170`" FontFamily=`"Segoe UI Light`" HorizontalAlignment=`"Center`"><TextBlock.RenderTransform><TranslateTransform/></TextBlock.RenderTransform></TextBlock></Border>"
    }
    $orbs = ''
    $places = @(@(520, '-0.05', '0.00'), @(380, '0.68', '0.45'), @(260, '0.18', '0.62'))
    for ($i = 0; $i -lt 3; $i++) {
        $size = $places[$i][0]
        $orbs += "<Ellipse x:Name=`"O$i`" Width=`"$size`" Height=`"$size`" HorizontalAlignment=`"Left`" VerticalAlignment=`"Top`"><Ellipse.Fill><RadialGradientBrush GradientOrigin=`"0.35,0.3`"><GradientStop Color=`"#66FFFFFF`" Offset=`"0`"/><GradientStop Color=`"#18FFFFFF`" Offset=`"0.7`"/><GradientStop Color=`"#00FFFFFF`" Offset=`"1`"/></RadialGradientBrush></Ellipse.Fill><Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform></Ellipse>"
    }
    $body = @'
<Grid x:Name="Root" Background="#FF050505">
  <Grid.RenderTransform><TranslateTransform x:Name="Slide"/></Grid.RenderTransform>
  <Canvas><Grid x:Name="Orbs">ORBS</Grid></Canvas>
  <Viewbox Stretch="Uniform" StretchDirection="DownOnly" Margin="30">
    <Grid Width="1000" Height="600">
      <Border x:Name="Pen" Width="0" Height="260" HorizontalAlignment="Left" VerticalAlignment="Center" ClipToBounds="True">
        <TextBlock x:Name="Hello" FontFamily="Segoe Script" FontSize="130" HorizontalAlignment="Left" VerticalAlignment="Center" TextWrapping="NoWrap"/>
      </Border>
      <StackPanel x:Name="Main" Opacity="0" VerticalAlignment="Center">
        <TextBlock x:Name="Date" FontSize="28" HorizontalAlignment="Center" Foreground="#DDFFFFFF"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">DIGITS</StackPanel>
        <Border Width="420" Height="4" CornerRadius="2" Background="#33FFFFFF">
          <Border x:Name="Seconds" Width="0" CornerRadius="2" Background="White" HorizontalAlignment="Left"/>
        </Border>
        <TextBlock x:Name="Who" FontSize="46" FontWeight="Light" HorizontalAlignment="Center" Margin="0,30,0,0"/>
      </StackPanel>
    </Grid>
  </Viewbox>
  <StackPanel x:Name="Hint" Opacity="0" VerticalAlignment="Bottom" HorizontalAlignment="Center" Margin="0,0,0,26">
    <TextBlock Text="Swipe up, click or press any key" FontSize="15" HorizontalAlignment="Center" Margin="0,0,0,12">
      <TextBlock.RenderTransform><TranslateTransform x:Name="Bob"/></TextBlock.RenderTransform>
    </TextBlock>
    <Border Width="170" Height="6" CornerRadius="3" Background="White"/>
  </StackPanel>
</Grid>
'@
    $w = New-Window ($body.Replace('ORBS', $orbs).Replace('DIGITS', $digits))
    $script:cover = $w
    $w.Width = [System.Windows.SystemParameters]::PrimaryScreenWidth
    $w.Height = [System.Windows.SystemParameters]::PrimaryScreenHeight
    $w.Left = 0; $w.Top = 0
    $orbGrid = $w.FindName('Orbs'); $orbGrid.Width = $w.Width; $orbGrid.Height = $w.Height
    for ($i = 0; $i -lt 3; $i++) {
        $orb = $w.FindName("O$i")
        $orb.Margin = New-Object System.Windows.Thickness(([double]$places[$i][1] * $w.Width), ([double]::Parse($places[$i][2], [Globalization.CultureInfo]::InvariantCulture) * $w.Height), 0, 0)
        $move = $orb.RenderTransform
        Set-Loop $move ([System.Windows.Media.TranslateTransform]::XProperty) -60 90 (7 + 2 * $i)
        Set-Loop $move ([System.Windows.Media.TranslateTransform]::YProperty) 50 -70 (9 + $i)
    }
    # "Handwriting" reveal: the clip grows from left to right.
    $hello = $w.FindName('Hello')
    $hello.Text = "Hello, $($config.Name)"
    $hello.Measure((New-Object System.Windows.Size([double]::PositiveInfinity, [double]::PositiveInfinity)))
    $length = $hello.DesiredSize.Width + 20
    if ($length -gt 980) { $hello.FontSize = [math]::Floor(130 * 980 / $length); $length = 980 }
    $pen = $w.FindName('Pen')
    $pen.Margin = New-Object System.Windows.Thickness(((1000 - $length) / 2), 0, 0, 0)
    Start-Anim $pen ([System.Windows.FrameworkElement]::WidthProperty) $length 2200
    $w.FindName('Who').Text = "Welcome, $($config.Name)"
    $w.Tag = @{ Closing = $false; Step = 0; Timer = $null; DragFrom = $null }
    $w.Add_KeyDown({ if ("$($_.Key)" -ne 'None') { Close-Cover } })
    $w.Add_MouseLeftButtonDown({ $this.Tag.DragFrom = $_.GetPosition($this).Y - $this.FindName('Slide').Y; [void]$this.CaptureMouse() })
    $w.Add_MouseMove({
        if ($null -eq $this.Tag.DragFrom -or $this.Tag.Closing) { return }
        $slide = $this.FindName('Slide')
        # The screen follows the pointer upward, like swiping on a phone.
        $slide.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
        $slide.Y = [math]::Min(0, $_.GetPosition($this).Y - $this.Tag.DragFrom)
    })
    $w.Add_MouseLeftButtonUp({
        if ($null -eq $this.Tag.DragFrom) { return }
        $this.Tag.DragFrom = $null; $this.ReleaseMouseCapture()
        $y = $this.FindName('Slide').Y
        if ($y -lt -90 -or $y -gt -6) { Close-Cover }
        else { Start-Anim $this.FindName('Slide') ([System.Windows.Media.TranslateTransform]::YProperty) 0 350 -Bounce }
    })
    $w.Add_Closed({ $this.Tag.Timer.Stop(); if ($script:cover -eq $this) { $script:cover = $null } })
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $timer.Tag = $w
    $timer.Add_Tick({
        $w = $this.Tag
        $w.Tag.Step++
        if ($w.Tag.Step -eq 6) {
            Start-Anim $w.FindName('Pen') ([System.Windows.UIElement]::OpacityProperty) 0 500
            Start-Anim $w.FindName('Main') ([System.Windows.UIElement]::OpacityProperty) 1 900
            Start-Anim $w.FindName('Hint') ([System.Windows.UIElement]::OpacityProperty) 1 1500
        }
        if ($w.Tag.Step -ge 14) { Update-CoverClock $w $false }
    })
    $w.Tag.Timer = $timer
    Update-CoverClock $w $true
    Set-Loop $w.FindName('Bob') ([System.Windows.Media.TranslateTransform]::YProperty) 0 -9 1.1
    $w.Show()
    [MS]::Focus((Get-Handle $w))
    [void]$w.Activate()
    $timer.Start()
}

# ------------------------------------------------------------------ automatic open and close animations
function New-Overlay($rect, [string]$body) {
    $w = New-Window $body
    $w.Left = $rect.Left / $script:scale
    $w.Top = $rect.Top / $script:scale - 120
    $w.Width = ($rect.Right - $rect.Left) / $script:scale
    $w.Height = ($rect.Bottom - $rect.Top) / $script:scale + 240
    $w.ShowActivated = $false
    # Clicks pass straight through and the overlay never takes focus.
    $w.Add_SourceInitialized({
        $h = Get-Handle $this
        [void][MS]::SetWindowLong($h, -20, ([MS]::GetWindowLong($h, -20) -bor 0x080000A0))
    })
    return $w
}
function Show-PageClose($picture, $rect) {
    $w = New-Overlay $rect @'
<Grid Margin="0,120">
  <Grid RenderTransformOrigin="0,0.5">
    <Grid.RenderTransform><TransformGroup><ScaleTransform x:Name="Turn"/><SkewTransform x:Name="Lift"/></TransformGroup></Grid.RenderTransform>
    <Image x:Name="Shot" Stretch="Fill"/>
    <Border x:Name="Shade" Opacity="0">
      <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
        <GradientStop Color="#EE000000" Offset="0"/><GradientStop Color="#33000000" Offset="0.65"/><GradientStop Color="#CCFFFFFF" Offset="0.93"/><GradientStop Color="#44000000" Offset="1"/></LinearGradientBrush></Border.Background>
    </Border>
  </Grid>
</Grid>
'@
    $w.FindName('Shot').Source = $picture
    # Cache the page as one picture so turning it stays smooth.
    $sheet = $w.Content.Children[0]
    $sheet.CacheMode = New-Object System.Windows.Media.BitmapCache
    $w.Show()
    Start-Turn $w.FindName('Turn') ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 0 560
    Start-Turn $w.FindName('Lift') ([System.Windows.Media.SkewTransform]::AngleYProperty) -14 560
    Start-Turn $w.FindName('Shade') ([System.Windows.UIElement]::OpacityProperty) 1 450
    Start-Turn $sheet ([System.Windows.UIElement]::OpacityProperty) 0 580
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(600)
    $t.Tag = $w
    $t.Add_Tick({ $this.Stop(); $this.Tag.Close() })
    $t.Start()
}
# Starts gently and ends gently.
function Start-Turn($target, $property, [double]$to, [int]$ms) {
    $script:busyUntil = (Get-Date).AddMilliseconds($ms + 80)
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation
    $a.To = $to
    $a.Duration = [System.Windows.Duration][TimeSpan]::FromMilliseconds($ms)
    $e = New-Object System.Windows.Media.Animation.CubicEase; $e.EasingMode = 'EaseInOut'
    $a.EasingFunction = $e
    $target.BeginAnimation($property, $a)
}
# The window shrinks and drops towards the taskbar when minimised.
function Show-Minimise($picture, $rect) {
    $w = New-Overlay $rect @'
<Grid Margin="0,120">
  <Image x:Name="Shot" Stretch="Fill" RenderTransformOrigin="0,1">
    <Image.RenderTransform><TransformGroup><ScaleTransform x:Name="Size"/><TranslateTransform x:Name="Drop"/></TransformGroup></Image.RenderTransform>
  </Image>
</Grid>
'@
    $image = $w.FindName('Shot'); $image.Source = $picture
    $image.CacheMode = New-Object System.Windows.Media.BitmapCache
    $w.Show()
    Start-Turn $w.FindName('Size') ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 0.05 420
    Start-Turn $w.FindName('Size') ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 0.05 420
    Start-Turn $w.FindName('Drop') ([System.Windows.Media.TranslateTransform]::YProperty) 100 420
    Start-Turn $image ([System.Windows.UIElement]::OpacityProperty) 0 420
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(440)
    $t.Tag = $w
    $t.Add_Tick({ $this.Stop(); $this.Tag.Close() })
    $t.Start()
}
# A glass page unfolds over the new window, then fades to reveal the app.
function Show-PageOpen($rect) {
    $w = New-Overlay $rect @'
<Grid Margin="0,120">
  <Border x:Name="Page" CornerRadius="14" BorderThickness="1.5" RenderTransformOrigin="0,0.5">
    <Border.RenderTransform><TransformGroup><ScaleTransform x:Name="Turn" ScaleX="0.08"/><SkewTransform x:Name="Lift" AngleY="-10"/></TransformGroup></Border.RenderTransform>
    <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#FA454545" Offset="0"/><GradientStop Color="#FA050505" Offset="0.55"/><GradientStop Color="#FA262626" Offset="1"/></LinearGradientBrush></Border.Background>
    <Border.BorderBrush><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#CCFFFFFF" Offset="0"/><GradientStop Color="#18FFFFFF" Offset="0.5"/><GradientStop Color="#88FFFFFF" Offset="1"/></LinearGradientBrush></Border.BorderBrush>
  </Border>
</Grid>
'@
    $w.Show()
    Start-Anim $w.FindName('Turn') ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 380
    Start-Anim $w.FindName('Lift') ([System.Windows.Media.SkewTransform]::AngleYProperty) 0 380
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(400)
    $t.Tag = @{ Window = $w; Fading = $false }
    $t.Add_Tick({
        if (-not $this.Tag.Fading) {
            $this.Tag.Fading = $true
            Start-Anim $this.Tag.Window.FindName('Page') ([System.Windows.UIElement]::OpacityProperty) 0 260
            $this.Interval = [TimeSpan]::FromMilliseconds(280)
        } else { $this.Stop(); $this.Tag.Window.Close() }
    })
    $t.Start()
}
function Test-AppWindow([IntPtr]$hwnd) {
    if (-not [MS]::IsAppWindow($hwnd)) { return $false }
    $owner = [uint32]0
    [void][MS]::GetWindowThreadProcessId($hwnd, [ref]$owner)
    return $owner -ne $PID
}
$script:known = @{}
$script:current = [IntPtr]::Zero
$script:shot = $null
$script:shotRect = $null
$script:nextShot = [datetime]::MaxValue
function Save-Snapshot {
    $r = [MS]::Bounds($script:current)
    $width = $r.Right - $r.Left; $height = $r.Bottom - $r.Top
    if ($width -lt 50 -or $height -lt 50) { return }
    $bmp = New-Object System.Drawing.Bitmap($width, $height)
    try {
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size) } finally { $g.Dispose() }
        # Keep it only if the window did not close while it was being captured.
        if ([MS]::IsWindowVisible($script:current)) {
            $script:shot = ConvertTo-ImageSource $bmp
            $script:shotRect = $r
        }
    } finally { $bmp.Dispose() }
}
function Watch-Windows {
    $now = Get-Date
    if ($script:current -ne [IntPtr]::Zero -and -not [MS]::IsWindowVisible($script:current)) {
        $script:known.Remove($script:current.ToInt64())
        if ($null -ne $script:shot) { Show-PageClose $script:shot $script:shotRect }
        $script:current = [IntPtr]::Zero
        $script:shot = $null
    }
    if ($script:current -ne [IntPtr]::Zero -and [MS]::IsIconic($script:current)) {
        if ($null -ne $script:shot) { Show-Minimise $script:shot $script:shotRect }
        # Forget it, so bringing it back plays the opening animation.
        $script:known.Remove($script:current.ToInt64())
        $script:current = [IntPtr]::Zero
        $script:shot = $null
    }
    $front = [MS]::GetForegroundWindow()
    if (-not (Test-AppWindow $front) -or [MS]::IsIconic($front)) { return }
    if ($front -ne $script:current) {
        $script:current = $front
        $script:shot = $null
        $script:nextShot = $now.AddMilliseconds(150)
        if (-not $script:known.ContainsKey($front.ToInt64())) {
            $script:known[$front.ToInt64()] = $true
            Show-PageOpen ([MS]::Bounds($front))
            # Wait for the page to fade before photographing the window.
            $script:nextShot = $now.AddMilliseconds(900)
        }
    }
    if ($now -ge $script:nextShot -and $now -gt $script:busyUntil -and -not [MS]::IsIconic($front)) {
        Save-Snapshot
        $script:nextShot = $now.AddMilliseconds(1200)
    }
}

function ConvertTo-ImageSource([System.Drawing.Bitmap]$bmp) {
    $h = $bmp.GetHbitmap()
    try {
        $source = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHBitmap($h, [IntPtr]::Zero,
            [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
        $source.Freeze()
        return $source
    } finally { [void][MS]::DeleteObject($h) }
}

# ------------------------------------------------------------------ neon snake light
# Four coloured lights chase each other round a rounded border.
function Start-Neon($layer, [double]$width, [double]$height, [double]$radius, [double]$seconds) {
    if ($null -ne $layer.Tag) { $layer.Tag.Stop() }
    $layer.Children.Clear()
    # Same thickness position and corner curve as the border it sits on.
    $thick = 2.0
    $radius = [math]::Max(1, [math]::Min($radius - $thick / 2, ($height - $thick) / 2))
    $length = 2 * ($width - $thick + $height - $thick) - (8 - 2 * [math]::PI) * $radius
    $i = 0
    foreach ($hex in '#FF00E5FF', '#FFFF2BD6', '#FFFFE600', '#FF39FF88') {
        $color = [System.Windows.Media.ColorConverter]::ConvertFromString($hex)
        $line = New-Object System.Windows.Shapes.Rectangle
        $line.RadiusX = $radius; $line.RadiusY = $radius
        $line.Width = $width; $line.Height = $height
        $line.Stroke = New-Object System.Windows.Media.SolidColorBrush($color)
        $line.StrokeThickness = $thick; $line.StrokeDashCap = 'Round'
        $dashes = New-Object System.Windows.Media.DoubleCollection
        $dashes.Add($length * 0.2 / $thick); $dashes.Add($length * 0.8 / $thick)
        $line.StrokeDashArray = $dashes
        $glow = New-Object System.Windows.Media.Effects.DropShadowEffect
        $glow.Color = $color; $glow.ShadowDepth = 0; $glow.BlurRadius = 10; $glow.Opacity = 1
        $line.Effect = $glow
        $from = - $i * $length / 4 / $thick
        $run = New-Object System.Windows.Media.Animation.DoubleAnimation($from, ($from - $length / $thick), [System.Windows.Duration][TimeSpan]::FromSeconds(1.3))
        $run.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $line.BeginAnimation([System.Windows.Shapes.Shape]::StrokeDashOffsetProperty, $run)
        [void]$layer.Children.Add($line)
        $i++
    }
    $layer.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    $layer.Opacity = 1
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds($seconds)
    $timer.Tag = @{ Layer = $layer; Fading = $false }
    $timer.Add_Tick({
        if (-not $this.Tag.Fading) {
            $this.Tag.Fading = $true
            Start-Anim $this.Tag.Layer ([System.Windows.UIElement]::OpacityProperty) 0 400
            $this.Interval = [TimeSpan]::FromMilliseconds(420)
        } else { $this.Stop(); $this.Tag.Layer.Children.Clear(); $this.Tag.Layer.Tag = $null }
    })
    $layer.Tag = $timer
    $timer.Start()
}

# ------------------------------------------------------------------ Orbit start screen
$script:iconCache = @{}
$script:showAll = $false
$script:allApps = @()
function Get-AppImage([string]$id) {
    if ($script:iconCache.ContainsKey($id)) { return $script:iconCache[$id] }
    $image = $null
    try {
        $pixels = [ShellIcon]::Grey("shell:AppsFolder\$id", 256, $id.Contains('!'))
        if ($null -ne $pixels) {
            $side = [int][math]::Sqrt($pixels.Length / 4)
            $image = [System.Windows.Media.Imaging.BitmapSource]::Create($side, $side, 96, 96,
                [System.Windows.Media.PixelFormats]::Pbgra32, $null, $pixels, $side * 4)
            $image.Freeze()
        }
    } catch { }
    $script:iconCache[$id] = $image
    return $image
}
# The same list Windows shows in Start, including Store apps.
function Get-AllApps {
    $folder = (New-Object -ComObject Shell.Application).NameSpace('shell:AppsFolder')
    return @($folder.Items() | Where-Object { $_.Name -notmatch 'uninstall' -and $_.Path -notmatch '^https?:' } |
        ForEach-Object { New-Object PSObject -Property @{ Name = [string]$_.Name; Path = [string]$_.Path } } |
        Sort-Object Name)
}
$script:pins = @()
if (Test-Path -LiteralPath $PinFile) {
    $stored = Get-Content -LiteralPath $PinFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $script:pins = @($stored | Where-Object { $_ })
}

$orbit = New-Window @'
<Grid x:Name="Root" Background="#EE151515" RenderTransformOrigin="0.5,0.5">
  <Grid.RenderTransform><ScaleTransform x:Name="Zoom"/></Grid.RenderTransform>
  <Border IsHitTestVisible="False">
    <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#55FFFFFF" Offset="0"/><GradientStop Color="#66000000" Offset="0.3"/><GradientStop Color="#99000000" Offset="0.75"/><GradientStop Color="#44FFFFFF" Offset="1"/></LinearGradientBrush></Border.Background>
  </Border>
  <DockPanel Margin="40,30">
    <StackPanel DockPanel.Dock="Top" HorizontalAlignment="Center">
      <Grid x:Name="Crown" Width="540" Height="196" RenderTransformOrigin="0.5,0">
        <Grid.RenderTransform><ScaleTransform x:Name="CrownScale"/></Grid.RenderTransform>
        <Border Margin="10" CornerRadius="48" BorderThickness="1.2" Background="#CC000000" BorderBrush="#66FFFFFF">
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="Clock" FontSize="48" FontWeight="Light" HorizontalAlignment="Center"/>
            <TextBlock x:Name="Hello" FontSize="15" Foreground="#CCFFFFFF" HorizontalAlignment="Center"/>
            <Border CornerRadius="20" Width="420" Height="40" Margin="0,10,0,0" Background="#26FFFFFF" BorderBrush="#77FFFFFF" BorderThickness="1">
              <TextBox x:Name="Search" Background="Transparent" Foreground="White" CaretBrush="White" BorderThickness="0" FontSize="16" Margin="18,0" VerticalAlignment="Center" TextAlignment="Center"/>
            </Border>
          </StackPanel>
        </Border>
        <Grid x:Name="CrownNeon" Margin="10" IsHitTestVisible="False"/>
      </Grid>
      <TextBlock x:Name="Tip" FontSize="12" Foreground="#CCFFFFFF" HorizontalAlignment="Center"/>
    </StackPanel>
    <WrapPanel x:Name="Dock" DockPanel.Dock="Bottom" HorizontalAlignment="Center" Margin="0,12,0,0"/>
    <ScrollViewer VerticalScrollBarVisibility="Auto" Margin="0,22,0,0">
      <StackPanel x:Name="Hive" HorizontalAlignment="Center"/>
    </ScrollViewer>
  </DockPanel>
</Grid>
'@
$hive = $orbit.FindName('Hive')
$searchBox = $orbit.FindName('Search')

$script:orbitClosing = $false
$script:orbitTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:orbitTimer.Interval = [TimeSpan]::FromMilliseconds(230)
$script:orbitTimer.Add_Tick({ $this.Stop(); if ($script:orbitClosing) { $script:orbitClosing = $false; $orbit.Hide() } })
function Set-OrbitZoom([double]$to, [int]$ms) {
    $zoom = $orbit.FindName('Zoom')
    Start-Anim $zoom ([System.Windows.Media.ScaleTransform]::ScaleXProperty) $to $ms
    Start-Anim $zoom ([System.Windows.Media.ScaleTransform]::ScaleYProperty) $to $ms
}
# Fades and shrinks away instead of vanishing.
function Close-Orbit {
    if (-not $orbit.IsVisible -or $script:orbitClosing) { return }
    $script:orbitClosing = $true
    Set-OrbitZoom 0.9 220
    Start-Anim $orbit ([System.Windows.UIElement]::OpacityProperty) 0 220
    $script:orbitTimer.Start()
}
function Open-App([string]$path) {
    Close-Orbit
    Start-Process explorer.exe -ArgumentList "`"shell:AppsFolder\$path`""
}
function Confirm-Power([string]$text) {
    $orbit.Hide()
    return [System.Windows.MessageBox]::Show("$text Unsaved work may be lost.", 'MonoGlass', 'YesNo', 'Warning') -eq 'Yes'
}
function Add-DockButton([string]$text, [string]$tag) {
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = '17'; $b.Background = '#2EFFFFFF'; $b.BorderBrush = '#66FFFFFF'; $b.BorderThickness = '1'
    $b.Padding = '16,7'; $b.Margin = '4'; $b.Cursor = 'Hand'; $b.Tag = $tag
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text
    $b.Child = $t
    $b.Add_MouseLeftButtonUp({
        $_.Handled = $true
        switch ($this.Tag) {
            'all'      { $script:showAll = -not $script:showAll
                         if ($script:showAll) { $this.Child.Text = 'Favourites view' } else { $this.Child.Text = 'All apps' }
                         Update-Hive }
            'files'    { $orbit.Hide(); Start-Process explorer.exe 'shell:MyComputerFolder' }
            'pictures' { $orbit.Hide(); Start-Process explorer.exe 'shell:My Pictures' }
            'downloads'{ $orbit.Hide(); Start-Process explorer.exe 'shell:Downloads' }
            'settings' { $orbit.Hide(); Start-Process 'ms-settings:' }
            'snip'     { $orbit.Hide(); Start-Process 'ms-screenclip:' }
            'wifi'     { $orbit.Hide(); Start-Process 'ms-availablenetworks:' }
            'blue'     { $orbit.Hide(); Start-Process 'ms-settings:bluetooth' }
            'lock'     { $orbit.Hide(); [void][MS]::LockWorkStation() }
            'sleep'    { $orbit.Hide(); [void][System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false) }
            'restart'  { if (Confirm-Power 'Restart the laptop?') { Start-Process shutdown.exe '/r /t 0' } }
            'off'      { if (Confirm-Power 'Shut down the laptop?') { Start-Process shutdown.exe '/s /t 0' } }
        }
    })
    [void]$orbit.FindName('Dock').Children.Add($b)
}
Add-DockButton 'All apps' 'all'
Add-DockButton 'Files' 'files'
Add-DockButton 'Pictures' 'pictures'
Add-DockButton 'Downloads' 'downloads'
Add-DockButton 'Settings' 'settings'
Add-DockButton 'Wi-Fi' 'wifi'
Add-DockButton 'Bluetooth' 'blue'
Add-DockButton 'Snip' 'snip'
Add-DockButton 'Lock' 'lock'
Add-DockButton 'Sleep' 'sleep'
Add-DockButton 'Restart' 'restart'
Add-DockButton 'Shut down' 'off'
function New-Bubble($app) {
    $pinned = $script:pins -contains $app.Path
    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Width = 118; $stack.Margin = '4,2'; $stack.Cursor = 'Hand'; $stack.Background = 'Transparent'; $stack.Tag = $app.Path
    $circle = New-Object System.Windows.Controls.Border
    $circle.Width = 82; $circle.Height = 82; $circle.CornerRadius = '41'; $circle.BorderThickness = '1.5'
    $circle.Background = $bubbleGlass; $circle.BorderBrush = $bubbleEdge
    if ($pinned) { $circle.Background = '#66FFFFFF'; $circle.BorderBrush = '#FFFFFFFF' }
    $source = Get-AppImage $app.Path
    if ($null -ne $source) {
        $img = New-Object System.Windows.Controls.Image
        $img.Source = $source; $img.Width = 44; $img.Height = 44
        $circle.Child = $img
    } else {
        $letter = New-Object System.Windows.Controls.TextBlock
        $letter.Text = $app.Name.Substring(0, 1); $letter.FontSize = 30
        $letter.HorizontalAlignment = 'Center'; $letter.VerticalAlignment = 'Center'
        $circle.Child = $letter
    }
    $label = New-Object System.Windows.Controls.TextBlock
    $label.Text = $app.Name; $label.FontSize = 12; $label.TextAlignment = 'Center'
    $label.TextTrimming = 'CharacterEllipsis'; $label.Margin = '0,6,0,0'
    [void]$stack.Children.Add($circle)
    [void]$stack.Children.Add($label)
    $grow = New-Object System.Windows.Media.ScaleTransform(1, 1)
    $circle.RenderTransformOrigin = '0.5,0.5'; $circle.RenderTransform = $grow
    $stack.Add_MouseEnter({
        $t = $this.Children[0].RenderTransform
        Start-Anim $t ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1.14 220 -Bounce
        Start-Anim $t ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1.14 220 -Bounce
    })
    $stack.Add_MouseLeave({
        $t = $this.Children[0].RenderTransform
        Start-Anim $t ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 180
        Start-Anim $t ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1 180
    })
    $stack.Add_MouseLeftButtonUp({ $_.Handled = $true; Open-App $this.Tag })
    $stack.Add_MouseRightButtonUp({
        $_.Handled = $true
        $p = [string]$this.Tag
        if ($script:pins -contains $p) { $script:pins = @($script:pins | Where-Object { $_ -ne $p }) }
        else { $script:pins = @($script:pins) + $p }
        ConvertTo-Json -InputObject @($script:pins) | Set-Content -LiteralPath $PinFile -Encoding UTF8
        Update-Hive
    })
    return $stack
}
function Update-Hive {
    $hive.Children.Clear()
    $text = $searchBox.Text.Trim()
    $script:answer = $null
    if ($text -match '^[\d\s\.\+\-\*/\(\)%]+$' -and $text -match '\d\s*\)?\s*[\+\-\*/%]\s*\(?\s*\d') {
        try { $script:answer = (New-Object System.Data.DataTable).Compute(($text -replace '(?<![\d.])(\d+)(?![\d.])', '$1.0'), '') } catch { }
    }
    $found = @($script:allApps | Where-Object { -not $text -or $_.Name.IndexOf($text, [StringComparison]::CurrentCultureIgnoreCase) -ge 0 })
    $ordered = @($found | Where-Object { $script:pins -contains $_.Path }) + @($found | Where-Object { $script:pins -notcontains $_.Path })
    $limit = 28; if ($script:showAll -or $text) { $limit = 60 }
    if ($script:showAll -and -not $text) { $limit = 1000 }
    $script:shown = @($ordered | Select-Object -First $limit)
    $tip = $orbit.FindName('Tip')
    if ($null -ne $script:answer) { $tip.Text = "= $($script:answer)    (Enter copies the answer)" }
    elseif ($text -and -not $script:shown.Count) { $tip.Text = "No app found. Press Enter to search the web for '$text'" }
    else { $tip.Text = 'Search apps or type a sum  |  Right-click pins or unpins  |  Esc closes' }
    $perRow = [math]::Max(3, [math]::Min(8, [int][math]::Floor(($orbit.Width - 120) / 126)))
    $i = 0; $rowNumber = 0
    while ($i -lt $script:shown.Count) {
        # Alternate row lengths to make the honeycomb shape.
        $take = $perRow; if ($rowNumber % 2) { $take = $perRow - 1 }
        $row = New-Object System.Windows.Controls.StackPanel
        $row.Orientation = 'Horizontal'; $row.HorizontalAlignment = 'Center'; $row.Margin = '0,0,0,6'
        for ($n = 0; $n -lt $take -and $i -lt $script:shown.Count; $n++) {
            $bubble = New-Bubble $script:shown[$i]
            # Bubbles appear one after another.
            if ($i -lt 40 -and -not $searchBox.Text) {
                $bubble.Opacity = 0
                $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [System.Windows.Duration][TimeSpan]::FromMilliseconds(260))
                $fade.BeginTime = [TimeSpan]::FromMilliseconds(18 * $i)
                $bubble.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
            }
            [void]$row.Children.Add($bubble); $i++
        }
        [void]$hive.Children.Add($row)
        $rowNumber++
    }
}
function Show-Orbit {
    if ($orbit.IsVisible -and -not $script:orbitClosing) { Close-Orbit; return }
    $script:orbitTimer.Stop(); $script:orbitClosing = $false
    # The app list is reused for five minutes so Orbit opens quickly.
    if (-not $script:allApps.Count -or ((Get-Date) - $script:appsRead).TotalMinutes -gt 5) {
        $script:allApps = @(Get-AllApps); $script:appsRead = Get-Date
    }
    $orbit.Width = [System.Windows.SystemParameters]::WorkArea.Width
    $orbit.Height = [System.Windows.SystemParameters]::WorkArea.Height
    $orbit.Left = [System.Windows.SystemParameters]::WorkArea.Left + 3
    $orbit.Width -= 3
    $orbit.Top = [System.Windows.SystemParameters]::WorkArea.Top
    $orbit.FindName('Clock').Text = Get-Date -Format 'HH:mm'
    $charge = [int][math]::Min(100, [math]::Round([System.Windows.Forms.SystemInformation]::PowerStatus.BatteryLifePercent * 100))
    $orbit.FindName('Hello').Text = "$(Get-Greeting), $($config.Name)  |  $(Get-Date -Format 'ddd d MMM')  |  $charge%"
    $searchBox.Text = ''
    Update-Hive
    $frost = Get-FrostBrush ([int]($orbit.Left * $script:scale)) ([int]($orbit.Top * $script:scale)) ([int]($orbit.Width * $script:scale)) ([int]($orbit.Height * $script:scale))
    if ($null -ne $frost) { $orbit.FindName('Root').Background = $frost }
    $orbit.Opacity = 0
    $zoom = $orbit.FindName('Zoom')
    foreach ($axis in [System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty) {
        $zoom.BeginAnimation($axis, $null); $zoom.SetValue($axis, [double]1.12)
    }
    $orbit.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    $orbit.Opacity = 0
    $orbit.Show()
    Set-OrbitZoom 1 420
    $h = Get-Handle $orbit
    [MS]::Focus($h)
    [void]$orbit.Activate()
    [void]$searchBox.Focus()
    Start-Anim $orbit ([System.Windows.UIElement]::OpacityProperty) 1 250
    # The header grows out like the island, ringed by the neon light.
    $grow = $orbit.FindName('CrownScale')
    $grow.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
    $grow.ScaleX = 0.35
    Start-Anim $grow ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 600 -Bounce
    Start-Neon $orbit.FindName('CrownNeon') 520 176 48 3
}
$searchBox.Add_TextChanged({ if ($orbit.IsVisible) { Update-Hive } })
$orbit.Add_PreviewKeyDown({
    if ($_.Key -eq 'Escape') { Close-Orbit }
    elseif ($_.Key -eq 'Return') {
        $text = $searchBox.Text.Trim()
        if ($null -ne $script:answer) { [System.Windows.Clipboard]::SetText("$($script:answer)"); $orbit.Hide() }
        elseif ($script:shown.Count) { Open-App $script:shown[0].Path }
        elseif ($text) { $orbit.Hide(); Start-Process ('https://www.bing.com/search?q=' + [Uri]::EscapeDataString($text)) }
    }
})
# Only a click on the empty background closes Orbit.
$orbit.FindName('Root').Add_MouseLeftButtonDown({ if ($_.OriginalSource -eq $this) { Close-Orbit } })
$orbit.Add_Deactivated({ Close-Orbit })
$orbit.Add_Closing({ $_.Cancel = $true; $orbit.Hide() })

# ------------------------------------------------------------------ the island
$island = New-Window @'
<Grid>
  <Border x:Name="Pill" Width="210" Height="36" CornerRadius="18" VerticalAlignment="Top" HorizontalAlignment="Center" Margin="0,10,0,0" BorderThickness="1.2" ClipToBounds="True">
    <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
      <GradientStop Color="#D9808080" Offset="0"/><GradientStop Color="#C4101010" Offset="0.3"/><GradientStop Color="#B8000000" Offset="0.8"/><GradientStop Color="#C9606060" Offset="1"/></LinearGradientBrush></Border.Background>
    <Border.BorderBrush><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#BBFFFFFF" Offset="0"/><GradientStop Color="#14FFFFFF" Offset="0.5"/><GradientStop Color="#66FFFFFF" Offset="1"/></LinearGradientBrush></Border.BorderBrush>
    <Grid>
      <Grid x:Name="Small" Margin="16,0">
        <TextBlock x:Name="Left" VerticalAlignment="Center" FontWeight="SemiBold" FontSize="13"/>
        <TextBlock x:Name="Right" VerticalAlignment="Center" HorizontalAlignment="Right" FontSize="13"/>
      </Grid>
      <TextBlock x:Name="Alert" Visibility="Collapsed" VerticalAlignment="Center" HorizontalAlignment="Center" Margin="18,0" FontSize="14" TextTrimming="CharacterEllipsis"/>
      <StackPanel x:Name="Big" Visibility="Collapsed" Width="400" Margin="0,12,0,0" VerticalAlignment="Top">
        <Grid>
          <TextBlock x:Name="Hello" FontSize="17" FontWeight="SemiBold"/>
          <TextBlock x:Name="Stats" HorizontalAlignment="Right" VerticalAlignment="Center" FontSize="12" Foreground="#BBFFFFFF"/>
        </Grid>
        <ProgressBar x:Name="Power" Height="4" Margin="0,8" Maximum="100" Foreground="White" Background="#33FFFFFF" BorderThickness="0"/>
        <TextBlock x:Name="Song" FontSize="14" TextTrimming="CharacterEllipsis" HorizontalAlignment="Center"/>
        <TextBlock x:Name="Artist" FontSize="12" Foreground="#99FFFFFF" TextTrimming="CharacterEllipsis" HorizontalAlignment="Center"/>
        <StackPanel x:Name="Media" Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,6"/>
        <WrapPanel x:Name="Tools" HorizontalAlignment="Center"/>
      </StackPanel>
      <StackPanel x:Name="Sound" Visibility="Collapsed" Width="400" VerticalAlignment="Center">
        <DockPanel>
          <StackPanel x:Name="Bars" DockPanel.Dock="Left" Orientation="Horizontal" Height="34" Margin="0,0,14,0"/>
          <TextBlock x:Name="Percent" DockPanel.Dock="Right" FontSize="22" FontWeight="Light" VerticalAlignment="Center" Margin="12,0,0,0"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="Track" FontSize="14" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
            <TextBlock x:Name="By" FontSize="12" Foreground="#99FFFFFF" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </DockPanel>
        <Border x:Name="Slider" Width="400" Height="12" CornerRadius="6" Background="#33FFFFFF" Margin="0,12,0,10" Cursor="Hand">
          <Border x:Name="Fill" HorizontalAlignment="Left" Width="0" CornerRadius="6" Background="White"/>
        </Border>
        <StackPanel x:Name="Media2" Orientation="Horizontal" HorizontalAlignment="Center"/>
      </StackPanel>
    </Grid>
  </Border>
  <Grid x:Name="Neon" IsHitTestVisible="False" VerticalAlignment="Top" HorizontalAlignment="Center" Margin="0,10,0,0"/>
</Grid>
'@
$island.Width = 500; $island.Height = 290; $island.ShowActivated = $false
$island.Left = ([System.Windows.SystemParameters]::PrimaryScreenWidth - 500) / 2
$island.Top = 0
$ids = @{}
foreach ($n in 'Pill', 'Small', 'Left', 'Right', 'Alert', 'Big', 'Hello', 'Stats', 'Power', 'Song', 'Artist', 'Media', 'Tools', 'Sound', 'Bars', 'Percent', 'Track', 'By', 'Slider', 'Fill', 'Media2', 'Neon') { $ids[$n] = $island.FindName($n) }

$script:mode = 'small'
$script:alertUntil = [datetime]::MinValue
$script:timerEnd = $null
$script:noticeAt = [datetime]::MinValue
$script:ringTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ringTimer.Interval = [TimeSpan]::FromMilliseconds(450)
# Draws the ring once the island has finished changing size, so it lines up exactly.
$script:ringTimer.Add_Tick({
    $this.Stop()
    $left = ($script:noticeAt.AddSeconds(4.5) - (Get-Date)).TotalSeconds
    if ($left -gt 0.3) { Start-Neon $ids.Neon $ids.Pill.ActualWidth $ids.Pill.ActualHeight $ids.Pill.CornerRadius.TopLeft $left }
})
function Update-Ring {
    if ($null -ne $ids.Neon.Tag) { $ids.Neon.Tag.Stop(); $ids.Neon.Tag = $null }
    $ids.Neon.Children.Clear()
    $script:ringTimer.Stop()
    if ((Get-Date) -lt $script:noticeAt.AddSeconds(4)) { $script:ringTimer.Start() }
}
function Set-Mode([string]$mode) {
    $script:mode = $mode
    $size = @{ small = @(210, 36, 18); alert = @(380, 48, 24); big = @(460, 254, 34); media = @(450, 138, 34) }[$mode]
    foreach ($part in $ids.Small, $ids.Alert, $ids.Big, $ids.Sound) { $part.Visibility = 'Collapsed' }
    @{ small = $ids.Small; alert = $ids.Alert; big = $ids.Big; media = $ids.Sound }[$mode].Visibility = 'Visible'
    # New content fades in while the island changes shape.
    $fresh = @{ small = $ids.Small; alert = $ids.Alert; big = $ids.Big; media = $ids.Sound }[$mode]
    $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [System.Windows.Duration][TimeSpan]::FromMilliseconds(280))
    $fade.BeginTime = [TimeSpan]::FromMilliseconds(110)
    $fresh.Opacity = 0
    $fresh.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
    $ids.Pill.CornerRadius = New-Object System.Windows.CornerRadius($size[2])
    Start-Anim $ids.Pill ([System.Windows.FrameworkElement]::WidthProperty) $size[0] 420 -Bounce
    Start-Anim $ids.Pill ([System.Windows.FrameworkElement]::HeightProperty) $size[1] 420 -Bounce
    Update-Ring
}
function Show-Alert([string]$text) {
    $ids.Alert.Text = $text
    $script:alertUntil = (Get-Date).AddSeconds(4)
    if ($script:mode -ne 'big') { Set-Mode 'alert' }
}
function Show-Notice([string]$text) {
    $script:noticeAt = Get-Date
    if ($config.Island) { $island.Visibility = 'Visible' }
    Show-Alert $text
    Update-Ring
}
function Show-Sound {
    $level = [Speaker]::Level()
    if ($level -eq -1) { $ids.Percent.Text = 'Muted' } else { $ids.Percent.Text = "$([math]::Max(0, $level))%" }
    Start-Anim $ids.Fill ([System.Windows.FrameworkElement]::WidthProperty) (4 * [math]::Max(0, $level)) 220
    $song = Get-NowPlaying
    if ($null -ne $song) { $ids.Track.Text = $song.Title; $ids.By.Text = $song.Artist }
    else { $ids.Track.Text = 'Volume'; $ids.By.Text = '' }
    $script:alertUntil = (Get-Date).AddSeconds(3.5)
    if ($config.Island) { $island.Visibility = 'Visible' }
    if ($script:mode -ne 'media') { Set-Mode 'media' }
}

# Notifications: ask Windows for them, and also watch for the pop-up itself.
$script:listener = $null
$script:seen = @{}
$script:firstRead = $true
$script:toastUp = $false
try {
    $listenerType = [Windows.UI.Notifications.Management.UserNotificationListener, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $accessType = [Windows.UI.Notifications.Management.UserNotificationListenerAccessStatus, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $noticeType = [Windows.UI.Notifications.UserNotification, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $script:kinds = [Windows.UI.Notifications.NotificationKinds, Windows.UI.Notifications, ContentType = WindowsRuntime]::Toast
    $script:listType = ([type]'System.Collections.Generic.IReadOnlyList`1').MakeGenericType($noticeType)
    $candidate = $listenerType::Current
    $task = $script:asTask.MakeGenericMethod($accessType).Invoke($null, @($candidate.RequestAccessAsync()))
    if ($task.Wait(4000) -and "$($task.Result)" -eq 'Allowed') { $script:listener = $candidate }
} catch { }
function Watch-Notices {
    if (-not $config.Glow) { return }
    if ($null -ne $script:listener) {
        try {
            $task = $script:asTask.MakeGenericMethod($script:listType).Invoke($null, @($script:listener.GetNotificationsAsync($script:kinds)))
            if ($task.Wait(300)) {
                foreach ($n in $task.Result) {
                    $id = [string]$n.Id
                    if ($script:seen.ContainsKey($id)) { continue }
                    $script:seen[$id] = $true
                    if ($script:firstRead) { continue }
                    $text = 'New notification'
                    try {
                        $parts = @($n.Notification.Visual.GetBinding('ToastGeneric').GetTextElements())
                        $text = "$($n.AppInfo.DisplayInfo.DisplayName): $($parts[0].Text)"
                    } catch { }
                    Show-Notice $text
                }
                $script:firstRead = $false
            }
        } catch { $script:listener = $null }
    }
    $toast = [MS]::IsShown([MS]::FindWindow('Windows.UI.Core.CoreWindow', 'New notification'))
    if ($toast -and -not $script:toastUp -and ((Get-Date) - $script:noticeAt).TotalSeconds -gt 4) { Show-Notice 'New notification' }
    $script:toastUp = $toast
}
function Add-IslandButton($panel, [string]$text, [string]$tag) {
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = '14'; $b.Background = '#2AFFFFFF'; $b.BorderBrush = '#44FFFFFF'; $b.BorderThickness = '1'
    $b.Padding = '13,4'; $b.Margin = '4,0'; $b.Cursor = 'Hand'; $b.Tag = $tag
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontSize = 12
    $b.Child = $t
    $b.Add_MouseLeftButtonUp({
        switch ($this.Tag) {
            'prev'  { [MS]::MediaKey(0xB1) }
            'play'  { [MS]::MediaKey(0xB3) }
            'next'  { [MS]::MediaKey(0xB0) }
            'orbit' { Show-Orbit }
            'snip'  { Start-Process 'ms-screenclip:' }
            'mute'  { [MS]::MediaKey(0xAD) }
            'watch' { $script:timerEnd = $null; $script:watchStart = Get-Date; Show-Alert 'Stopwatch started' }
            'panel' { Show-Panel }
            'glow'  { Show-Notice "Hello $($config.Name), this is your neon light" }
            'lock'  { [void][MS]::LockWorkStation() }
            't5'    { $script:timerEnd = (Get-Date).AddMinutes(5); Show-Alert '5 minute timer started' }
            't25'   { $script:timerEnd = (Get-Date).AddMinutes(25); Show-Alert '25 minute focus started' }
            'stop'  { $script:timerEnd = $null; $script:watchStart = $null; Show-Alert 'Timer stopped' }
        }
    })
    [void]$panel.Children.Add($b)
}
Add-IslandButton $ids.Media '|<  Back' 'prev'
Add-IslandButton $ids.Media 'Play / Pause' 'play'
Add-IslandButton $ids.Media 'Next  >|' 'next'
Add-IslandButton $ids.Tools ([string]$config.Name) 'orbit'
Add-IslandButton $ids.Tools '5 min' 't5'
Add-IslandButton $ids.Tools 'Focus 25' 't25'
Add-IslandButton $ids.Tools 'Stop timer' 'stop'
Add-IslandButton $ids.Tools 'Lock' 'lock'
Add-IslandButton $ids.Tools 'Stopwatch' 'watch'
Add-IslandButton $ids.Tools 'Snip' 'snip'
Add-IslandButton $ids.Tools 'Mute' 'mute'
Add-IslandButton $ids.Tools 'Neon test' 'glow'
Add-IslandButton $ids.Tools 'Control' 'panel'
Add-IslandButton $ids.Media2 '|<  Back' 'prev'
Add-IslandButton $ids.Media2 'Play / Pause' 'play'
Add-IslandButton $ids.Media2 'Next  >|' 'next'
foreach ($child in $ids.Tools.Children) { $child.Margin = '4,3' }
# Dancing sound bars
foreach ($speed in 0.42, 0.31, 0.55, 0.37, 0.48, 0.29) {
    $bar = New-Object System.Windows.Controls.Border
    $bar.Width = 4; $bar.Height = 30; $bar.Margin = '2,0'; $bar.CornerRadius = '2'; $bar.Background = 'White'
    $bar.RenderTransformOrigin = '0.5,0.5'
    $size = New-Object System.Windows.Media.ScaleTransform(1, 0.2)
    $bar.RenderTransform = $size
    Set-Loop $size ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 0.15 1 $speed
    [void]$ids.Bars.Children.Add($bar)
}
$ids.Slider.Add_MouseLeftButtonDown({ [Speaker]::Set([float]($_.GetPosition($this).X / $this.ActualWidth)); Show-Sound })

$info = New-Object Microsoft.VisualBasic.Devices.ComputerInfo
$script:lastPlugged = $null
$script:idleShown = $false
$script:lastSong = ''
$script:song = $null
$script:songRead = [datetime]::MinValue
$script:lowWarned = $false
function Update-Island {
    $now = Get-Date
    $power = [System.Windows.Forms.SystemInformation]::PowerStatus
    $percent = [int][math]::Min(100, [math]::Round($power.BatteryLifePercent * 100))
    $plugged = $power.PowerLineStatus.ToString() -eq 'Online'
    $ids.Left.Text = $now.ToString('HH:mm')
    $ids.Right.Text = "$percent%"; if ($plugged) { $ids.Right.Text = "+ $percent%" }
    if ($null -ne $script:timerEnd) {
        $rest = $script:timerEnd - $now
        if ($rest.TotalSeconds -le 0) { $script:timerEnd = $null; [System.Media.SystemSounds]::Asterisk.Play(); Show-Alert "Time is up, $($config.Name)" }
        else { $ids.Right.Text = '{0:00}:{1:00}' -f [int][math]::Floor($rest.TotalMinutes), $rest.Seconds }
    } elseif ($null -ne $script:watchStart) {
        $gone = $now - $script:watchStart
        $ids.Right.Text = '{0:00}:{1:00}' -f [int][math]::Floor($gone.TotalMinutes), $gone.Seconds
    }
    if ($null -ne $script:lastPlugged -and $plugged -ne $script:lastPlugged) {
        if ($plugged) { Show-Alert "Charging  |  $percent%" } else { Show-Alert "On battery  |  $percent%" }
    }
    $script:lastPlugged = $plugged
    if (-not $plugged -and $percent -le 20) {
        if (-not $script:lowWarned) { $script:lowWarned = $true; Show-Alert "Battery low  |  $percent%" }
    } else { $script:lowWarned = $false }
    # Asking for the song takes time, so only every third second.
    if (($now - $script:songRead).TotalSeconds -ge 3) { $script:song = Get-NowPlaying; $script:songRead = $now }
    $song = $script:song
    if ($null -ne $song) {
        $ids.Song.Text = $song.Title; $ids.Artist.Text = $song.Artist
        $changed = $song.Title -ne $script:lastSong
        $script:lastSong = $song.Title
        if ($changed -and $script:mode -ne 'big' -and (Get-Date) -gt $script:noticeAt.AddSeconds(4)) { Show-Sound }
    } else { $ids.Song.Text = 'Nothing playing'; $ids.Artist.Text = '' }
    $ram = [int](100 - 100 * $info.AvailablePhysicalMemory / $info.TotalPhysicalMemory)
    $ids.Hello.Text = "$(Get-Greeting), $($config.Name)"
    $ids.Stats.Text = "$($now.ToString('ddd d MMM'))  |  RAM $ram%  |  Battery $percent%"
    $ids.Power.Value = $percent
}
$ids.Pill.Add_MouseEnter({ if ($script:mode -ne 'media') { Set-Mode 'big' } })
$ids.Pill.Add_MouseLeave({ Set-Mode 'small' })
$island.Add_SourceInitialized({
    $h = Get-Handle $island
    $script:scale = [System.Windows.PresentationSource]::FromVisual($island).CompositionTarget.TransformToDevice.M11
    # Tool window + never take keyboard focus.
    [void][MS]::SetWindowLong($h, -20, ([MS]::GetWindowLong($h, -20) -bor 0x08000080))
})
$script:scale = 1.0
$island.Show()
if (-not $config.Island) { $island.Visibility = 'Hidden' }

# Versions 8 to 10 hid the Windows taskbar behind a dock. Put it back if any trace is left.
$TaskbarState = Join-Path $AppDir 'taskbar.json'
if (Test-Path -LiteralPath $TaskbarState) {
    [MS]::Taskbar($true)
    Remove-Item -LiteralPath $TaskbarState
}

# ------------------------------------------------------------------ glass dock on the right edge
# It lives beside the Windows taskbar and never changes it.
$dock = New-Window @'
<Grid>
  <Border x:Name="Body" Width="68" CornerRadius="34" Margin="0,0,8,0" Padding="0,10" HorizontalAlignment="Right" VerticalAlignment="Center" BorderThickness="1.6">
    <Border.RenderTransform><TranslateTransform x:Name="Tuck" X="110"/></Border.RenderTransform>
    <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#E6606060" Offset="0"/><GradientStop Color="#E00A0A0A" Offset="0.25"/><GradientStop Color="#E0000000" Offset="0.8"/><GradientStop Color="#E6454545" Offset="1"/></LinearGradientBrush></Border.Background>
    <Border.BorderBrush><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <LinearGradientBrush.RelativeTransform><RotateTransform x:Name="Spin" CenterX="0.5" CenterY="0.5"/></LinearGradientBrush.RelativeTransform>
      <GradientStop Color="#FF00E5FF" Offset="0"/><GradientStop Color="#22FFFFFF" Offset="0.3"/><GradientStop Color="#FFFF2BD6" Offset="0.55"/><GradientStop Color="#22FFFFFF" Offset="0.8"/><GradientStop Color="#FF39FF88" Offset="1"/></LinearGradientBrush></Border.BorderBrush>
    <StackPanel>
      <StackPanel x:Name="Top"/>
      <ScrollViewer x:Name="Roll" VerticalScrollBarVisibility="Hidden"><StackPanel x:Name="Items"/></ScrollViewer>
      <StackPanel x:Name="Bottom"/>
    </StackPanel>
  </Border>
</Grid>
'@
$dock.Width = 120; $dock.ShowActivated = $false
$dock.Add_SourceInitialized({
    $h = Get-Handle $this
    [void][MS]::SetWindowLong($h, -20, ([MS]::GetWindowLong($h, -20) -bor 0x08000080))
})
$dockBody = $dock.FindName('Body'); $dockItems = $dock.FindName('Items')
$spin = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 360, [System.Windows.Duration][TimeSpan]::FromSeconds(9))
$spin.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
$dock.FindName('Spin').BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $spin)
$script:dockOn = $false
$script:dockOrder = @()
$script:dockSign = ''
$script:dockIcons = @{}

function Get-WindowImage([IntPtr]$hwnd, [string]$title) {
    $owner = [uint32]0; [void][MS]::GetWindowThreadProcessId($hwnd, [ref]$owner)
    $path = $null
    try { $path = (Get-Process -Id $owner).Path } catch { }
    if (-not $path -or $path -like '*ApplicationFrameHost.exe') {
        if (-not $script:allApps.Count) { $script:allApps = @(Get-AllApps); $script:appsRead = Get-Date }
        $match = $script:allApps | Where-Object { $title -eq $_.Name -or $title.EndsWith(" - $($_.Name)") } | Select-Object -First 1
        if ($null -ne $match) { return Get-AppImage $match.Path }
        return $null
    }
    if ($script:dockIcons.ContainsKey($path)) { return $script:dockIcons[$path] }
    $image = $null
    $handle = [MS]::ExtractIcon($path, 0)
    if ($handle -ne [IntPtr]::Zero) {
        try {
            $color = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($handle, [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
            $flat = New-Object System.Windows.Media.Imaging.FormatConvertedBitmap($color, [System.Windows.Media.PixelFormats]::Pbgra32, $null, 0)
            $stride = $flat.PixelWidth * 4
            $pixels = New-Object byte[] ($stride * $flat.PixelHeight)
            $flat.CopyPixels($pixels, $stride, 0)
            [ShellIcon]::Desaturate($pixels)
            $image = [System.Windows.Media.Imaging.BitmapSource]::Create($flat.PixelWidth, $flat.PixelHeight, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32, $null, $pixels, $stride)
            $image.Freeze()
        } finally { [void][MS]::DestroyIcon($handle) }
    }
    $script:dockIcons[$path] = $image
    return $image
}
# One round button. It grows when the pointer is over it.
function New-DockItem($content, [string]$tip, $tag, [double]$size, [bool]$active) {
    $b = New-Object System.Windows.Controls.Border
    $b.Width = $size; $b.Height = $size; $b.CornerRadius = New-Object System.Windows.CornerRadius($size / 2)
    $b.Margin = '0,3'; $b.Cursor = 'Hand'; $b.Tag = $tag; $b.ToolTip = $tip; $b.BorderThickness = '1.2'
    $b.Background = '#18FFFFFF'; $b.BorderBrush = '#33FFFFFF'
    if ($active) { $b.Background = $bubbleGlass; $b.BorderBrush = '#FF00E5FF' }
    if ($content -is [string]) {
        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = $content; $t.FontSize = 11; $t.HorizontalAlignment = 'Center'; $t.VerticalAlignment = 'Center'
        $b.Child = $t
    } else {
        $img = New-Object System.Windows.Controls.Image
        $img.Source = $content; $img.Width = $size * 0.62; $img.Height = $size * 0.62
        $b.Child = $img
    }
    $b.RenderTransformOrigin = '0.8,0.5'
    $b.RenderTransform = New-Object System.Windows.Media.ScaleTransform(1, 1)
    $b.Add_MouseEnter({
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1.3 200 -Bounce
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1.3 200 -Bounce
    })
    $b.Add_MouseLeave({
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 160
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1 160
    })
    $b.Add_MouseLeftButtonUp({
        $t = $this.Tag
        switch ($t.Type) {
            'orbit'  { Show-Orbit }
            'pin'    { Start-Process explorer.exe -ArgumentList "`"shell:AppsFolder\$($t.Value)`"" }
            'open'   { Start-Process $t.Value }
            'panel'  { Show-Panel }
            'window' {
                $h = $t.Value
                if ([MS]::GetForegroundWindow() -eq $h) { [MS]::Show($h, 6) }
                else { if ([MS]::IsIconic($h)) { [MS]::Show($h, 9) }; [MS]::Focus($h) }
            }
        }
    })
    $b.Add_MouseRightButtonUp({
        if ($this.Tag.Type -eq 'window') { [void][MS]::PostMessage($this.Tag.Value, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }
    })
    return $b
}
function Update-Dock {
    if (-not $script:dockOn) { return }
    $open = @([MS]::AppWindows() | Where-Object {
        $owner = [uint32]0; [void][MS]::GetWindowThreadProcessId([IntPtr]$_, [ref]$owner); $owner -ne $PID })
    # Keep icons in the order the apps were opened.
    $script:dockOrder = @($script:dockOrder | Where-Object { $open -contains $_ }) + @($open | Where-Object { $script:dockOrder -notcontains $_ })
    $front = [MS]::GetForegroundWindow().ToInt64()
    $sign = "$($script:dockOrder -join ',')|$front|$($script:pins -join ',')"
    if ($sign -eq $script:dockSign) { return }
    $script:dockSign = $sign
    $dockItems.Children.Clear()
    if (-not $script:allApps.Count -and $script:pins.Count) { $script:allApps = @(Get-AllApps); $script:appsRead = Get-Date }
    $pinned = @($script:allApps | Where-Object { $script:pins -contains $_.Path } | Select-Object -First 5)
    $count = [math]::Max(1, $pinned.Count + $script:dockOrder.Count)
    $size = [math]::Max(30, [math]::Min(46, $dock.FindName('Roll').MaxHeight / $count - 8))
    foreach ($app in $pinned) {
        $content = Get-AppImage $app.Path; if ($null -eq $content) { $content = $app.Name.Substring(0, 1) }
        [void]$dockItems.Children.Add((New-DockItem $content $app.Name @{ Type = 'pin'; Value = $app.Path } $size $false))
    }
    if ($pinned.Count) {
        $line = New-Object System.Windows.Controls.Border
        $line.Width = 30; $line.Height = 2; $line.Background = '#55FFFFFF'; $line.Margin = '0,5'
        [void]$dockItems.Children.Add($line)
    }
    foreach ($id in $script:dockOrder) {
        $h = [IntPtr]$id
        $title = [MS]::Title($h)
        $content = Get-WindowImage $h $title
        if ($null -eq $content) { $content = "$title ".Substring(0, 1) }
        [void]$dockItems.Children.Add((New-DockItem $content "$title  (right-click closes)" @{ Type = 'window'; Value = $h } $size ($id -eq $front)))
    }
}
[void]$dock.FindName('Top').Children.Add((New-DockItem ([string]$config.Name) "$($config.Name) Start" @{ Type = 'orbit' } 52 $true))
$bottom = $dock.FindName('Bottom')
[void]$bottom.Children.Add((New-DockItem 'Wi-Fi' 'Networks' @{ Type = 'open'; Value = 'ms-availablenetworks:' } 38 $false))
[void]$bottom.Children.Add((New-DockItem 'Alerts' 'Notifications' @{ Type = 'open'; Value = 'ms-actioncenter:' } 38 $false))
[void]$bottom.Children.Add((New-DockItem 'Panel' 'Control Centre (Ctrl+Alt+C)' @{ Type = 'panel' } 38 $false))
$dockClock = New-Object System.Windows.Controls.TextBlock
$dockClock.TextAlignment = 'Center'; $dockClock.FontSize = 12; $dockClock.Margin = '0,6,0,0'
[void]$bottom.Children.Add($dockClock)

$script:dockShown = $false
$script:dockFull = $false
$script:dockWanted = [datetime]::MinValue
function Update-DockClock {
    $charge = [int][math]::Min(100, [math]::Round([System.Windows.Forms.SystemInformation]::PowerStatus.BatteryLifePercent * 100))
    $dockClock.Text = "$(Get-Date -Format 'HH:mm')`n$(Get-Date -Format 'ddd d')`n$charge%"
}
function Keep-Dock([bool]$full) {
    $script:dockFull = $full
    if (-not $script:dockOn -or -not $script:dockShown) { return }
    Update-DockClock
    Update-Dock
}
# Icons drop in one after another.
function Start-DockEntrance {
    $i = 0
    foreach ($item in $dockItems.Children) {
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [System.Windows.Duration][TimeSpan]::FromMilliseconds(260))
        $fade.BeginTime = [TimeSpan]::FromMilliseconds(35 * $i)
        $item.Opacity = 0
        $item.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
        $i++
    }
}
function Open-Dock {
    $script:dockShown = $true
    Update-DockClock
    Update-Dock
    $dock.Visibility = 'Visible'
    $dock.Topmost = $false; $dock.Topmost = $true
    Start-Anim $dock.FindName('Tuck') ([System.Windows.Media.TranslateTransform]::XProperty) 0 380 -Bounce
    Start-DockEntrance
}
# Slides in when the pointer rests on the right edge, or together with Wesh Start.
function Watch-Dock {
    if (-not $script:dockOn) { return }
    $now = Get-Date
    $x = [System.Windows.Forms.Cursor]::Position.X
    $right = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
    # A short rest is needed so scroll bars can still be used.
    if ($x -ge $right - 2 -and -not $script:dockFull) {
        if ($null -eq $script:dockTouch) { $script:dockTouch = $now }
    } else { $script:dockTouch = $null }
    $atEdge = $null -ne $script:dockTouch -and ($now - $script:dockTouch).TotalMilliseconds -gt 220
    $onDock = $script:dockShown -and ($x -ge $right - 100 * $script:scale -or $dockBody.IsMouseOver)
    if ($atEdge -or $onDock -or $orbit.IsVisible) {
        if ($script:dockWanted -lt $now) { $script:dockWanted = $now }
        $script:dockLeaving = $false
        if (-not $script:dockShown) { Open-Dock }
        elseif ($script:dockTucked) { $script:dockTucked = $false; Start-Anim $dock.FindName('Tuck') ([System.Windows.Media.TranslateTransform]::XProperty) 0 250 }
    } elseif ($script:dockShown) {
        $away = ($now - $script:dockWanted).TotalMilliseconds
        if ($away -gt 800) { $script:dockShown = $false; $script:dockTucked = $false; $dock.Visibility = 'Hidden' }
        elseif ($away -gt 450 -and -not $script:dockTucked) {
            $script:dockTucked = $true
            Start-Anim $dock.FindName('Tuck') ([System.Windows.Media.TranslateTransform]::XProperty) 110 300
        }
    }
}
function Enable-Dock {
    $dock.Left = [System.Windows.SystemParameters]::PrimaryScreenWidth - $dock.Width
    $dock.Top = 0
    $dock.Height = [System.Windows.SystemParameters]::PrimaryScreenHeight
    $dock.FindName('Roll').MaxHeight = [math]::Max(120, $dock.Height - 350)
    $script:dockOn = $true; $script:dockSign = ''
    $script:dockTouch = $null; $script:dockTucked = $false
    $dock.Show()
    # Show it for three seconds so you know where it is.
    $script:dockWanted = (Get-Date).AddSeconds(3)
    Open-Dock
}

# ------------------------------------------------------------------ Control Centre (replaces the Windows action centre)
$NoteFile = Join-Path $AppDir 'note.txt'
$panel = New-Window @'
<Grid Margin="10">
  <Border x:Name="Card" CornerRadius="34" Padding="18" BorderThickness="1.4" Width="380" HorizontalAlignment="Right">
    <Border.RenderTransform><TranslateTransform x:Name="Glide" X="420"/></Border.RenderTransform>
    <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#F2505050" Offset="0"/><GradientStop Color="#F00C0C0C" Offset="0.22"/><GradientStop Color="#F0000000" Offset="0.85"/><GradientStop Color="#F2383838" Offset="1"/></LinearGradientBrush></Border.Background>
    <Border.BorderBrush><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#CCFFFFFF" Offset="0"/><GradientStop Color="#18FFFFFF" Offset="0.5"/><GradientStop Color="#88FFFFFF" Offset="1"/></LinearGradientBrush></Border.BorderBrush>
    <DockPanel>
      <DockPanel DockPanel.Dock="Top" Margin="2,0,2,10">
        <Border x:Name="Clear" DockPanel.Dock="Right" CornerRadius="13" Background="#22FFFFFF" Padding="12,5" Cursor="Hand" VerticalAlignment="Center"><TextBlock Text="Clear all" FontSize="12"/></Border>
        <StackPanel>
          <TextBlock Text="Control Centre" FontSize="20" FontWeight="SemiBold"/>
          <TextBlock x:Name="Info" FontSize="12" Foreground="#AAFFFFFF"/>
        </StackPanel>
      </DockPanel>
      <StackPanel DockPanel.Dock="Bottom">
        <WrapPanel x:Name="Tiles" Margin="0,8,0,4" HorizontalAlignment="Center"/>
        <TextBlock x:Name="VolumeText" Text="Volume" FontSize="11" Margin="4,0,0,3"/>
        <Border x:Name="VolumeBar" Width="336" Height="22" CornerRadius="11" Background="#33FFFFFF" Cursor="Hand">
          <Border x:Name="VolumeFill" HorizontalAlignment="Left" Width="0" CornerRadius="11" Background="White"/>
        </Border>
        <TextBlock x:Name="LightText" Text="Brightness" FontSize="11" Margin="4,8,0,3"/>
        <Border x:Name="LightBar" Width="336" Height="22" CornerRadius="11" Background="#33FFFFFF" Cursor="Hand">
          <Border x:Name="LightFill" HorizontalAlignment="Left" Width="0" CornerRadius="11" Background="White"/>
        </Border>
        <TextBlock Text="Quick note (saved automatically)" FontSize="11" Margin="4,8,0,3"/>
        <Border CornerRadius="12" Background="#1AFFFFFF" Padding="6,3">
          <TextBox x:Name="Note" Height="40" TextWrapping="Wrap" AcceptsReturn="True" Background="Transparent" Foreground="White" CaretBrush="White" BorderThickness="0" FontSize="12"/>
        </Border>
      </StackPanel>
      <ScrollViewer x:Name="NoticeRoll" VerticalScrollBarVisibility="Auto">
        <StackPanel x:Name="Notices"/>
      </ScrollViewer>
    </DockPanel>
  </Border>
</Grid>
'@
$panel.Width = 400
$script:panelClosing = $false
$noteBox = $panel.FindName('Note')
if (Test-Path -LiteralPath $NoteFile) { $noteBox.Text = [string](Get-Content -LiteralPath $NoteFile -Raw -Encoding UTF8) }
function Set-Bar([string]$name, [double]$percent) {
    Start-Anim $panel.FindName($name) ([System.Windows.FrameworkElement]::WidthProperty) (3.36 * [math]::Max(0, [math]::Min(100, $percent))) 200
}
function Get-Brightness {
    try { return [int](Get-WmiObject -Namespace root/wmi -Class WmiMonitorBrightness | Select-Object -First 1).CurrentBrightness } catch { return -1 }
}
function Set-Brightness([int]$percent) {
    try { $m = Get-WmiObject -Namespace root/wmi -Class WmiMonitorBrightnessMethods | Select-Object -First 1; [void]$m.WmiSetBrightness(1, $percent) }
    catch { $panel.FindName('LightText').Text = 'Brightness cannot be changed on this screen' }
}

# Real Wi-Fi and Bluetooth switches, using the Windows radio controls.
function Wait-Op($operation, $type) {
    $task = $script:asTask.MakeGenericMethod($type).Invoke($null, @($operation))
    if (-not $task.Wait(2500)) { throw 'No answer from Windows.' }
    return $task.Result
}
function Get-Radio([string]$kind) {
    try {
        $radioType = [Windows.Devices.Radios.Radio, Windows.System.Devices, ContentType = WindowsRuntime]
        $accessType = [Windows.Devices.Radios.RadioAccessStatus, Windows.System.Devices, ContentType = WindowsRuntime]
        $listType = ([type]'System.Collections.Generic.IReadOnlyList`1').MakeGenericType($radioType)
        [void](Wait-Op ($radioType::RequestAccessAsync()) $accessType)
        foreach ($radio in (Wait-Op ($radioType::GetRadiosAsync()) $listType)) { if ("$($radio.Kind)" -eq $kind) { return $radio } }
    } catch { }
    return $null
}
function Switch-Radio($tile, [string]$kind, [string]$fallback) {
    $radio = Get-Radio $kind
    if ($null -eq $radio) { Close-Panel; Start-Process $fallback; return }
    try {
        $stateType = [Windows.Devices.Radios.RadioState, Windows.System.Devices, ContentType = WindowsRuntime]
        $accessType = [Windows.Devices.Radios.RadioAccessStatus, Windows.System.Devices, ContentType = WindowsRuntime]
        $turnOn = "$($radio.State)" -ne 'On'
        $new = $stateType::Off; if ($turnOn) { $new = $stateType::On }
        $answer = Wait-Op ($radio.SetStateAsync($new)) $accessType
        if ("$answer" -ne 'Allowed') { throw 'Not allowed.' }
        Set-TileState $tile $turnOn
    } catch { Close-Panel; Start-Process $fallback }
}

# ---- extra features: focus spotlight and eye breaks
$spot = New-Window '<Grid Background="#BF000000"/>'
$spot.Topmost = $false; $spot.ShowActivated = $false
$spot.Add_SourceInitialized({
    $h = Get-Handle $this
    [void][MS]::SetWindowLong($h, -20, ([MS]::GetWindowLong($h, -20) -bor 0x080000A0))
})
$script:focusOn = $false
$script:focusOn_front = [IntPtr]::Zero
function Switch-Focus {
    $script:focusOn = -not $script:focusOn
    if ($script:focusOn) {
        $spot.Left = 0; $spot.Top = 0
        $spot.Width = [System.Windows.SystemParameters]::PrimaryScreenWidth
        $spot.Height = [System.Windows.SystemParameters]::PrimaryScreenHeight
        $spot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $spot.Opacity = 0; $spot.Show()
        $script:focusOn_front = [IntPtr]::Zero
        Start-Anim $spot ([System.Windows.UIElement]::OpacityProperty) 1 500
        Show-Alert 'Focus on: only the app you use stays bright'
    } else { $spot.Hide(); Show-Alert 'Focus off' }
}
# Keeps the dark sheet directly behind the app in use.
function Watch-Focus {
    if (-not $script:focusOn) { return }
    $front = [MS]::GetForegroundWindow()
    if ($front -ne $script:focusOn_front -and (Test-AppWindow $front)) {
        $script:focusOn_front = $front
        [MS]::PutBehind((Get-Handle $spot), $front)
    }
}
$script:eyeNext = $null
function Check-EyeBreak {
    if ($null -ne $script:eyeNext -and (Get-Date) -ge $script:eyeNext) {
        $script:eyeNext = (Get-Date).AddMinutes(20)
        [System.Media.SystemSounds]::Asterisk.Play()
        Show-Notice "Eye break, $($config.Name): look far away for 20 seconds"
    }
}

# ---- notification list
function Add-NoticeCard([string]$app, [string]$title, [string]$body, [string]$time, $id) {
    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = '18'; $card.Background = '#1FFFFFFF'; $card.BorderBrush = '#33FFFFFF'; $card.BorderThickness = '1'
    $card.Padding = '14,10'; $card.Margin = '0,0,0,8'
    $row = New-Object System.Windows.Controls.DockPanel
    if ($null -ne $id) {
        $x = New-Object System.Windows.Controls.Border
        $x.Width = 24; $x.Height = 24; $x.CornerRadius = '12'; $x.Background = '#22FFFFFF'; $x.Cursor = 'Hand'; $x.VerticalAlignment = 'Top'
        $mark = New-Object System.Windows.Controls.TextBlock
        $mark.Text = 'x'; $mark.HorizontalAlignment = 'Center'; $mark.VerticalAlignment = 'Center'
        $x.Child = $mark; $x.Tag = @{ Id = $id; Card = $card }
        [System.Windows.Controls.DockPanel]::SetDock($x, 'Right')
        $x.Add_MouseLeftButtonUp({
            try { $script:listener.RemoveNotification([uint32]$this.Tag.Id) } catch { }
            $panel.FindName('Notices').Children.Remove($this.Tag.Card)
        })
        [void]$row.Children.Add($x)
    }
    $text = New-Object System.Windows.Controls.StackPanel
    foreach ($line in @(@("$app   $time", 11, '#99FFFFFF'), @($title, 13, '#FFFFFFFF'), @($body, 12, '#BBFFFFFF'))) {
        if (-not $line[0].Trim()) { continue }
        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = $line[0]; $t.FontSize = $line[1]; $t.Foreground = $line[2]; $t.TextWrapping = 'Wrap'; $t.MaxHeight = 52
        [void]$text.Children.Add($t)
    }
    [void]$row.Children.Add($text)
    $card.Child = $row
    [void]$panel.FindName('Notices').Children.Add($card)
}
function Update-NoticeList {
    $panel.FindName('Notices').Children.Clear()
    if ($null -eq $script:listener) {
        Add-NoticeCard 'MonoGlass' 'Notifications cannot be read here' 'Click Windows panel below to see them.' '' $null
        return
    }
    try {
        $items = @(Wait-Op ($script:listener.GetNotificationsAsync($script:kinds)) $script:listType | ForEach-Object { $_ })
        [array]::Reverse($items)
        foreach ($n in ($items | Select-Object -First 15)) {
            $title = 'Notification'; $body = ''; $app = ''
            try { $app = $n.AppInfo.DisplayInfo.DisplayName } catch { }
            try {
                $parts = @($n.Notification.Visual.GetBinding('ToastGeneric').GetTextElements())
                $title = [string]$parts[0].Text
                $body = (@($parts | Select-Object -Skip 1 | ForEach-Object { $_.Text }) -join ' ')
            } catch { }
            Add-NoticeCard $app $title $body ($n.CreationTime.LocalDateTime.ToString('HH:mm')) $n.Id
        }
        if (-not $items.Count) { Add-NoticeCard '' 'You are all caught up' '' '' $null }
    } catch { Add-NoticeCard 'MonoGlass' 'Could not load notifications' '' '' $null }
}
$panel.FindName('Clear').Add_MouseLeftButtonUp({
    try { $script:listener.ClearNotifications() } catch { }
    Update-NoticeList
})

function Close-Panel {
    if (-not $panel.IsVisible -or $script:panelClosing) { return }
    $script:panelClosing = $true
    try { [System.IO.File]::WriteAllText($NoteFile, $noteBox.Text, [System.Text.Encoding]::UTF8) } catch { }
    Start-Turn $panel.FindName('Glide') ([System.Windows.Media.TranslateTransform]::XProperty) 420 300
    Start-Turn $panel ([System.Windows.UIElement]::OpacityProperty) 0 300
    $script:panelTimer.Start()
}
$script:panelTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:panelTimer.Interval = [TimeSpan]::FromMilliseconds(320)
$script:panelTimer.Add_Tick({ $this.Stop(); if ($script:panelClosing) { $script:panelClosing = $false; $panel.Hide() } })
$script:stateTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:stateTimer.Interval = [TimeSpan]::FromMilliseconds(600)
$script:stateTimer.Add_Tick({
    $this.Stop()
    if (-not $panel.IsVisible -or $script:panelClosing) { return }
    try {
        Set-Bar 'LightFill' (Get-Brightness)
        foreach ($tile in $panel.FindName('Tiles').Children) {
            $kind = @{ wifi = 'WiFi'; bt = 'Bluetooth' }[[string]$tile.Tag.Action]
            if ($kind) { $r = Get-Radio $kind; Set-TileState $tile ($null -ne $r -and "$($r.State)" -eq 'On') }
        }
    } catch { $_ | Out-String | Add-Content -LiteralPath $ErrorLog }
})
function Show-Panel {
    if ($panel.IsVisible -and -not $script:panelClosing) { Close-Panel; return }
    $script:panelTimer.Stop(); $script:panelClosing = $false
    $area = [System.Windows.SystemParameters]::WorkArea
    $panel.Height = $area.Height - 20
    $panel.Left = $area.Right - $panel.Width - 4
    $panel.Top = $area.Top + 10
    $charge = [int][math]::Min(100, [math]::Round([System.Windows.Forms.SystemInformation]::PowerStatus.BatteryLifePercent * 100))
    $panel.FindName('Info').Text = "$(Get-Date -Format 'dddd d MMMM, HH:mm')  |  Battery $charge%"
    Update-NoticeList
    foreach ($tile in $panel.FindName('Tiles').Children) {
        switch ($tile.Tag.Action) {
            'focus' { Set-TileState $tile $script:focusOn }
            'eye'   { Set-TileState $tile ($null -ne $script:eyeNext) }
            'mute'  { Set-TileState $tile ([Speaker]::Level() -eq -1) }
        }
    }
    $panel.Opacity = 0
    $panel.Show()
    [MS]::Focus((Get-Handle $panel))
    [void]$panel.Activate()
    Set-Bar 'VolumeFill' ([Speaker]::Level())
    Start-Anim $panel ([System.Windows.UIElement]::OpacityProperty) 1 220
    Start-Anim $panel.FindName('Glide') ([System.Windows.Media.TranslateTransform]::XProperty) 0 420
    $script:stateTimer.Stop(); $script:stateTimer.Start()
    $i = 0
    foreach ($tile in $panel.FindName('Tiles').Children) {
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [System.Windows.Duration][TimeSpan]::FromMilliseconds(220))
        $fade.BeginTime = [TimeSpan]::FromMilliseconds(100 + 20 * $i); $i++
        $tile.Opacity = 0
        $tile.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
    }
}
function Get-BarPercent($bar, $mouse) { return [math]::Max(0, [math]::Min(100, 100 * $mouse.GetPosition($bar).X / $bar.ActualWidth)) }
$volumeBar = $panel.FindName('VolumeBar')
$volumeBar.Add_MouseLeftButtonDown({ [void]$this.CaptureMouse(); $p = Get-BarPercent $this $_; [Speaker]::Set([float]($p / 100)); Set-Bar 'VolumeFill' $p })
$volumeBar.Add_MouseMove({ if ($this.IsMouseCaptured) { $p = Get-BarPercent $this $_; [Speaker]::Set([float]($p / 100)); Set-Bar 'VolumeFill' $p } })
$volumeBar.Add_MouseLeftButtonUp({ $this.ReleaseMouseCapture() })
$lightBar = $panel.FindName('LightBar')
$lightBar.Add_MouseLeftButtonDown({ [void]$this.CaptureMouse(); Set-Bar 'LightFill' (Get-BarPercent $this $_) })
$lightBar.Add_MouseMove({ if ($this.IsMouseCaptured) { Set-Bar 'LightFill' (Get-BarPercent $this $_) } })
$lightBar.Add_MouseLeftButtonUp({ if ($this.IsMouseCaptured) { $p = Get-BarPercent $this $_; $this.ReleaseMouseCapture(); Set-Bar 'LightFill' $p; Set-Brightness ([int]$p) } })

function Set-TileState($tile, [bool]$on) {
    $tile.Tag.On = $on
    if ($on) { $tile.Background = '#FFFFFFFF'; $tile.Child.Foreground = '#FF000000' }
    else { $tile.Background = '#22FFFFFF'; $tile.Child.Foreground = '#FFFFFFFF' }
}
foreach ($entry in @(
        @('Wi-Fi', 'wifi'), @('Bluetooth', 'bt'), @('Airplane mode', 'ms-settings:network-airplanemode'), @('Network', 'ms-settings:network-status'),
        @('Battery saver', 'ms-settings:batterysaver'), @('Night light', 'ms-settings:nightlight'), @('Focus assist', 'ms-settings:quiethours'), @('Location', 'ms-settings:privacy-location'),
        @('Mobile hotspot', 'ms-settings:network-mobilehotspot'), @('Nearby sharing', 'ms-settings:crossdevice'), @('Connect', 'ms-settings-connectabledevices:devicediscovery'), @('Project', 'displayswitch.exe'),
        @('Tablet mode', 'ms-settings:tabletmode'), @('VPN', 'ms-settings:network-vpn'), @('Screen snip', 'ms-screenclip:'), @('All settings', 'ms-settings:'),
        @('Spotlight focus', 'focus'), @('Eye breaks', 'eye'), @('Mute', 'mute'), @('Windows panel', 'windows'))) {
    $tile = New-Object System.Windows.Controls.Border
    $tile.Width = 78; $tile.Height = 46; $tile.Margin = '3'; $tile.CornerRadius = '17'; $tile.Cursor = 'Hand'
    $tile.Background = '#22FFFFFF'; $tile.BorderBrush = '#44FFFFFF'; $tile.BorderThickness = '1'
    $tile.Tag = @{ Action = [string]$entry[1]; On = $false }
    $text = New-Object System.Windows.Controls.TextBlock
    $text.Text = [string]$entry[0]; $text.FontSize = 11; $text.TextWrapping = 'Wrap'; $text.TextAlignment = 'Center'
    $text.HorizontalAlignment = 'Center'; $text.VerticalAlignment = 'Center'; $text.Foreground = '#FFFFFFFF'
    $tile.Child = $text
    $tile.RenderTransformOrigin = '0.5,0.5'; $tile.RenderTransform = New-Object System.Windows.Media.ScaleTransform(1, 1)
    $tile.Add_MouseEnter({
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1.08 160 -Bounce
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1.08 160 -Bounce
    })
    $tile.Add_MouseLeave({
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 140
        Start-Anim $this.RenderTransform ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1 140
    })
    $tile.Add_MouseLeftButtonUp({
        $action = $this.Tag.Action
        switch ($action) {
            'wifi'    { Switch-Radio $this 'WiFi' 'ms-settings:network-wifi' }
            'bt'      { Switch-Radio $this 'Bluetooth' 'ms-settings:bluetooth' }
            'mute'    { [MS]::MediaKey(0xAD); Set-TileState $this (-not $this.Tag.On) }
            'focus'   { Close-Panel; Switch-Focus }
            'eye'     {
                if ($null -eq $script:eyeNext) { $script:eyeNext = (Get-Date).AddMinutes(20); Set-TileState $this $true }
                else { $script:eyeNext = $null; Set-TileState $this $false }
            }
            'windows' { Close-Panel; $script:allowCentre = (Get-Date).AddSeconds(30); Start-Process 'ms-actioncenter:' }
            default   { Close-Panel; Start-Process $action }
        }
    })
    [void]$panel.FindName('Tiles').Children.Add($tile)
}
$panel.Add_PreviewKeyDown({ if ($_.Key -eq 'Escape') { Close-Panel } })
$panel.Add_Deactivated({ Close-Panel })
$panel.Add_Closing({ $_.Cancel = $true; $this.Hide() })

# If the Windows action centre opens (Win+A or its taskbar button), swap it for ours.
$script:allowCentre = [datetime]::MinValue
$script:panelAt = $null
function Watch-ActionCentre {
    $now = Get-Date
    if ($null -eq $script:panelAt -and $now -gt $script:allowCentre) {
        $front = [MS]::GetForegroundWindow()
        if ([MS]::ClassOf($front) -eq 'Windows.UI.Core.CoreWindow' -and [MS]::Title($front) -eq 'Action center') {
            [MS]::keybd_event(0x1B, 0, 0, [UIntPtr]::Zero); [MS]::keybd_event(0x1B, 0, 2, [UIntPtr]::Zero)
            $script:panelAt = $now.AddMilliseconds(250)
        }
    }
    if ($null -ne $script:panelAt -and $now -ge $script:panelAt) {
        $script:panelAt = $null
        if (-not $panel.IsVisible -or $script:panelClosing) { Show-Panel }
    }
}

# ---- load icons quietly in the background so Wesh Start opens without a pause
$script:warm = $null
$warmTimer = New-Object System.Windows.Threading.DispatcherTimer
$warmTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$warmTimer.Add_Tick({
    try {
        if ([MS]::IdleSeconds() -lt 3 -or (Get-Date) -lt $script:busyUntil -or $null -ne $script:cover) { return }
        if ($null -eq $script:warm) {
            if (-not $script:allApps.Count) { $script:allApps = @(Get-AllApps); $script:appsRead = Get-Date }
            $script:warm = New-Object System.Collections.Queue
            foreach ($app in ($script:allApps | Select-Object -First 60)) { $script:warm.Enqueue($app.Path) }
        } elseif ($script:warm.Count) { [void](Get-AppImage $script:warm.Dequeue()) }
        else { $this.Stop() }
    } catch { $this.Stop() }
})
$warmTimer.Start()

# ------------------------------------------------------------------ hotkeys, session and timers
$sink = New-Object HotkeySink
$busy = @()
if (-not [MS]::RegisterHotKey($sink.Handle, 1, 0x4003, 0x20)) { $busy += 'Ctrl+Alt+Space' }
if ($busy.Count) { Show-Alert "Shortcut already in use: $($busy -join ', ')" }
if (-not [MS]::RegisterHotKey($sink.Handle, 5, 0x4003, 0x43)) { Show-Alert 'Ctrl+Alt+C is already in use' }
if (-not [MS]::RegisterHotKey($sink.Handle, 6, 0x4003, 0x46)) { Show-Alert 'Ctrl+Alt+F is already in use' }
[MS]::WatchSession()
if ($config.ReplaceStart) { [StartHook]::Start() }

$script:startAt = $null
$script:watchStart = $null
$script:lastLevel = [Speaker]::Level()
$script:startPid = 0
# Safety net: if the old Start menu opens by any route, close it and show Orbit.
function Watch-OldStart {
    $front = [MS]::GetForegroundWindow()
    if ($null -eq $script:startAt -and [MS]::ClassOf($front) -eq 'Windows.UI.Core.CoreWindow') {
        $owner = [uint32]0; [void][MS]::GetWindowThreadProcessId($front, [ref]$owner)
        $process = Get-Process -Id $owner -ErrorAction SilentlyContinue
        if ($null -ne $process -and $process.ProcessName -eq 'StartMenuExperienceHost') {
            [MS]::keybd_event(0x1B, 0, 0, [UIntPtr]::Zero); [MS]::keybd_event(0x1B, 0, 2, [UIntPtr]::Zero)
            $script:startAt = (Get-Date).AddMilliseconds(220)
        }
    }
    if ($null -ne $script:startAt -and (Get-Date) -ge $script:startAt) {
        $script:startAt = $null
        if (-not $orbit.IsVisible) { Show-Orbit }
    }
}
$fast = New-Object System.Windows.Threading.DispatcherTimer
$fast.Interval = [TimeSpan]::FromMilliseconds(40)
$fast.Add_Tick({
    try {
        if ($stopSignal.WaitOne(0)) { [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown(); return }
        $key = [HotkeySink]::Pressed
        if ($key) {
            [HotkeySink]::Pressed = 0
            if ($key -eq 1) { Show-Orbit }
            elseif ($key -eq 5) { Show-Panel }
            elseif ($key -eq 6) { Switch-Focus }
        }
        if ([StartHook]::Requested) { [StartHook]::Requested = $false; Show-Orbit }
        if ($config.ReplaceStart) { Watch-OldStart }
        if ($config.Island) {
            if ($config.ReplaceVolume) { [MS]::VolumeFlyout(6) }
            $level = [Speaker]::Level()
            if ($level -ne $script:lastLevel -and $level -ne -2) {
                $first = $script:lastLevel -eq -2
                $script:lastLevel = $level
                if (-not $first) { Show-Sound }
            }
        }
        Watch-ActionCentre
        Watch-Focus
        Watch-Dock
        if ($config.Animate) { Watch-Windows }
        if ([MS]::Unlocked) { [MS]::Unlocked = $false; if ($config.Welcome) { Show-Welcome } }
    } catch { $_ | Out-String | Add-Content -LiteralPath $ErrorLog }
})
$script:tick = 0
$slow = New-Object System.Windows.Threading.DispatcherTimer
$slow.Interval = [TimeSpan]::FromSeconds(1)
$slow.Add_Tick({
    try {
        $script:tick++
        $calm = (Get-Date) -gt $script:busyUntil
        if ($calm) {
            Update-Island
            if ($script:tick % 2 -eq 0) { Watch-Notices }
        }
        Check-EyeBreak
        $idle = [MS]::IdleSeconds()
        if ($idle -lt 5) { $script:idleShown = $false }
        if ($config.Welcome -and $idle -ge 120 -and -not $script:idleShown -and $null -eq $script:cover) {
            # Never cover a full-screen film or presentation.
            $top = [MS]::GetForegroundWindow()
            $box = [MS]::Bounds($top)
            $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $covered = @('Progman', 'WorkerW') -notcontains [MS]::ClassOf($top) -and $box.Left -le 0 -and $box.Top -le 0 -and $box.Right -ge $area.Width -and $box.Bottom -ge $area.Height -and ([MS]::GetWindowLong($top, -16) -band 0x00C00000) -ne 0x00C00000
            if ($null -ne $script:media) {
                try {
                    $session = $script:media.GetCurrentSession()
                    if ($null -ne $session -and "$($session.GetPlaybackInfo().PlaybackStatus)" -eq 'Playing') { $covered = $true }
                } catch { }
            }
            if (-not $covered) { $script:idleShown = $true; Show-Welcome }
        }
        if (($script:mode -eq 'alert' -or $script:mode -eq 'media') -and (Get-Date) -gt $script:alertUntil -and -not $ids.Pill.IsMouseOver) { Set-Mode 'small' }
        # Is a full-screen video or game in front?
        $front = [MS]::GetForegroundWindow()
        $owner = [uint32]0; [void][MS]::GetWindowThreadProcessId($front, [ref]$owner)
        $full = $false
        if ($owner -ne $PID -and @('Progman', 'WorkerW') -notcontains [MS]::ClassOf($front)) {
            $r = [MS]::Bounds($front)
            $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $full = $r.Left -le 0 -and $r.Top -le 0 -and $r.Right -ge $screen.Width -and $r.Bottom -ge $screen.Height -and ([MS]::GetWindowLong($front, -16) -band 0x00C00000) -ne 0x00C00000
        }
        Keep-Dock $full
        if ($config.Island) {
            $island.Left = ([System.Windows.SystemParameters]::PrimaryScreenWidth - $island.Width) / 2
            # Volume changes and notifications still show over full-screen apps.
            if ($full -and $script:mode -eq 'small') { $island.Visibility = 'Hidden' } else { $island.Visibility = 'Visible' }
        }
    } catch { $_ | Out-String | Add-Content -LiteralPath $ErrorLog }
})
[System.Windows.Threading.Dispatcher]::CurrentDispatcher.Add_UnhandledException({
    $_.Handled = $true
    $_.Exception.ToString() | Add-Content -LiteralPath $ErrorLog
})
Update-Island
# Windows that are already open do not get an opening animation.
foreach ($id in [MS]::AppWindows()) { $script:known[$id] = $true }
# Pause the standard Windows animation so it does not play over the page flip.
$oldAnimation = $null
if ($config.Animate) { $oldAnimation = [MS]::SwapAnimation(0) }
if ($config.Dock) { Enable-Dock }
$fast.Start(); $slow.Start()
if ($config.Welcome) { Show-Welcome }
try { [System.Windows.Threading.Dispatcher]::Run() }
finally {
    if ($null -ne $oldAnimation) { [void][MS]::SwapAnimation($oldAnimation) }
    if ($config.Island -and $config.ReplaceVolume) { [MS]::VolumeFlyout(9) }
}

[void][MS]::UnregisterHotKey($sink.Handle, 1)
[void][MS]::UnregisterHotKey($sink.Handle, 5)
[void][MS]::UnregisterHotKey($sink.Handle, 6)
$mutex.ReleaseMutex()
