# MonoGlass - black and white glass customizer for Windows 10 and 11
# Runs on the built-in Windows PowerShell 5.1. No administrator rights needed.
# Every setting is backed up before it is changed.
param([switch]$GlassAgent)

$ErrorActionPreference = 'Stop'
$AppDir     = Join-Path $env:LOCALAPPDATA 'MonoGlass'
$IconDir    = Join-Path $AppDir 'icons'
$BackupFile = Join-Path $AppDir 'backup.json'
$GlassFile  = Join-Path $AppDir 'glass.json'
$AgentCopy  = Join-Path $AppDir 'MonoGlassAgent.ps1'
$Build      = [Environment]::OSVersion.Version.Build
$IsWin11    = $Build -ge 22000
New-Item -ItemType Directory -Force -Path $IconDir | Out-Null

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Drawing, System.Windows.Forms

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class MG {
    [StructLayout(LayoutKind.Sequential)]
    public struct AccentPolicy { public int State; public int Flags; public uint Color; public int Animation; }
    [StructLayout(LayoutKind.Sequential)]
    public struct CompositionData { public int Attribute; public IntPtr Data; public int Size; }
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    public struct APPBARDATA { public int cbSize; public IntPtr hWnd; public uint uCallbackMessage; public uint uEdge; public RECT rc; public IntPtr lParam; }

    [DllImport("user32.dll")] static extern int SetWindowCompositionAttribute(IntPtr hwnd, ref CompositionData data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool SystemParametersInfo(uint action, uint param, string value, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr wp, string lp, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint PrivateExtractIcons(string file, int index, int cx, int cy, IntPtr[] icons, uint[] ids, uint count, uint flags);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern int SetWindowRgn(IntPtr hwnd, IntPtr rgn, bool redraw);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int l, int t, int r, int b, int w, int h);
    [DllImport("shell32.dll")] public static extern void SHChangeNotify(int eventId, uint flags, IntPtr a, IntPtr b);
    [DllImport("shell32.dll")] static extern IntPtr SHAppBarMessage(uint msg, ref APPBARDATA data);

    public static void Accent(IntPtr hwnd, int state, uint color) {
        AccentPolicy p = new AccentPolicy();
        p.State = state; p.Flags = 2; p.Color = color;
        int size = Marshal.SizeOf(p);
        IntPtr ptr = Marshal.AllocHGlobal(size);
        try {
            Marshal.StructureToPtr(p, ptr, false);
            CompositionData d = new CompositionData();
            d.Attribute = 19; d.Data = ptr; d.Size = size;
            SetWindowCompositionAttribute(hwnd, ref d);
        } finally { Marshal.FreeHGlobal(ptr); }
    }
    public static void Taskbars(int state, uint color) {
        IntPtr main = FindWindow("Shell_TrayWnd", null);
        if (main != IntPtr.Zero) Accent(main, state, color);
        IntPtr next = FindWindowEx(IntPtr.Zero, IntPtr.Zero, "Shell_SecondaryTrayWnd", null);
        while (next != IntPtr.Zero) {
            Accent(next, state, color);
            next = FindWindowEx(IntPtr.Zero, next, "Shell_SecondaryTrayWnd", null);
        }
    }
    public static void Broadcast(string area) {
        IntPtr r;
        SendMessageTimeout(new IntPtr(0xffff), 0x001A, IntPtr.Zero, area, 2, 2000, out r);
    }
    public static IntPtr ExtractIcon(string file, int index, int size) {
        IntPtr[] h = new IntPtr[1]; uint[] id = new uint[1];
        uint n = PrivateExtractIcons(file, index, size, size, h, id, 1, 0);
        if (n == 0 || n == 0xFFFFFFFF) return IntPtr.Zero;
        return h[0];
    }
    public static bool GetAutoHide() {
        APPBARDATA d = new APPBARDATA(); d.cbSize = Marshal.SizeOf(d);
        return (SHAppBarMessage(4, ref d).ToInt64() & 1) != 0;
    }
    public static void SetAutoHide(bool on) {
        APPBARDATA d = new APPBARDATA(); d.cbSize = Marshal.SizeOf(d);
        d.hWnd = FindWindow("Shell_TrayWnd", null);
        d.lParam = new IntPtr(on ? 1 : 2);
        SHAppBarMessage(10, ref d);
    }
}
'@

# ------------------------------------------------------------------ glass agent
# Windows 10 resets the taskbar look often, so a small hidden process re-applies it.
function Get-GlassColor([string]$tint, [int]$percent) {
    $a = [uint64][math]::Round(255 * $percent / 100)
    if ($a -lt 1) { $a = 1 }
    $rgb = [uint64]0
    if ($tint -eq 'White') { $rgb = [uint64]16777215 }
    return [uint32]($a * 16777216 + $rgb)
}

if ($GlassAgent) {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'Local\MonoGlassAgent', [ref]$created)
    if (-not $created) { exit }
    $stop = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, 'Local\MonoGlassStop')
    $stamp = [datetime]::MinValue; $state = 3; $color = [uint32]1
    do {
        try {
            $item = Get-Item -LiteralPath $GlassFile
            if ($item.LastWriteTimeUtc -ne $stamp) {
                $cfg = Get-Content -LiteralPath $GlassFile -Raw | ConvertFrom-Json
                $state = [int]$cfg.State
                $color = Get-GlassColor $cfg.Tint ([int]$cfg.Opacity)
                $stamp = $item.LastWriteTimeUtc
            }
            [MG]::Taskbars($state, $color)
        } catch { }
    } while (-not $stop.WaitOne(100))
    [MG]::Taskbars(0, [uint32]0)
    $mutex.ReleaseMutex()
    exit
}

[MG]::SetProcessDPIAware() | Out-Null

# ------------------------------------------------------------------ backup
$Backup = @{ Registry = @{}; Shortcuts = @{}; AutoHide = $null; Wallpaper = $null; ClassicMenuExisted = $null; LockScreen = $null }
if (Test-Path -LiteralPath $BackupFile) {
    $saved = Get-Content -LiteralPath $BackupFile -Raw | ConvertFrom-Json
    foreach ($p in $saved.Registry.PSObject.Properties)  { $Backup.Registry[$p.Name]  = $p.Value }
    foreach ($p in $saved.Shortcuts.PSObject.Properties) { $Backup.Shortcuts[$p.Name] = $p.Value }
    $Backup.AutoHide = $saved.AutoHide
    $Backup.Wallpaper = $saved.Wallpaper
    $Backup.ClassicMenuExisted = $saved.ClassicMenuExisted
    $Backup.LockScreen = $saved.LockScreen
}
function Save-Backup {
    $tmp = "$BackupFile.tmp"
    $Backup | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $BackupFile -Force
}

# ------------------------------------------------------------------ registry (current user only)
$CV       = 'Software\Microsoft\Windows\CurrentVersion'
$Advanced = "$CV\Explorer\Advanced"
$Personal = "$CV\Themes\Personalize"
$Classic  = 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'

function Get-Reg([string]$path, [string]$name, $default = $null) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($path)
    if ($null -eq $key) { return $default }
    try { return $key.GetValue($name, $default, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
    finally { $key.Close() }
}
function Backup-Reg([string]$path, [string]$name) {
    $id = "$path|$name"
    if ($Backup.Registry.ContainsKey($id)) { return }
    $entry = @{ Path = $path; Name = $name; Existed = $false; Kind = $null; Value = $null }
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($path)
    if ($null -ne $key) {
        if ($key.GetValueNames() -contains $name) {
            $entry.Existed = $true
            $entry.Kind = $key.GetValueKind($name).ToString()
            $entry.Value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        }
        $key.Close()
    }
    $Backup.Registry[$id] = $entry
    Save-Backup
}
function Write-Reg([string]$path, [string]$name, $value, [string]$kind) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($path)
    try {
        if ($kind -eq 'DWord')      { $value = [int]$value }
        elseif ($kind -eq 'QWord')  { $value = [long]$value }
        elseif ($kind -eq 'Binary') { $value = [byte[]]@($value) }
        else                        { $value = [string]$value }
        $key.SetValue($name, $value, [Microsoft.Win32.RegistryValueKind]$kind)
    } finally { $key.Close() }
}
function Set-Reg([string]$path, [string]$name, $value, [string]$kind = 'DWord') {
    Backup-Reg $path $name
    Write-Reg $path $name $value $kind
}

function Update-Shell {
    [MG]::Broadcast('ImmersiveColorSet')
    [MG]::Broadcast('TraySettings')
    [MG]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
}
function Restart-Explorer {
    Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
}

