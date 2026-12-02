param([Parameter(Mandatory = $true)][string]$Dir, [string]$Repo = (Get-Location).Path, [string]$Phases = 'connected,clicked')
# Types for integration_test/screen_keys_run_test.dart on Windows, as a person
# at the keyboard would: SendInput with the keys' hardware scan codes, so the
# app gets the key events a real keyboard gives it. Phase "connected": keys
# with no click; phase "clicked": a click in the middle of the window, then
# the same keys; phase "system": the same keys while the test has the system
# keys taken (the keyboard hook installed). -Phases lists them as the test's
# ZS_KEYS_PHASES does. After each phase it prints what the server's terminal got
# (tool/vnc_keys_lab.sh typed).
#
# It types only into the test's own window (the app built from $Repo): every
# key and the click first check that window is in front, and nothing is typed
# otherwise. Start it before the test, in another PowerShell:
#
#   powershell -File tool/vnc_keys_typist.ps1 -Dir <the test's ZS_KEYS_DIR>
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class ZsTypist {
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Explicit)] public struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public INPUTUNION u; }
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  public static IntPtr Target = IntPtr.Zero;
  static void Check() {
    if (Target == IntPtr.Zero || GetForegroundWindow() != Target) throw new Exception("the test window is not in front: nothing typed");
  }
  public static bool Raise(IntPtr h) {
    Target = h;
    ShowWindow(h, 9);
    uint fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero);
    uint me = GetCurrentThreadId();
    AttachThreadInput(fg, me, true);
    BringWindowToTop(h);
    SetForegroundWindow(h);
    AttachThreadInput(fg, me, false);
    System.Threading.Thread.Sleep(500);
    return GetForegroundWindow() == h;
  }
  public static void Key(ushort scan, bool down) {
    Check();
    var i = new INPUT[1];
    i[0].type = 1;
    i[0].u.ki.wScan = scan;
    i[0].u.ki.dwFlags = 0x0008u | (down ? 0u : 0x0002u);
    SendInput(1, i, Marshal.SizeOf(typeof(INPUT)));
    System.Threading.Thread.Sleep(40);
  }
  public static void Tap(ushort scan) { Key(scan, true); Key(scan, false); }
  public static void ClickMiddle() {
    Check();
    RECT r;
    GetWindowRect(Target, out r);
    SetCursorPos((r.Left + r.Right) / 2, (r.Top + r.Bottom) / 2);
    System.Threading.Thread.Sleep(200);
    var i = new INPUT[2];
    i[0].type = 0; i[0].u.mi.dwFlags = 0x0002;
    i[1].type = 0; i[1].u.mi.dwFlags = 0x0004;
    SendInput(2, i, Marshal.SizeOf(typeof(INPUT)));
    System.Threading.Thread.Sleep(500);
  }
}
"@

$lab = (Join-Path $Repo 'tool\vnc_keys_lab.sh')
$labWsl = (wsl -e wslpath -a ($lab -replace '\\', '/'))

function Wait-For($name) {
  while (-not (Test-Path (Join-Path $Dir $name))) { Start-Sleep -Milliseconds 100 }
}

function Find-Window {
  $build = Join-Path $Repo 'build\windows'
  $p = Get-Process -Name zestssh -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowHandle -ne 0 -and $_.Path -like "$build\*" } | Select-Object -First 1
  if ($null -eq $p) { throw "no window of the app built in $build" }
  return $p.MainWindowHandle
}

# h, i, Shift+a, Shift+1, 7, Space, BackSpace, Enter: 68 69 41 21 37 20 7f 0d on the server.
function Send-Keys {
  [ZsTypist]::Tap(0x23); [ZsTypist]::Tap(0x17)
  [ZsTypist]::Key(0x2A, $true); [ZsTypist]::Tap(0x1E); [ZsTypist]::Tap(0x02); [ZsTypist]::Key(0x2A, $false)
  [ZsTypist]::Tap(0x08); [ZsTypist]::Tap(0x39); [ZsTypist]::Tap(0x0E); [ZsTypist]::Tap(0x1C)
}

foreach ($phase in $Phases.Split(',')) {
  Wait-For "ready-$phase"
  $front = [ZsTypist]::Raise((Find-Window))
  Write-Host "$phase, window in front: $front"
  try {
    if ($phase -like '*clicked*') { [ZsTypist]::ClickMiddle() }
    Send-Keys
  } catch {
    Write-Host "$phase, stopped: $($_.Exception.InnerException.Message)"
  }
  Start-Sleep -Milliseconds 800
  Write-Host "$phase, the server got: $(wsl -d Ubuntu -u root -e bash $labWsl typed)"
  wsl -d Ubuntu -u root -e bash $labWsl clear
  New-Item -ItemType File (Join-Path $Dir "typed-$phase") | Out-Null
}