# ------------------------------------------------------------------ theme and wallpaper
function Set-ThemeMode([int]$apps, [int]$system) {
    Set-Reg $Personal 'AppsUseLightTheme' $apps
    Set-Reg $Personal 'SystemUsesLightTheme' $system
    if ($system -eq 1) { Set-Reg $Personal 'ColorPrevalence' 0 }
    Update-Shell
}
function Set-MonoAccent {
    # Eight RGBA shades, light to dark. All grey.
    $palette = New-Object System.Collections.Generic.List[byte]
    foreach ($g in 0xF2, 0xD9, 0xB3, 0x6E, 0x4A, 0x2E, 0x17, 0x88) {
        foreach ($b in $g, $g, $g, 0xFF) { $palette.Add([byte]$b) }
    }
    $mid  = [BitConverter]::ToInt32([byte[]](0x4A, 0x4A, 0x4A, 0xFF), 0)
    $dark = [BitConverter]::ToInt32([byte[]](0x1F, 0x1F, 0x1F, 0xFF), 0)
    $accentKey = "$CV\Explorer\Accent"
    $dwm = 'Software\Microsoft\Windows\DWM'
    Set-Reg 'Control Panel\Desktop' 'AutoColorization' 0
    Set-Reg $accentKey 'AccentPalette' $palette.ToArray() 'Binary'
    Set-Reg $accentKey 'AccentColorMenu' $mid
    Set-Reg $accentKey 'StartColorMenu' $dark
    Set-Reg $dwm 'AccentColor' $mid
    Set-Reg $dwm 'ColorizationColor' $mid
    Set-Reg $dwm 'ColorizationAfterglow' $mid
    Update-Shell
}

function Backup-Wallpaper {
    if ($null -ne $Backup.Wallpaper) { return }
    $desk = 'Control Panel\Desktop'
    foreach ($n in 'WallPaper', 'WallpaperStyle', 'TileWallpaper') { Backup-Reg $desk $n }
    $copy = $null
    $current = Join-Path $env:APPDATA 'Microsoft\Windows\Themes\TranscodedWallpaper'
    if (Test-Path -LiteralPath $current) {
        $copy = Join-Path $AppDir 'original-wallpaper.jpg'
        Copy-Item -LiteralPath $current -Destination $copy -Force
    }
    $Backup.Wallpaper = @{ Path = [string](Get-Reg $desk 'WallPaper' ''); Copy = $copy }
    Save-Backup
}
function Set-Wallpaper([string]$file) {
    Set-Reg 'Control Panel\Desktop' 'WallpaperStyle' '10' 'String'
    Set-Reg 'Control Panel\Desktop' 'TileWallpaper' '0' 'String'
    if (-not [MG]::SystemParametersInfo(20, 0, $file, 3)) { throw 'Windows did not accept the wallpaper.' }
}
function New-MonoWallpaper([bool]$white) {
    Backup-Wallpaper
    $size = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $w = $size.Width; $h = $size.Height
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    if ($white) { $top = 250; $bottom = 205; $ink = 0 } else { $top = 34; $bottom = 0; $ink = 255 }
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect,
        [System.Drawing.Color]::FromArgb($top, $top, $top),
        [System.Drawing.Color]::FromArgb($bottom, $bottom, $bottom), [single]60)
    $g.FillRectangle($bg, $rect)
    # three soft glass discs: x, y, diameter (as fractions of the screen)
    foreach ($c in @(@(0.52, -0.18, 0.80), @(0.10, 0.50, 0.62), @(0.68, 0.46, 0.34))) {
        $d = [int]($c[2] * $h)
        $r = New-Object System.Drawing.Rectangle([int]($c[0] * $w), [int]($c[1] * $h), $d, $d)
        $fill = New-Object System.Drawing.Drawing2D.LinearGradientBrush($r,
            [System.Drawing.Color]::FromArgb(70, $ink, $ink, $ink),
            [System.Drawing.Color]::FromArgb(4, $ink, $ink, $ink), [single]55)
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(75, $ink, $ink, $ink), [single]2)
        $g.FillEllipse($fill, $r)
        $g.DrawEllipse($pen, $r)
        $fill.Dispose(); $pen.Dispose()
    }
    $name = 'wallpaper-black.png'; if ($white) { $name = 'wallpaper-white.png' }
    $file = Join-Path $AppDir $name
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $bg.Dispose(); $g.Dispose(); $bmp.Dispose()
    Set-Wallpaper $file
}
function ConvertTo-Grey([System.Drawing.Image]$source, [int]$width, [int]$height) {
    $out = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($out)
    $g.InterpolationMode = 'HighQualityBicubic'
    $m = New-Object System.Drawing.Imaging.ColorMatrix
    $m.Matrix00 = 0.299; $m.Matrix01 = 0.299; $m.Matrix02 = 0.299
    $m.Matrix10 = 0.587; $m.Matrix11 = 0.587; $m.Matrix12 = 0.587
    $m.Matrix20 = 0.114; $m.Matrix21 = 0.114; $m.Matrix22 = 0.114
    $attr = New-Object System.Drawing.Imaging.ImageAttributes
    $attr.SetColorMatrix($m)
    $attr.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
    $dest = New-Object System.Drawing.Rectangle(0, 0, $width, $height)
    $g.DrawImage($source, $dest, 0, 0, $source.Width, $source.Height, [System.Drawing.GraphicsUnit]::Pixel, $attr)
    $g.Dispose(); $attr.Dispose()
    return $out
}
function Set-GreyPicture([string]$path) {
    Backup-Wallpaper
    $img = [System.Drawing.Image]::FromFile($path)
    try { $grey = ConvertTo-Grey $img $img.Width $img.Height } finally { $img.Dispose() }
    $file = Join-Path $AppDir ('wallpaper-photo-{0}.png' -f (Get-Date -Format 'yyyyMMddHHmmss'))
    $grey.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $grey.Dispose()
    Set-Wallpaper $file
}

# ------------------------------------------------------------------ icons
function Get-Hash([string]$text) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $bytes = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text.ToLower()))
    return ([BitConverter]::ToString($bytes) -replace '-', '')
}
function Save-Ico([System.Drawing.Bitmap]$source, [string]$file) {
    $sizes = 256, 64, 48, 32, 24, 16
    $images = New-Object System.Collections.ArrayList
    foreach ($s in $sizes) {
        $b = New-Object System.Drawing.Bitmap($s, $s, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($b)
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($source, 0, 0, $s, $s)
        $g.Dispose()
        $ms = New-Object System.IO.MemoryStream
        $b.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        [void]$images.Add($ms.ToArray())
        $ms.Dispose(); $b.Dispose()
    }
    $stream = [System.IO.File]::Create($file)
    $out = New-Object System.IO.BinaryWriter($stream)
    try {
        $out.Write([uint16]0); $out.Write([uint16]1); $out.Write([uint16]$sizes.Count)
        $offset = 6 + 16 * $sizes.Count
        for ($i = 0; $i -lt $sizes.Count; $i++) {
            $dim = $sizes[$i]; if ($dim -eq 256) { $dim = 0 }
            $out.Write([byte]$dim); $out.Write([byte]$dim); $out.Write([byte]0); $out.Write([byte]0)
            $out.Write([uint16]1); $out.Write([uint16]32)
            $out.Write([uint32]$images[$i].Length); $out.Write([uint32]$offset)
            $offset += $images[$i].Length
        }
        foreach ($data in $images) { $out.Write([byte[]]$data) }
    } finally { $out.Close() }
}
function New-GreyIcon([string]$location, [string]$fallback, [string]$id) {
    $file = $location; $index = 0
    if ($location -match '^(.*),\s*(-?\d+)\s*$') { $file = $Matches[1]; $index = [int]$Matches[2] }
    $file = [Environment]::ExpandEnvironmentVariables($file.Trim().Trim('"'))
    if (-not $file) { $file = $fallback; $index = 0 }
    if (-not $file -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    $handle = [MG]::ExtractIcon($file, $index, 256)
    if ($handle -eq [IntPtr]::Zero) { return $null }
    try {
        $icon = [System.Drawing.Icon]::FromHandle($handle)
        $bmp = $icon.ToBitmap()
        $grey = ConvertTo-Grey $bmp 256 256
        $target = Join-Path $IconDir "$id.ico"
        Save-Ico $grey $target
        $bmp.Dispose(); $grey.Dispose()
        return $target
    } finally { [void][MG]::DestroyIcon($handle) }
}
function Convert-DesktopShortcuts {
    $shell = New-Object -ComObject WScript.Shell
    $done = 0; $skipped = 0
    $desktop = [Environment]::GetFolderPath('Desktop')
    foreach ($lnk in Get-ChildItem -LiteralPath $desktop -Filter *.lnk -File) {
        try {
            $s = $shell.CreateShortcut($lnk.FullName)
            $original = $s.IconLocation
            if ($original.StartsWith($IconDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $new = New-GreyIcon $original $s.TargetPath (Get-Hash $lnk.FullName)
            if (-not $new) { $skipped++; continue }
            if (-not $Backup.Shortcuts.ContainsKey($lnk.FullName)) {
                $Backup.Shortcuts[$lnk.FullName] = $original
                Save-Backup
            }
            $s.IconLocation = "$new,0"
            $s.Save()
            $done++
        } catch { $skipped++ }
    }
    Update-Shell
    return "$done desktop shortcut icon(s) made black and white. $skipped skipped."
}

$SystemIcons = @(
    @{ Id = '{20D04FE0-3AEA-1069-A2D8-08002B30309D}'; Label = 'This PC' },
    @{ Id = '{645FF040-5081-101B-9F08-00AA002F954E}'; Label = 'Recycle Bin' },
    @{ Id = '{59031a47-3f72-44a7-89c5-5595fe6b30ee}'; Label = 'User folder' },
    @{ Id = '{F02C1A0D-BE21-4350-88B0-7367F96EF3C0}'; Label = 'Network' }
)
function Convert-SystemIcons {
    $count = 0
    foreach ($item in $SystemIcons) {
        $path = "$CV\Explorer\CLSID\$($item.Id)\DefaultIcon"
        $names = @('')
        if ($item.Label -eq 'Recycle Bin') { $names = @('empty', 'full', '') }
        foreach ($name in $names) {
            $current = Get-Reg $path $name
            if (-not $current) {
                $root = [Microsoft.Win32.Registry]::ClassesRoot.OpenSubKey("CLSID\$($item.Id)\DefaultIcon")
                if ($null -ne $root) {
                    $current = $root.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    $root.Close()
                }
            }
            if (-not $current -or $current.StartsWith($IconDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $new = New-GreyIcon $current $null (Get-Hash "$($item.Id)$name")
            if ($new) { Set-Reg $path $name "$new,0" 'String'; $count++ }
        }
    }
    Update-Shell
    return "$count system icon image(s) made black and white."
}

# ------------------------------------------------------------------ taskbar glass control
function Stop-Glass {
    $handle = $null
    if ([System.Threading.EventWaitHandle]::TryOpenExisting('Local\MonoGlassStop', [ref]$handle)) {
        [void]$handle.Set(); $handle.Close()
        Start-Sleep -Milliseconds 400
    }
}
function Get-AgentArguments { return "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$AgentCopy`" -GlassAgent" }
# Windows normally waits several seconds before running startup items.
function Remove-StartupDelay { Set-Reg "$CV\Explorer\Serialize" 'StartupDelayInMSec' 0 }
function Start-Glass([int]$state, [string]$tint, [int]$opacity, [bool]$atLogin) {
    @{ State = $state; Tint = $tint; Opacity = $opacity } | ConvertTo-Json | Set-Content -LiteralPath $GlassFile
    Copy-Item -LiteralPath $PSCommandPath -Destination $AgentCopy -Force
    Set-Reg $Personal 'EnableTransparency' 1
    Start-Process powershell.exe -ArgumentList (Get-AgentArguments) -WindowStyle Hidden
    $link = Join-Path ([Environment]::GetFolderPath('Startup')) 'MonoGlass Taskbar.lnk'
    if ($atLogin) {
        Remove-StartupDelay
        $s = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
        $s.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $s.Arguments = Get-AgentArguments
        $s.WindowStyle = 7
        $s.Save()
    } elseif (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link }
}
function Disable-Glass {
    Stop-Glass
    $link = Join-Path ([Environment]::GetFolderPath('Startup')) 'MonoGlass Taskbar.lnk'
    if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link }
}

# ------------------------------------------------------------------ icon designer
function Get-ShapePath([string]$shape) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    if ($shape -eq 'Circle') { $p.AddEllipse(8, 8, 240, 240); return ,$p }
    $d = 120; if ($shape -eq 'Soft square') { $d = 56 }
    $p.AddArc(8, 8, $d, $d, 180, 90)
    $p.AddArc(248 - $d, 8, $d, $d, 270, 90)
    $p.AddArc(248 - $d, 248 - $d, $d, $d, 0, 90)
    $p.AddArc(8, 248 - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return ,$p
}
# Draws a glass tile and places the (grey) original symbol, or your own picture, on it.
function New-TileBitmap([System.Drawing.Image]$symbol, [string]$shape, [string]$style) {
    $tile = New-Object System.Drawing.Bitmap(256, 256, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($tile)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
    $path = Get-ShapePath $shape
    $top = 90; $bottom = 8; $alpha = 255
    if ($style -eq 'White glass') { $top = 255; $bottom = 200 }
    if ($style -eq 'Clear glass') { $top = 190; $bottom = 60; $alpha = 120 }
    $area = New-Object System.Drawing.Rectangle(0, 0, 256, 256)
    $fill = New-Object System.Drawing.Drawing2D.LinearGradientBrush($area,
        [System.Drawing.Color]::FromArgb($alpha, $top, $top, $top),
        [System.Drawing.Color]::FromArgb($alpha, $bottom, $bottom, $bottom), [single]70)
    $g.FillPath($fill, $path)
    $shineArea = New-Object System.Drawing.Rectangle(0, 0, 256, 128)
    $shine = New-Object System.Drawing.Drawing2D.LinearGradientBrush($shineArea,
        [System.Drawing.Color]::FromArgb(110, 255, 255, 255),
        [System.Drawing.Color]::FromArgb(0, 255, 255, 255), [single]90)
    $g.SetClip($path)
    $g.FillRectangle($shine, 0, 0, 256, 127)
    $g.ResetClip()
    $grey = ConvertTo-Grey $symbol 160 160
    $g.DrawImage($grey, 48, 48, 160, 160)
    $edge = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(170, 255, 255, 255), [single]4)
    $g.DrawPath($edge, $path)
    $grey.Dispose(); $fill.Dispose(); $shine.Dispose(); $edge.Dispose(); $path.Dispose(); $g.Dispose()
    return $tile
}
function Get-SourceBitmap([string]$location, [string]$fallback) {
    $file = $location; $index = 0
    if ($location -match '^(.*),\s*(-?\d+)\s*$') { $file = $Matches[1]; $index = [int]$Matches[2] }
    $file = [Environment]::ExpandEnvironmentVariables($file.Trim().Trim('"'))
    if (-not $file) { $file = $fallback; $index = 0 }
    if (-not $file -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    $handle = [MG]::ExtractIcon($file, $index, 256)
    if ($handle -eq [IntPtr]::Zero) { return $null }
    try { return [System.Drawing.Icon]::FromHandle($handle).ToBitmap() }
    finally { [void][MG]::DestroyIcon($handle) }
}
function Set-ShortcutTile([string]$link, [string]$shape, [string]$style, [string]$picture) {
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
    $current = $s.IconLocation
    # Always design from the original icon so restyling never stacks tiles.
    $original = $current
    if ($Backup.Shortcuts.ContainsKey($link)) { $original = [string]$Backup.Shortcuts[$link] }
    if ($picture) { $symbol = [System.Drawing.Image]::FromFile($picture) }
    else { $symbol = Get-SourceBitmap $original $s.TargetPath }
    if ($null -eq $symbol) { return $false }
    $tile = New-TileBitmap $symbol $shape $style
    $target = Join-Path $IconDir ((Get-Hash "$link|$shape|$style|$picture") + '.ico')
    Save-Ico $tile $target
    $tile.Dispose(); $symbol.Dispose()
    if (-not $Backup.Shortcuts.ContainsKey($link)) { $Backup.Shortcuts[$link] = $current; Save-Backup }
    $s.IconLocation = "$target,0"
    $s.Save()
    return $true
}

# ------------------------------------------------------------------ lock screen
function Wait-WinRT($operation, $resultType) {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $kind = 'IAsyncAction'; if ($resultType) { $kind = 'IAsyncOperation`1' }
    $method = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq $kind })[0]
    if ($resultType) { $method = $method.MakeGenericMethod($resultType) }
    $task = $method.Invoke($null, @($operation))
    if (-not $task.Wait(15000)) { throw 'Windows took too long to answer.' }
    if ($resultType) { return $task.Result }
}
function Set-LockImage([string]$path) {
    $fileType = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    $lock = [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]
    $file = Wait-WinRT ($fileType::GetFileFromPathAsync($path)) $fileType
    Wait-WinRT ($lock::SetImageFileAsync($file)) $null
}
function New-LockScreen([string]$name, [string]$style = 'Neon') {
    if ($null -eq $Backup.LockScreen) {
        $copy = ''
        try {
            $lock = [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]
            $old = $lock::OriginalImageFile.LocalPath
            if (Test-Path -LiteralPath $old) {
                $copy = Join-Path $AppDir ('original-lockscreen' + [System.IO.Path]::GetExtension($old))
                Copy-Item -LiteralPath $old -Destination $copy -Force
            }
        } catch { $copy = '' }
        $Backup.LockScreen = $copy
        Save-Backup
    }
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $w = $screen.Width; $h = $screen.Height
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.Clear([System.Drawing.Color]::FromArgb(6, 6, 10))
    if ($style -eq 'Black and white') { $hues = @('#FFFFFF', '#BBBBBB', '#888888', '#DDDDDD') }
    elseif ($style -eq 'Sunset') { $hues = @('#FF7A18', '#FF2E63', '#9B2CFF', '#FFD200') }
    else { $hues = @('#00E5FF', '#FF2BD6', '#7A5CFF', '#39FF88') }
    $colors = @($hues | ForEach-Object { [System.Drawing.ColorTranslator]::FromHtml($_) })
    # soft coloured light: x, y, size as fractions
    $spots = @(@(0.05, -0.30, 0.95), @(0.62, -0.20, 0.85), @(0.58, 0.48, 0.95), @(0.14, 0.58, 0.70))
    for ($i = 0; $i -lt 4; $i++) {
        $d = [single]($spots[$i][2] * $h)
        $path = New-Object System.Drawing.Drawing2D.GraphicsPath
        $path.AddEllipse([single]($spots[$i][0] * $w), [single]($spots[$i][1] * $h), $d, $d)
        $light = New-Object System.Drawing.Drawing2D.PathGradientBrush($path)
        $light.CenterColor = [System.Drawing.Color]::FromArgb(85, $colors[$i])
        $light.SurroundColors = [System.Drawing.Color[]]@([System.Drawing.Color]::FromArgb(0, $colors[$i]))
        $g.FillPath($light, $path)
        $light.Dispose(); $path.Dispose()
    }
    # flowing neon ribbons: drawn wide and faint first, then thin and bright
    for ($i = 0; $i -lt 4; $i++) {
        $y = 0.52 + 0.07 * $i
        foreach ($layer in @(@(0.045, 10), @(0.022, 22), @(0.008, 60), @(0.0022, 230))) {
            $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb($layer[1], $colors[$i]), [single]($layer[0] * $h))
            $g.DrawBezier($pen, [single](-0.05 * $w), [single](($y + 0.18) * $h), [single](0.30 * $w), [single](($y - 0.34 + 0.05 * $i) * $h),
                [single](0.62 * $w), [single](($y + 0.42 - 0.08 * $i) * $h), [single](1.05 * $w), [single](($y - 0.22) * $h))
            $pen.Dispose()
        }
    }
    # glass card, clear of the Windows clock at the bottom left
    $cw = [int]($w * 0.52); $ch = [int]($h * 0.40); $cx = [int](($w - $cw) / 2); $cy = [int]($h * 0.12); $d = [int]($ch * 0.40)
    $card = New-Object System.Drawing.Drawing2D.GraphicsPath
    $card.AddArc($cx, $cy, $d, $d, 180, 90); $card.AddArc($cx + $cw - $d, $cy, $d, $d, 270, 90)
    $card.AddArc($cx + $cw - $d, $cy + $ch - $d, $d, $d, 0, 90); $card.AddArc($cx, $cy + $ch - $d, $d, $d, 90, 90)
    $card.CloseFigure()
    $cardArea = New-Object System.Drawing.Rectangle($cx, $cy, $cw, $ch)
    $shade = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(130, 0, 0, 0))
    $g.FillPath($shade, $card)
    $shine = New-Object System.Drawing.Drawing2D.LinearGradientBrush($cardArea, [System.Drawing.Color]::FromArgb(75, 255, 255, 255), [System.Drawing.Color]::FromArgb(8, 255, 255, 255), [single]65)
    $g.FillPath($shine, $card)
    foreach ($layer in @(@(18, 18), @(9, 45), @(3, 255))) {
        $rainbow = New-Object System.Drawing.Drawing2D.LinearGradientBrush($cardArea, [System.Drawing.Color]::FromArgb($layer[1], $colors[0]), [System.Drawing.Color]::FromArgb($layer[1], $colors[1]), [single]20)
        $pen = New-Object System.Drawing.Pen($rainbow, [single]$layer[0])
        $g.DrawPath($pen, $card)
        $pen.Dispose(); $rainbow.Dispose()
    }
    $center = New-Object System.Drawing.StringFormat
    $center.Alignment = 'Center'; $center.LineAlignment = 'Center'
    $pixel = [System.Drawing.GraphicsUnit]::Pixel; $regular = [System.Drawing.FontStyle]::Regular
    $small = New-Object System.Drawing.Font('Segoe UI Light', [single]($h * 0.036), $regular, $pixel)
    $tiny = New-Object System.Drawing.Font('Segoe UI', [single]($h * 0.020), $regular, $pixel)
    $bigSize = [single]($h * 0.12)
    $big = New-Object System.Drawing.Font('Segoe Script', $bigSize, $regular, $pixel)
    while ($g.MeasureString($name, $big).Width -gt $cw * 0.85 -and $bigSize -gt 20) {
        $big.Dispose(); $bigSize -= 4
        $big = New-Object System.Drawing.Font('Segoe Script', $bigSize, $regular, $pixel)
    }
    $white = [System.Drawing.Brushes]::White
    $g.DrawString('W E L C O M E', $small, $white, (New-Object System.Drawing.RectangleF($cx, ($cy + $ch * 0.07), $cw, ($ch * 0.20))), $center)
    $g.DrawString($name, $big, $white, (New-Object System.Drawing.RectangleF($cx, ($cy + $ch * 0.24), $cw, ($ch * 0.56))), $center)
    $g.DrawString('Press any key and make today count', $tiny, $white, (New-Object System.Drawing.RectangleF($cx, ($cy + $ch * 0.80), $cw, ($ch * 0.14))), $center)
    $file = Join-Path $AppDir ('lockscreen-{0}.png' -f (Get-Date -Format 'yyyyMMddHHmmss'))
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $shade.Dispose(); $shine.Dispose(); $card.Dispose(); $small.Dispose(); $tiny.Dispose(); $big.Dispose(); $g.Dispose(); $bmp.Dispose()
    Set-LockImage $file
}

# ------------------------------------------------------------------ island control
$ShellCopy  = Join-Path $AppDir 'MonoShellRun.ps1'
$ShellStart = Join-Path ([Environment]::GetFolderPath('Startup')) 'MonoGlass Island.lnk'
function Stop-Shell {
    $handle = $null
    if ([System.Threading.EventWaitHandle]::TryOpenExisting('Local\MonoShellStop', [ref]$handle)) {
        [void]$handle.Set(); $handle.Close()
        Start-Sleep -Milliseconds 1500
    }
}
function Start-Shell([string]$name, [bool]$island, [bool]$welcome, [bool]$atLogin, [bool]$animate, [bool]$replaceStart, [bool]$useDock = $true) {
    $source = Join-Path (Split-Path $PSCommandPath) 'MonoShell.ps1'
    if (-not (Test-Path -LiteralPath $source)) { throw 'MonoShell.ps1 is missing. Extract the whole ZIP.' }
    Stop-Shell
    @{ Name = $name; Island = $island; Welcome = $welcome; Animate = $animate; ReplaceStart = $replaceStart; Dock = $useDock } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $AppDir 'shell.json') -Encoding UTF8
    Copy-Item -LiteralPath $source -Destination $ShellCopy -Force
    $arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$ShellCopy`""
    Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden
    if ($atLogin) {
        Remove-StartupDelay
        $s = (New-Object -ComObject WScript.Shell).CreateShortcut($ShellStart)
        $s.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $s.Arguments = $arguments
        $s.WindowStyle = 7
        $s.Save()
    } elseif (Test-Path -LiteralPath $ShellStart) { Remove-Item -LiteralPath $ShellStart }
}
function Disable-Shell {
    Stop-Shell
    # If the island was closed unexpectedly, bring the Windows taskbar back.
    $state = Join-Path $AppDir 'taskbar.json'
    if (Test-Path -LiteralPath $state) {
        $old = Get-Content -LiteralPath $state -Raw | ConvertFrom-Json
        [void][MG]::ShowWindow([MG]::FindWindow('Shell_TrayWnd', $null), 5)
        [MG]::SetAutoHide([bool]$old.AutoHide)
        Remove-Item -LiteralPath $state
        Restart-Explorer
    }
    if (Test-Path -LiteralPath $ShellStart) { Remove-Item -LiteralPath $ShellStart }
}

# ------------------------------------------------------------------ restore
function Restore-Everything {
    $problems = New-Object System.Collections.ArrayList
    Disable-Glass
    Disable-Shell
    if ($null -ne $Backup.LockScreen) {
        try {
            if (-not $Backup.LockScreen) { throw 'no copy' }
            Set-LockImage ([string]$Backup.LockScreen)
        } catch { [void]$problems.Add('Lock screen (choose it again in Settings > Personalization > Lock screen)') }
    }
    foreach ($e in @($Backup.Registry.Values)) {
        try {
            if ($e.Existed) { Write-Reg $e.Path $e.Name $e.Value $e.Kind }
            else {
                $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($e.Path, $true)
                if ($null -ne $key) { $key.DeleteValue($e.Name, $false); $key.Close() }
            }
        } catch { [void]$problems.Add("Setting $($e.Name)") }
    }
    if ($null -ne $Backup.ClassicMenuExisted) {
        try {
            if ($Backup.ClassicMenuExisted) { Write-Reg "$Classic\InprocServer32" '' '' 'String' }
            else { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($Classic, $false) }
        } catch { [void]$problems.Add('Right-click menu') }
    }
    $shell = New-Object -ComObject WScript.Shell
    foreach ($path in @($Backup.Shortcuts.Keys)) {
        try {
            if (Test-Path -LiteralPath $path) {
                $s = $shell.CreateShortcut($path)
                $s.IconLocation = [string]$Backup.Shortcuts[$path]
                $s.Save()
            }
        } catch { [void]$problems.Add("Shortcut $(Split-Path $path -Leaf)") }
    }
    if ($null -ne $Backup.Wallpaper) {
        $wp = [string]$Backup.Wallpaper.Path
        if ($wp -and -not (Test-Path -LiteralPath $wp)) { $wp = [string]$Backup.Wallpaper.Copy }
        if (-not [MG]::SystemParametersInfo(20, 0, $wp, 3)) { [void]$problems.Add('Wallpaper') }
    }
    Update-Shell
    Restart-Explorer
    # Set after the restart so the new taskbar keeps it.
    if ($null -ne $Backup.AutoHide) { [MG]::SetAutoHide([bool]$Backup.AutoHide) }
    if ($problems.Count -eq 0) {
        Move-Item -LiteralPath $BackupFile -Destination (Join-Path $AppDir ('restored-{0}.json' -f (Get-Date -Format 'yyyyMMddHHmmss'))) -Force
        $Backup.Registry = @{}; $Backup.Shortcuts = @{}
        $Backup.AutoHide = $null; $Backup.Wallpaper = $null; $Backup.ClassicMenuExisted = $null; $Backup.LockScreen = $null
        return 'Your previous settings were restored.'
    }
    return "Restored, except: $($problems -join ', '). The backup was kept."
}

# ------------------------------------------------------------------ user interface
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="MonoGlass" Width="880" Height="590" WindowStyle="None" ResizeMode="CanMinimize"
        AllowsTransparency="True" Background="Transparent" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="13" Foreground="White">
  <Window.Resources>
    <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="#26FFFFFF"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="Margin" Value="0,0,8,8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" CornerRadius="14" Background="{TemplateBinding Background}" BorderBrush="#55FFFFFF" BorderThickness="1" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="White"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.7"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Pill" TargetType="RadioButton">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Margin" Value="0,0,6,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="b" CornerRadius="13" Background="#1AFFFFFF" BorderBrush="#44FFFFFF" BorderThickness="1" Padding="13,5">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="White"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="b" Property="Background" Value="White"/>
                <Setter Property="Foreground" Value="Black"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Border x:Name="track" Width="44" Height="24" CornerRadius="12" Background="#33FFFFFF" BorderBrush="#66FFFFFF" BorderThickness="1">
                <Ellipse x:Name="knob" Width="18" Height="18" Fill="White" HorizontalAlignment="Left" Margin="2,0"/>
              </Border>
              <ContentPresenter Margin="12,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="track" Property="Background" Value="White"/>
                <Setter TargetName="knob" Property="Fill" Value="Black"/>
                <Setter TargetName="knob" Property="HorizontalAlignment" Value="Right"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border x:Name="Shell" CornerRadius="18" BorderThickness="1" BorderBrush="#66FFFFFF">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#80707070" Offset="0"/>
        <GradientStop Color="#8C000000" Offset="0.35"/>
        <GradientStop Color="#99000000" Offset="0.75"/>
        <GradientStop Color="#80505050" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Grid>
      <Grid.RowDefinitions><RowDefinition Height="52"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <Grid x:Name="TitleBar" Background="Transparent">
        <TextBlock x:Name="TitleText" Text="MONOGLASS" FontSize="16" FontWeight="SemiBold" Margin="22,0" VerticalAlignment="Center"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,6,0">
          <Button x:Name="MinButton" Content="_" Width="34" Height="30" Padding="0" Margin="0,0,6,0"/>
          <Button x:Name="CloseButton" Content="X" Width="34" Height="30" Padding="0" Margin="0,0,6,0"/>
        </StackPanel>
      </Grid>
      <Grid Grid.Row="1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="150"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <StackPanel x:Name="Nav" Margin="16,4,8,0"/>
        <Border Grid.Column="1" Margin="8,0,16,0" CornerRadius="16" Background="#14FFFFFF" BorderBrush="#33FFFFFF" BorderThickness="1">
          <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto" Padding="22,18">
            <Grid x:Name="Pages"/>
          </ScrollViewer>
        </Border>
      </Grid>
      <TextBlock x:Name="Status" Grid.Row="2" Margin="22,10,22,14" Foreground="#CCFFFFFF" Text="Ready. Your original settings are saved before each change."/>
    </Grid>
  </Border>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in 'Shell', 'TitleBar', 'TitleText', 'MinButton', 'CloseButton', 'Nav', 'Pages', 'Scroll', 'Status') { $ui[$n] = $window.FindName($n) }

function Show-Status([string]$text) { $ui.Status.Text = $text }
function Confirm-Action([string]$text) {
    return [System.Windows.MessageBox]::Show($window, $text, 'MonoGlass', 'YesNo', 'Question') -eq 'Yes'
}
function Add-Page([string]$name) {
    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Visibility = 'Collapsed'
    [void]$ui.Pages.Children.Add($panel)
    $tab = New-Object System.Windows.Controls.RadioButton
    $tab.Content = $name; $tab.GroupName = 'nav'; $tab.Tag = $panel
    $tab.Style = $window.FindResource('Pill')
    $tab.Add_Checked({
        foreach ($p in $ui.Pages.Children) { $p.Visibility = 'Collapsed' }
        $this.Tag.Visibility = 'Visible'
        $ui.Scroll.ScrollToTop()
    })
    [void]$ui.Nav.Children.Add($tab)
    return $panel
}
function Add-Text($panel, [string]$text, [int]$size = 13, [string]$color = '#CCFFFFFF') {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontSize = $size; $t.Foreground = $color; $t.Margin = '0,0,0,10'
    [void]$panel.Children.Add($t)
}
function Add-Title($panel, [string]$text) { Add-Text $panel $text 22 'White' }
function Add-Row($panel) {
    $row = New-Object System.Windows.Controls.WrapPanel
    $row.Margin = '0,0,0,8'
    [void]$panel.Children.Add($row)
    return $row
}
# Buttons keep their action in Tag so one handler can report errors for all of them.
function Add-Button($panel, [string]$text, [scriptblock]$action) {
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $text; $b.Tag = $action; $b.HorizontalAlignment = 'Left'
    $b.Add_Click({
        try {
            Show-Status 'Working...'
            $window.Cursor = [System.Windows.Input.Cursors]::Wait
            $result = & $this.Tag
            if ($result) { Show-Status ([string]$result) } else { Show-Status 'Done.' }
        } catch { Show-Status "Could not complete: $($_.Exception.Message)" }
        finally { $window.Cursor = $null }
    })
    [void]$panel.Children.Add($b)
}
$script:groupNumber = 0
function Add-Choice($panel, [string]$label, [string[]]$options, [int]$selected) {
    Add-Text $panel $label 13 'White'
    $row = Add-Row $panel
    $script:groupNumber++
    $buttons = @()
    for ($i = 0; $i -lt $options.Count; $i++) {
        $r = New-Object System.Windows.Controls.RadioButton
        $r.Content = $options[$i]; $r.GroupName = "g$($script:groupNumber)"
        $r.Style = $window.FindResource('Pill')
        $r.IsChecked = ($i -eq $selected)
        [void]$row.Children.Add($r)
        $buttons += $r
    }
    return ,$buttons
}
function Get-Choice($buttons) {
    for ($i = 0; $i -lt $buttons.Count; $i++) { if ($buttons[$i].IsChecked) { return $i } }
    return -1
}

# A registry setting shown as a row of choices. Only changed rows are written.
$script:Settings = New-Object System.Collections.ArrayList
function Add-Setting($panel, [string]$page, [string]$label, [string]$path, [string]$name, [string[]]$labels, [int[]]$values, [int]$default) {
    $current = [int](Get-Reg $path $name $default)
    $index = [array]::IndexOf($values, $current)
    $buttons = Add-Choice $panel $label $labels $index
    [void]$script:Settings.Add(@{ Page = $page; Label = $label; Path = $path; Name = $name; Values = $values; Buttons = $buttons; Initial = $index })
}
function Apply-Settings([string]$page) {
    $changed = 0; $failed = @()
    foreach ($s in $script:Settings) {
        if ($s.Page -ne $page) { continue }
        $i = Get-Choice $s.Buttons
        if ($i -lt 0 -or $i -eq $s.Initial) { continue }
        try { Set-Reg $s.Path $s.Name $s.Values[$i]; $s.Initial = $i; $changed++ }
        catch { $failed += $s.Label }
    }
    Update-Shell
    $text = "$changed setting(s) changed. If something looks the same, press Restart Explorer."
    if ($failed.Count) { $text += " Windows blocked: $($failed -join ', '). Change it in Settings > Personalization > Taskbar." }
    return $text
}

# ---------------- Home
$homePage = Add-Page 'Home'
Add-Title $homePage 'Black and white, in one click'
$osName = 'Windows 10'; if ($IsWin11) { $osName = 'Windows 11' }
Add-Text $homePage "Detected: $osName (build $Build)"
Add-Text $homePage 'The one-click look applies: dark mode, grey accent colour, transparency effects, a black glass wallpaper, and black and white desktop icons. On Windows 10 it also turns on taskbar glass. On Windows 11 use the Glass page to finish the taskbar.'
Add-Button $homePage 'TURN ON EVERYTHING (glass, island, Wesh Start, start with Windows)' {
    if (-not (Confirm-Action 'Turn on the glass effect, island, Wesh Start screen and animations, and start them every time you sign in?')) { return 'Cancelled.' }
    Set-ThemeMode 0 0
    Set-Reg $Personal 'EnableTransparency' 1
    $name = 'Wesh'
    $json = Join-Path $AppDir 'shell.json'
    if (Test-Path -LiteralPath $json) { $name = [string](Get-Content -LiteralPath $json -Raw -Encoding UTF8 | ConvertFrom-Json).Name }
    # Remember the auto-hide choice you had before, for Restore.
    if ($null -eq $Backup.AutoHide) {
        $before = [MG]::GetAutoHide()
        $state = Join-Path $AppDir 'taskbar.json'
        if (Test-Path -LiteralPath $state) { $before = [bool](Get-Content -LiteralPath $state -Raw | ConvertFrom-Json).AutoHide }
        $Backup.AutoHide = $before
        Save-Backup
    }
    Disable-Shell
    Disable-Glass
    if (-not $IsWin11) {
        # Clear the solid accent colour so the taskbar blur can show through.
        Set-Reg $Personal 'ColorPrevalence' 0
        Update-Shell
    }
    # A fresh taskbar removes anything an earlier version did to it.
    Restart-Explorer
    Start-Sleep -Seconds 2
    [MG]::SetAutoHide($true)
    if (-not $IsWin11) { Start-Glass 3 'Black' 35 $true }
    Start-Shell $name $true $true $true $true $true
    if ($IsWin11) { return 'Island and Wesh Start are on. For the Windows 11 taskbar, open the Glass page.' }
    return 'Everything is on and will start each time you sign in.'
}
Add-Button $homePage 'Apply Black Glass look' {
    if (-not (Confirm-Action 'Apply the black glass theme, wallpaper and icons now? Your taskbar will restart. You can undo this with Restore.')) { return 'Cancelled.' }
    Set-ThemeMode 0 0
    Set-MonoAccent
    Set-Reg $Personal 'ColorPrevalence' 1
    Set-Reg $Personal 'EnableTransparency' 1
    New-MonoWallpaper $false
    Convert-DesktopShortcuts | Out-Null
    Convert-SystemIcons | Out-Null
    Disable-Glass
    Restart-Explorer
    if (-not $IsWin11) { Start-Glass 3 'Black' 35 $true }
    if ($IsWin11) { return 'Black look applied. Open the Glass page to add the glass taskbar.' }
    return 'Black Glass look applied.'
}
Add-Button $homePage 'Restore my original settings' {
    if (-not (Test-Path -LiteralPath $BackupFile)) { return 'There is nothing to restore yet.' }
    if (-not (Confirm-Action 'Put back the settings you had before using MonoGlass?')) { return 'Cancelled.' }
    $message = Restore-Everything
    [void][System.Windows.MessageBox]::Show($window, "$message`n`nClose and reopen MonoGlass to refresh its switches. If you used a slideshow or Spotlight wallpaper, select it again in Settings.", 'MonoGlass')
    return $message
}
Add-Button $homePage 'Restart Explorer' { Restart-Explorer; 'Explorer restarted.' }

# ---------------- Theme
$themePage = Add-Page 'Theme'
Add-Title $themePage 'Theme and wallpaper'
$row = Add-Row $themePage
Add-Button $row 'Black' { Set-ThemeMode 0 0; 'Black theme applied.' }
Add-Button $row 'White' { Set-ThemeMode 1 1; 'White theme applied.' }
Add-Button $row 'Black taskbar, white apps' { Set-ThemeMode 1 0; 'Mixed theme applied.' }
Add-Button $themePage 'Use grey accent colour' { Set-MonoAccent; Restart-Explorer; 'Grey accent applied. Sign out and in if some colour remains.' }
Add-Setting $themePage 'theme' 'Transparency effects' $Personal 'EnableTransparency' @('Off', 'On') @(0, 1) 1
Add-Setting $themePage 'theme' 'Accent on Start and taskbar (black theme only)' $Personal 'ColorPrevalence' @('Off', 'On') @(0, 1) 0
Add-Setting $themePage 'theme' 'Accent on title bars and borders' 'Software\Microsoft\Windows\DWM' 'ColorPrevalence' @('Off', 'On') @(0, 1) 0
Add-Button $themePage 'Apply theme switches' { Apply-Settings 'theme' }
Add-Text $themePage 'Wallpaper' 16 'White'
$row = Add-Row $themePage
Add-Button $row 'Black glass' { New-MonoWallpaper $false; 'Black wallpaper applied.' }
Add-Button $row 'White glass' { New-MonoWallpaper $true; 'White wallpaper applied.' }
Add-Button $row 'My photo in black and white...' {
    $d = New-Object Microsoft.Win32.OpenFileDialog
    $d.Filter = 'Pictures|*.jpg;*.jpeg;*.png;*.bmp'
    if (-not $d.ShowDialog($window)) { return 'Cancelled.' }
    Set-GreyPicture $d.FileName
    'Photo applied in black and white.'
}
Add-Text $themePage 'Whole screen black and white (including websites and videos)' 16 'White'
Add-Button $themePage 'Set up the grayscale shortcut' {
    Set-Reg 'Software\Microsoft\ColorFiltering' 'FilterType' 0
    Set-Reg 'Software\Microsoft\ColorFiltering' 'HotkeyEnabled' 1
    Start-Process 'ms-settings:easeofaccess-colorfilter'
    'In the window that opened, check the keyboard shortcut is on. Then Win + Ctrl + C switches grayscale on and off.'
}

# ---------------- Taskbar
$bar = Add-Page 'Taskbar'
Add-Title $bar 'Taskbar'
if ($IsWin11) {
    Add-Setting $bar 'taskbar' 'Icon alignment' $Advanced 'TaskbarAl' @('Left', 'Centre') @(0, 1) 1
    Add-Setting $bar 'taskbar' 'Search' "$CV\Search" 'SearchboxTaskbarMode' @('Hidden', 'Icon', 'Search box', 'Icon and label') @(0, 1, 2, 3) 2
    Add-Setting $bar 'taskbar' 'Widgets button' $Advanced 'TaskbarDa' @('Hide', 'Show') @(0, 1) 1
} else {
    Add-Setting $bar 'taskbar' 'Search' "$CV\Search" 'SearchboxTaskbarMode' @('Hidden', 'Icon', 'Search box') @(0, 1, 2) 2
    Add-Setting $bar 'taskbar' 'Taskbar icon size' $Advanced 'TaskbarSmallIcons' @('Normal', 'Small') @(0, 1) 0
    Add-Setting $bar 'taskbar' 'Cortana button' $Advanced 'ShowCortanaButton' @('Hide', 'Show') @(0, 1) 1
}
Add-Setting $bar 'taskbar' 'Task View button' $Advanced 'ShowTaskViewButton' @('Hide', 'Show') @(0, 1) 1
Add-Setting $bar 'taskbar' 'Combine app buttons (needs an up-to-date Windows)' $Advanced 'TaskbarGlomLevel' @('Always', 'When full', 'Never') @(0, 1, 2) 0
Add-Setting $bar 'taskbar' 'Seconds on the clock (needs an up-to-date Windows)' $Advanced 'ShowSecondsInSystemClock' @('Off', 'On') @(0, 1) 0
$script:hideInitial = [int][MG]::GetAutoHide()
$script:hideButtons = Add-Choice $bar 'Auto-hide the taskbar' @('Off', 'On') $script:hideInitial
Add-Button $bar 'Apply taskbar changes' {
    $now = Get-Choice $script:hideButtons
    if ($now -ne $script:hideInitial) {
        if ($null -eq $Backup.AutoHide) { $Backup.AutoHide = [bool]$script:hideInitial; Save-Backup }
        [MG]::SetAutoHide([bool]$now)
        $script:hideInitial = $now
    }
    Apply-Settings 'taskbar'
}

# ---------------- Icons
$icons = Add-Page 'Icons'
Add-Title $icons 'Desktop icons'
Add-Text $icons 'Converts the icons you already have to black and white. Shortcuts on the shared Public desktop, Store app tiles, pinned taskbar icons and normal files are left unchanged.'
Add-Button $icons 'Make desktop shortcuts black and white' { Convert-DesktopShortcuts }
Add-Button $icons 'Make This PC, Recycle Bin and others black and white' { Convert-SystemIcons }
$store = "$CV\Explorer\HideDesktopIcons\NewStartPanel"
foreach ($item in $SystemIcons) {
    $def = 1; if ($item.Label -eq 'Recycle Bin') { $def = 0 }
    Add-Setting $icons 'icons' "$($item.Label) on desktop" $store $item.Id @('Show', 'Hide') @(0, 1) $def
}
Add-Setting $icons 'icons' 'All desktop icons' $Advanced 'HideIcons' @('Show', 'Hide') @(0, 1) 0
Add-Button $icons 'Apply visibility (restarts Explorer)' { $r = Apply-Settings 'icons'; Restart-Explorer; $r }
Add-Text $icons 'Icon size (restarts Explorer)' 13 'White'
$row = Add-Row $icons
function Set-IconSize([int]$size) {
    Set-Reg 'Software\Microsoft\Windows\Shell\Bags\1\Desktop' 'IconSize' $size
    Restart-Explorer
}
Add-Button $row 'Small' { Set-IconSize 32; 'Small icons.' }
Add-Button $row 'Medium' { Set-IconSize 48; 'Medium icons.' }
Add-Button $row 'Large' { Set-IconSize 96; 'Large icons.' }

Add-Text $icons 'Icon designer' 18 'White'
$script:tileShape = Add-Choice $icons 'Shape' @('iPhone rounded', 'Circle', 'Soft square') 0
$script:tileStyle = Add-Choice $icons 'Finish' @('Black glass', 'White glass', 'Clear glass') 0
$preview = New-Object System.Windows.Controls.Image
$preview.Width = 96; $preview.Height = 96; $preview.HorizontalAlignment = 'Left'; $preview.Margin = '0,0,0,10'
[void]$icons.Children.Add($preview)
function Get-TileOptions {
    return @(@('iPhone rounded', 'Circle', 'Soft square')[(Get-Choice $script:tileShape)],
             @('Black glass', 'White glass', 'Clear glass')[(Get-Choice $script:tileStyle)])
}
$row = Add-Row $icons
Add-Button $row 'Preview' {
    $o = Get-TileOptions
    $symbol = [System.Drawing.SystemIcons]::Application.ToBitmap()
    $tile = New-TileBitmap $symbol $o[0] $o[1]
    $file = Join-Path $IconDir ('preview-{0}.png' -f [guid]::NewGuid().ToString('N'))
    $tile.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $tile.Dispose(); $symbol.Dispose()
    $image = New-Object System.Windows.Media.Imaging.BitmapImage
    $image.BeginInit(); $image.CacheOption = 'OnLoad'; $image.UriSource = New-Object System.Uri($file); $image.EndInit()
    $preview.Source = $image
    Remove-Item -LiteralPath $file
    'Preview shown.'
}
Add-Button $row 'Apply to all desktop shortcuts' {
    $o = Get-TileOptions
    $done = 0; $skipped = 0
    foreach ($lnk in Get-ChildItem -LiteralPath ([Environment]::GetFolderPath('Desktop')) -Filter *.lnk -File) {
        try { if (Set-ShortcutTile $lnk.FullName $o[0] $o[1] '') { $done++ } else { $skipped++ } } catch { $skipped++ }
    }
    Update-Shell
    "$done icon(s) redesigned. $skipped skipped."
}
Add-Button $row 'My own picture for one shortcut...' {
    $first = New-Object Microsoft.Win32.OpenFileDialog
    $first.Title = 'Step 1: choose a desktop shortcut'; $first.Filter = 'Shortcuts|*.lnk'
    $first.DereferenceLinks = $false; $first.InitialDirectory = [Environment]::GetFolderPath('Desktop')
    if (-not $first.ShowDialog($window)) { return 'Cancelled.' }
    $second = New-Object Microsoft.Win32.OpenFileDialog
    $second.Title = 'Step 2: choose a picture (a square PNG works best)'; $second.Filter = 'Pictures|*.png;*.jpg;*.jpeg;*.bmp'
    if (-not $second.ShowDialog($window)) { return 'Cancelled.' }
    $o = Get-TileOptions
    [void](Set-ShortcutTile $first.FileName $o[0] $o[1] $second.FileName)
    Update-Shell
    'Your custom icon is applied.'
}

# ---------------- Layout
$layout = Add-Page 'Layout'
Add-Title $layout 'System layout'
Add-Setting $layout 'layout' 'File name extensions' $Advanced 'HideFileExt' @('Show', 'Hide') @(0, 1) 1
Add-Setting $layout 'layout' 'Hidden files' $Advanced 'Hidden' @('Show', 'Hide') @(1, 2) 2
Add-Setting $layout 'layout' 'File Explorer opens to' $Advanced 'LaunchTo' @('This PC', 'Home / Quick access') @(1, 2) 2
if ($IsWin11) {
    Add-Setting $layout 'layout' 'Start menu layout' $Advanced 'Start_Layout' @('Default', 'More pins', 'More recommendations') @(0, 1, 2) 0
    $hasClassic = $null -ne [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$Classic\InprocServer32")
    $script:menuInitial = [int]$hasClassic
    $script:menuButtons = Add-Choice $layout 'Right-click menu' @('Windows 11', 'Classic') $script:menuInitial
}
Add-Button $layout 'Apply layout (restarts Explorer)' {
    if ($IsWin11) {
        $now = Get-Choice $script:menuButtons
        if ($now -ne $script:menuInitial) {
            if ($null -eq $Backup.ClassicMenuExisted) { $Backup.ClassicMenuExisted = [bool]$script:menuInitial; Save-Backup }
            if ($now -eq 1) { Write-Reg "$Classic\InprocServer32" '' '' 'String' }
            else { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($Classic, $false) }
            $script:menuInitial = $now
        }
    }
    $r = Apply-Settings 'layout'
    Restart-Explorer
    $r
}

# ---------------- Glass
$glass = Add-Page 'Glass'
Add-Title $glass 'Glass taskbar'
if (-not $IsWin11) {
    $script:glassStyle = Add-Choice $glass 'Style' @('Frosted blur', 'Acrylic', 'Clear') 0
    $script:glassTint = Add-Choice $glass 'Tint' @('Black', 'White') 0
    $script:glassOpacity = Add-Choice $glass 'Tint strength' @('10%', '35%', '60%') 1
    $script:glassLogin = Add-Choice $glass 'Start with Windows' @('No', 'Yes') 1
    Add-Button $glass 'Turn glass on' {
        $state = @(3, 4, 2)[(Get-Choice $script:glassStyle)]
        $tint = @('Black', 'White')[(Get-Choice $script:glassTint)]
        $opacity = @(10, 35, 60)[(Get-Choice $script:glassOpacity)]
        Stop-Glass
        Start-Glass $state $tint $opacity ((Get-Choice $script:glassLogin) -eq 1)
        'Glass taskbar is on. It keeps running after you close this window.'
    }
    Add-Button $glass 'iPhone glass preset' {
        Stop-Glass
        Start-Glass 4 'White' 10 ((Get-Choice $script:glassLogin) -eq 1)
        'Light frosted glass is on. If dragging windows feels slow, use Frosted blur instead.'
    }
    Add-Button $glass 'Turn glass off' { Disable-Glass; Restart-Explorer; 'Glass taskbar is off.' }
} else {
    Add-Text $glass 'Windows 11 has a newer taskbar that needs a dedicated free tool. Choose ONE of these two. Running both can conflict.'
    function Install-Tool([string]$id, [string]$url) {
        if (Get-Command winget.exe -ErrorAction SilentlyContinue) {
            Start-Process cmd.exe -ArgumentList "/k winget install --id $id --exact"
            return 'Follow the installer in the black window.'
        }
        Start-Process $url
        return 'winget was not found, so the download page was opened.'
    }
    Add-Text $glass 'Option A (closest to iPhone Liquid Glass): Windhawk' 16 'White'
    Add-Text $glass '1. Install Windhawk.  2. In Windhawk, install "Windows 11 Taskbar Styler".  3. Open its Settings tab, choose the theme "OS26 Liquid Glass", then Save.  Optional: "Windows 11 Start Menu Styler" has a "LiquidGlass" theme.'
    Add-Button $glass 'Install Windhawk' { Install-Tool 'RamenSoftware.Windhawk' 'https://windhawk.net' }
    Add-Text $glass 'Option B (simplest): TranslucentTB' 16 'White'
    Add-Text $glass 'Install it, open it, then use its tray icon > Desktop > Acrylic or Clear.'
    Add-Button $glass 'Install TranslucentTB' { Install-Tool 'CharlesMilette.TranslucentTB' 'ms-windows-store://search/?query=TranslucentTB' }
}

# ---------------- Island, welcome and Orbit
$isle = Add-Page 'Island'
Add-Title $isle 'Island, welcome and Wesh Start'
Add-Text $isle 'Your name'
$nameBox = New-Object System.Windows.Controls.TextBox
$nameBox.Text = 'Wesh'; $nameBox.MaxLength = 24; $nameBox.Width = 260; $nameBox.HorizontalAlignment = 'Left'
$nameBox.Background = '#22FFFFFF'; $nameBox.Foreground = 'White'; $nameBox.CaretBrush = 'White'
$nameBox.BorderBrush = '#66FFFFFF'; $nameBox.Padding = '10,7'; $nameBox.Margin = '0,0,0,12'
$shellJson = Join-Path $AppDir 'shell.json'
if (Test-Path -LiteralPath $shellJson) { $nameBox.Text = [string](Get-Content -LiteralPath $shellJson -Raw -Encoding UTF8 | ConvertFrom-Json).Name }
[void]$isle.Children.Add($nameBox)
function Add-Toggle($panel, [string]$text) {
    $c = New-Object System.Windows.Controls.CheckBox
    $c.Content = $text; $c.IsChecked = $true
    [void]$panel.Children.Add($c)
    return $c
}
$optIsland = Add-Toggle $isle 'Dynamic island at the top of the screen'
$optWelcome = Add-Toggle $isle 'Animated clock and welcome (sign-in, unlock, 2 minutes idle)'
$optAnimate = Add-Toggle $isle 'Automatic page animations when apps open and close'
$optStart = Add-Toggle $isle 'Windows key and Start button open Wesh Start'
$optDock = Add-Toggle $isle 'Glass dock on the right edge'
$optLogin = Add-Toggle $isle 'Start with Windows'
Add-Button $isle 'Start / update' {
    $name = $nameBox.Text.Trim(); if (-not $name) { $name = 'Wesh' }
    Start-Shell $name ([bool]$optIsland.IsChecked) ([bool]$optWelcome.IsChecked) ([bool]$optLogin.IsChecked) ([bool]$optAnimate.IsChecked) ([bool]$optStart.IsChecked) ([bool]$optDock.IsChecked)
    'Starting. Allow a few seconds.'
}
Add-Button $isle 'Stop' { Disable-Shell; 'Island, welcome and shortcuts are off.' }
Add-Text $isle 'Hover over the island to open it: music controls, timers, battery, memory and lock.'
Add-Text $isle 'Ctrl + Alt + Space  =  Wesh Start, your new screen (no tiles, no Recently added)'
Add-Text $isle 'Page animations play by themselves: a glass page unfolds when an app opens, and the app flips away when it closes.'
Add-Text $isle 'Lock screen' 18 'White'
$script:lockStyle = Add-Choice $isle 'Lock screen design' @('Neon', 'Sunset', 'Black and white') 0
Add-Button $isle 'Put "Welcome, (your name)" on my lock screen' {
    $name = $nameBox.Text.Trim(); if (-not $name) { $name = 'Wesh' }
    if (-not (Confirm-Action 'Replace your lock screen picture? If you use Spotlight or a slideshow, you will need to select it again in Settings to get it back.')) { return 'Cancelled.' }
    New-LockScreen $name (@('Neon', 'Sunset', 'Black and white')[(Get-Choice $script:lockStyle)])
    'Lock screen set. Press Win + L to see it.'
}
Add-Text $isle 'Windows Start menu' 18 'White'
Add-Text $isle 'With the Wesh Start switch on, the old Start menu is replaced; press Stop to get it back. To remove its Recently added list too, use the button below.'
Add-Button $isle 'Open Start settings' { Start-Process 'ms-settings:personalization-start'; 'Settings opened.' }

# ---------------- Apps (launcher)
$apps = Add-Page 'Apps'
Add-Title $apps 'App launcher'
Add-Text $apps 'Type to search, then press Enter or double-click.'
$search = New-Object System.Windows.Controls.TextBox
$search.Background = '#22FFFFFF'; $search.Foreground = 'White'; $search.CaretBrush = 'White'
$search.BorderBrush = '#66FFFFFF'; $search.Padding = '10,7'; $search.Margin = '0,0,0,10'
[void]$apps.Children.Add($search)
$list = New-Object System.Windows.Controls.ListBox
$list.Height = 300; $list.Background = '#CC000000'; $list.Foreground = 'White'; $list.BorderBrush = '#44FFFFFF'
$list.DisplayMemberPath = 'Name'
[void]$apps.Children.Add($list)
$folders = [Environment]::GetFolderPath('StartMenu'), [Environment]::GetFolderPath('CommonStartMenu')
$script:allApps = @(Get-ChildItem -Path $folders -Recurse -Filter *.lnk -File -ErrorAction SilentlyContinue |
    Where-Object { $_.BaseName -notmatch 'uninstall' } |
    ForEach-Object { New-Object PSObject -Property @{ Name = $_.BaseName; Path = $_.FullName } } |
    Sort-Object Name -Unique)
function Update-AppList {
    $list.Items.Clear()
    $text = $search.Text.Trim()
    foreach ($a in $script:allApps) {
        if (-not $text -or $a.Name.IndexOf($text, [StringComparison]::CurrentCultureIgnoreCase) -ge 0) { [void]$list.Items.Add($a) }
    }
    if ($list.Items.Count) { $list.SelectedIndex = 0 }
}
function Open-SelectedApp {
    if ($null -eq $list.SelectedItem) { return }
    try { Start-Process -FilePath "explorer.exe" -ArgumentList "`"$($list.SelectedItem.Path)`""; Show-Status "Opening $($list.SelectedItem.Name)..." }
    catch { Show-Status "Could not open: $($_.Exception.Message)" }
}
$search.Add_TextChanged({ Update-AppList })
$search.Add_KeyDown({
    if ($_.Key -eq 'Return') { Open-SelectedApp }
    elseif ($_.Key -eq 'Down') { [void]$list.Focus() }
})
$list.Add_KeyDown({ if ($_.Key -eq 'Return') { Open-SelectedApp } })
$list.Add_MouseDoubleClick({ Open-SelectedApp })
Update-AppList

# ---------------- window behaviour and frosted background
$ui.TitleBar.Add_MouseLeftButtonDown({ $window.DragMove() })
$ui.MinButton.Add_Click({ $window.WindowState = 'Minimized' })
$ui.CloseButton.Add_Click({ $window.Close() })
$window.Add_SourceInitialized({
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($window)
        $hwnd = $helper.Handle
        $scale = [System.Windows.PresentationSource]::FromVisual($window).CompositionTarget.TransformToDevice.M11
        $w = [int]($window.Width * $scale) + 1; $h = [int]($window.Height * $scale) + 1
        $d = [int](36 * $scale)
        [void][MG]::SetWindowRgn($hwnd, [MG]::CreateRoundRectRgn(0, 0, $w, $h, $d, $d), $true)
        # Acrylic on Windows 11; plain blur on Windows 10 so dragging stays smooth.
        $state = 3; if ($IsWin11) { $state = 4 }
        [MG]::Accent($hwnd, $state, [uint32]855638016)
    } catch { }
})
$window.Dispatcher.Add_UnhandledException({
    $_.Handled = $true
    Show-Status "Error: $($_.Exception.Message)"
})
$ui.Nav.Children[0].IsChecked = $true
[void]$window.ShowDialog()
