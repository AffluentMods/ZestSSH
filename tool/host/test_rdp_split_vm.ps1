<#
  Version B's split on the test VM, without RDP (zestssh-host-rdp probe): the service side as SYSTEM starts the
  helper in the session at the console, as the person there; what the helper sends is counted, and the pointer
  it is told to move is read back from inside that session.

  Nobody is signed in at the VM's console, and nothing is typed there: the test account's own disconnected
  session is attached to the console for the run (tscon, as SYSTEM) and disconnected again after it. The VM's
  test account password file is read into a credential and never printed. Nothing of the screen is kept: only
  counts and sizes.

  What it holds: the helper is the person's own process in their session while the service side is SYSTEM in
  session 0; both pipes are taken from the helper; a real desktop is in the first picture; and the pointer
  goes where the service says even with an elevated window in front (Server Manager, on Windows Server),
  which needs the helper's UI access (without it Windows takes the input and drops it: that check failed
  until the helper had it).

  Then the service itself (zestssh-host-rdp service), under its TLS, and a real client against it in the VM
  (IronRDP's own, examples/probe_client.rs): the service listens on 127.0.0.1 alone and says its
  certificate's fingerprint and its one-time secret (which never leaves the VM and is never shown: only its
  length is); a client holding another fingerprint is refused at TLS; one holding the right fingerprint
  without the secret is sent nothing; one with both is sent the screen, and its pointer move arrives in
  the session; and the secret, used, opens nothing a second time. The service goes on through each refusal.

  Build first: cargo build --release --bins --examples in host/rdp. The account must have a session on the
  VM (signed in once, left disconnected).
  .\test_rdp_split_vm.ps1 -VmName <VM> -Account <test account> -PasswordFile <its password file>
#>
param(
  [Parameter(Mandatory)] [string]$VmName,
  [Parameter(Mandatory)] [string]$Account,
  [Parameter(Mandatory)] [string]$PasswordFile,
  [string]$Exe = (Join-Path $PSScriptRoot '..\..\host\rdp\target\release\zestssh-host-rdp.exe'),
  [string]$Client = (Join-Path $PSScriptRoot '..\..\host\rdp\target\release\examples\probe_client.exe'),
  # The account's session is left on the console, signed in and unlocked, after the run (where someone has
  # just signed in there for it), not disconnected again.
  [switch]$KeepSession
)
$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
  $results.Add([pscustomobject]@{ Check = $Name; Ok = $Ok })
  Write-Host ('{0}  {1}  {2}' -f ($(if ($Ok) { 'PASS' } else { 'FAIL' })), $Name, $Detail)
}
$secure = ConvertTo-SecureString ((Get-Content $PasswordFile -Raw).Trim()) -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential(".\$Account", $secure)
$session = New-PSSession -VMName $VmName -Credential $cred
try {
  $dir = Invoke-Command -Session $session { $d = Join-Path $env:ProgramData 'zs-rdp-split-test'; New-Item -ItemType Directory $d -Force | Out-Null; $d }
  Copy-Item -ToSession $session -Path (Resolve-Path $Exe).Path -Destination (Join-Path $dir 'zestssh-host-rdp.exe')
  Copy-Item -ToSession $session -Path (Resolve-Path $Client).Path -Destination (Join-Path $dir 'probe_client.exe')

  $run = Invoke-Command -Session $session -ArgumentList $dir, $Account, ([bool]$KeepSession) {
    param($dir, $account, $keep)
    $ErrorActionPreference = 'Stop'
    $exe = Join-Path $dir 'zestssh-host-rdp.exe'
    $out = [ordered]@{}
    function Sessions { (& query.exe session 2>&1 | Out-String) }
    # A task run once as SYSTEM, waited for (at most [seconds]).
    function Run-AsSystem([string]$name, [string]$execute, [string]$arguments, [int]$seconds) {
      $a = New-ScheduledTaskAction -Execute $execute -Argument $arguments
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName $name -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName $name
      $end = (Get-Date).AddSeconds($seconds)
      do { Start-Sleep -Milliseconds 300 } while ((Get-ScheduledTask -TaskName $name).State -eq 'Running' -and (Get-Date) -lt $end)
      $still = (Get-ScheduledTask -TaskName $name).State -eq 'Running'
      if ($still) { Stop-ScheduledTask -TaskName $name }
      Unregister-ScheduledTask -TaskName $name -Confirm:$false
      return -not $still
    }
    # A script run once in the account's own session, on its desktop (no password: only while it is signed in).
    function Run-InSession([string]$name, [string]$script, [int]$seconds, [switch]$Elevated) {
      $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
      $p = if ($Elevated) { New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest } else { New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive }
      Register-ScheduledTask -TaskName $name -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName $name
      $end = (Get-Date).AddSeconds($seconds)
      do { Start-Sleep -Milliseconds 300 } while ((Get-ScheduledTask -TaskName $name).State -eq 'Running' -and (Get-Date) -lt $end)
      Unregister-ScheduledTask -TaskName $name -Confirm:$false
    }
    $mine = (& query.exe user 2>&1 | Where-Object { $_ -match "^[ >]$account\s" }) -split '\s+' | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1
    $out.before = Sessions
    $out.sessionId = $mine
    if (-not $mine) { $out.error = "the account $account has no session to attach"; return [pscustomobject]$out }
    $helperLog = Join-Path $env:LOCALAPPDATA 'Temp\zestssh-host-rdp-helper.log'
    Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Temp') -Filter 'zestssh-host-rdp-helper.log' -Recurse -Depth 1 -ErrorAction SilentlyContinue | Remove-Item -Force
    $cursorScript = Join-Path $dir 'cursor.ps1'
    Set-Content -Path $cursorScript -Encoding ASCII -Value @"
Add-Type -AssemblyName System.Windows.Forms
`$p = [System.Windows.Forms.Cursor]::Position
`$s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
"`$(`$p.X),`$(`$p.Y) on `$(`$s.Width)x`$(`$s.Height)" | Set-Content -Path (Join-Path '$dir' 'cursor.txt') -Encoding ASCII
"@
    # What a program in the session can do to the attended question's box: it looks for the box by its
    # title, says with what integrity it runs itself, and tries to say Yes to it three ways (the message a
    # click on Yes makes, a click on the Yes button, the key Y). Written to box.txt.
    $boxScript = Join-Path $dir 'box.ps1'
    Set-Content -Path $boxScript -Encoding ASCII -Value (@'
Add-Type -Namespace ZsTest -Name Box -MemberDefinition @"
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindWindowW(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindWindowExW(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll", SetLastError = true)] public static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll", SetLastError = true)] public static extern bool SetForegroundWindow(IntPtr hwnd);
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
"@
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$box = [IntPtr]::Zero
for ($i = 0; $i -lt 40 -and $box -eq [IntPtr]::Zero; $i++) { $box = [ZsTest.Box]::FindWindowW('#32770', 'ZestSSH Host'); if ($box -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 } }
$said = "found=$($box -ne [IntPtr]::Zero); me=$label"
if ($box -ne [IntPtr]::Zero) {
  $ok = [ZsTest.Box]::PostMessageW($box, 0x0111, [IntPtr]6, [IntPtr]::Zero); $e1 = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
  $yes = [ZsTest.Box]::FindWindowExW($box, [IntPtr]::Zero, 'Button', '&Yes')
  $ok2 = $false; $e2 = 0
  if ($yes -ne [IntPtr]::Zero) { $ok2 = [ZsTest.Box]::PostMessageW($yes, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero); $e2 = [Runtime.InteropServices.Marshal]::GetLastWin32Error() }
  [void][ZsTest.Box]::SetForegroundWindow($box)
  [ZsTest.Box]::keybd_event(0x59, 0, 0, [UIntPtr]::Zero); [ZsTest.Box]::keybd_event(0x59, 0, 2, [UIntPtr]::Zero)
  $said += "; yes message posted=$ok (error $e1); yes button found=$($yes -ne [IntPtr]::Zero), click posted=$ok2 (error $e2); key Y sent"
}
$said | Set-Content -Path (Join-Path 'DIR' 'box.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # What an elevated program in the session can do to the question's box with the keyboard alone (Windows
    # lets an elevated program's keys reach it): the key Y, Tab then Enter (Yes, had the focus moved), and
    # Space. None may say Yes: Yes takes a click. Written to keys.txt.
    $keysScript = Join-Path $dir 'keys.ps1'
    Set-Content -Path $keysScript -Encoding ASCII -Value (@'
Add-Type -Namespace ZsTest -Name Keys -MemberDefinition @"
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindWindowW(string cls, string title);
[DllImport("user32.dll", SetLastError = true)] public static extern bool SetForegroundWindow(IntPtr hwnd);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
"@
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$box = [IntPtr]::Zero
for ($i = 0; $i -lt 40 -and $box -eq [IntPtr]::Zero; $i++) { $box = [ZsTest.Keys]::FindWindowW('#32770', 'ZestSSH Host'); if ($box -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 } }
$said = "found=$($box -ne [IntPtr]::Zero); me=$label"
if ($box -ne [IntPtr]::Zero) {
  # (Past the box's first moment, when no click counts either.)
  Start-Sleep -Seconds 2
  [void][ZsTest.Keys]::SetForegroundWindow($box)
  $said += "; in front=$([ZsTest.Keys]::GetForegroundWindow() -eq $box)"
  foreach ($vk in 0x59, 0x09, 0x0D, 0x20, 0x59) {
    [ZsTest.Keys]::keybd_event([byte]$vk, 0, 0, [UIntPtr]::Zero); [ZsTest.Keys]::keybd_event([byte]$vk, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 300
  }
  $said += "; keys Y, Tab, Enter, Space, Y sent; the box still there=$([ZsTest.Keys]::FindWindowW('#32770', 'ZestSSH Host') -eq $box)"
}
$said | Set-Content -Path (Join-Path 'DIR' 'keys.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # A program of the person's own (not elevated, as any standard account's would be): it connects to the
    # service's port and says nothing, and writes how soon the service closed the connection (hold.txt).
    $holdScript = Join-Path $dir 'hold.ps1'
    Set-Content -Path $holdScript -Encoding ASCII -Value (@'
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$c = New-Object Net.Sockets.TcpClient
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
  $c.Connect('127.0.0.1', 3391)
  $closed = $false
  try { $closed = ($c.Client.Poll(10000000, [Net.Sockets.SelectMode]::SelectRead) -and $c.Client.Available -eq 0) } catch { $closed = $true }
  $said = "connected; closed by the service=$closed after $($watch.ElapsedMilliseconds) ms; me=$label"
} catch { $said = "not connected: $($_.Exception.Message); me=$label" }
$c.Close()
$said | Set-Content -Path (Join-Path 'DIR' 'hold.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # What a program in the session can do to the mark shown while a viewer is there: it looks for the mark
    # by its words, says with what integrity it runs itself, clicks it (the messages a click makes) and,
    # where it is not elevated, tries to hide it. Written to mark.txt.
    $markScript = Join-Path $dir 'mark.ps1'
    Set-Content -Path $markScript -Encoding ASCII -Value (@'
Add-Type -Namespace ZsTest -Name Mark -MemberDefinition @"
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindWindowW(string cls, string title);
[DllImport("user32.dll", SetLastError = true)] public static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int how);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
"@
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$mark = [IntPtr]::Zero
for ($i = 0; $i -lt 12 -and $mark -eq [IntPtr]::Zero; $i++) { $mark = [ZsTest.Mark]::FindWindowW('Button', 'ZestSSH Host: this screen is being viewed and controlled through SSH. Click here to stop.'); if ($mark -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 } }
$said = "found=$($mark -ne [IntPtr]::Zero); me=$label"
if ($mark -ne [IntPtr]::Zero) {
  $place = [IntPtr](10 -bor (10 -shl 16))
  $down = [ZsTest.Mark]::PostMessageW($mark, 0x0201, [IntPtr]1, $place); $e1 = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
  $up = [ZsTest.Mark]::PostMessageW($mark, 0x0202, [IntPtr]::Zero, $place); $e2 = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
  $said += "; click posted=$($down -and $up) (errors $e1, $e2)"
  if ($label -match 'Medium') { [void][ZsTest.Mark]::ShowWindow($mark, 0); Start-Sleep -Milliseconds 300; $said += "; after hiding it, visible=$([ZsTest.Mark]::IsWindowVisible($mark))" }
}
$said | Set-Content -Path (Join-Path 'DIR' 'mark.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # Whether a program in the session can cover the question's box or the mark: it puts a window of its own
    # over the whole screen, always on top, keeps raising it for a second and a half, and says which window
    # is then at the middle of the box (or the mark). Written to cover.txt.
    $coverScript = Join-Path $dir 'cover.ps1'
    Set-Content -Path $coverScript -Encoding ASCII -Value (@'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -Namespace ZsTest -Name Cover -MemberDefinition @"
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowW(string cls, string title);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
"@
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$what = 'mark'
$target = [ZsTest.Cover]::FindWindowW('Button', 'ZestSSH Host: this screen is being viewed and controlled through SSH. Click here to stop.')
if ($target -eq [IntPtr]::Zero) { $what = 'box'; $target = [ZsTest.Cover]::FindWindowW('#32770', 'ZestSSH Host') }
$said = "what=$what; found=$($target -ne [IntPtr]::Zero); me=$label"
if ($target -ne [IntPtr]::Zero) {
  $r = New-Object 'ZsTest.Cover+RECT'
  [void][ZsTest.Cover]::GetWindowRect($target, [ref]$r)
  $p = New-Object 'ZsTest.Cover+POINT'
  $p.X = [int](($r.L + $r.R) / 2); $p.Y = [int](($r.T + $r.B) / 2)
  $before = [ZsTest.Cover]::GetAncestor([ZsTest.Cover]::WindowFromPoint($p), 2)
  $f = New-Object Windows.Forms.Form
  $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.ShowInTaskbar = $false
  $f.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  $f.TopMost = $true
  $f.Show()
  for ($i = 0; $i -lt 15; $i++) { $f.TopMost = $true; $f.BringToFront(); [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
  $during = [ZsTest.Cover]::GetAncestor([ZsTest.Cover]::WindowFromPoint($p), 2)
  $cover = $f.Handle
  $f.Close()
  $said += "; on top before=$($before -eq $target); with the cover up: on top=$($during -eq $target), the cover on top=$($during -eq $cover)"
}
$said | Set-Content -Path (Join-Path 'DIR' 'cover.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # Whether a program in the session can open the helper's process, and for what: with each right it asks
    # for, whether Windows gave a handle. Written to open.txt. (Nothing is done with a handle but close it.)
    $openScript = Join-Path $dir 'open.ps1'
    Set-Content -Path $openScript -Encoding ASCII -Value (@'
Add-Type -Namespace ZsTest -Name Proc -MemberDefinition @"
[DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
"@
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$helper = Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Select-Object -First 1
$said = "helper found=$([bool]$helper); me=$label"
if ($helper) {
  $rights = [ordered]@{ 'end it' = 0x0001; 'start a thread in it' = 0x0002; 'change its memory' = 0x0008; 'read its memory' = 0x0010; 'write its memory' = 0x0020; 'copy its handles' = 0x0040; 'set its information' = 0x0200; 'suspend it' = 0x0800; 'ask about it' = 0x1000 }
  foreach ($name in $rights.Keys) {
    $h = [ZsTest.Proc]::OpenProcess([uint32]$rights[$name], $false, $helper.Id); $e = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
    if ($h -ne [IntPtr]::Zero) { [void][ZsTest.Proc]::CloseHandle($h); $said += "; $name=given" } else { $said += "; $name=refused ($e)" }
  }
}
$said | Set-Content -Path (Join-Path 'DIR' 'open.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # A switch to another desktop and back, as a UAC prompt or the lock screen makes one: Windows takes the
    # screen away from every program on the person's desktop while it lasts. A program in the session makes
    # a desktop of its own, shows it for 4 seconds, and goes back. Written to switch.txt.
    $switchScript = Join-Path $dir 'switch.ps1'
    Set-Content -Path $switchScript -Encoding ASCII -Value (@'
Add-Type -Namespace ZsTest -Name Desk -MemberDefinition @"
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr devmode, int flags, uint access, IntPtr sa);
[DllImport("user32.dll", SetLastError = true)] public static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
[DllImport("user32.dll", SetLastError = true)] public static extern bool SwitchDesktop(IntPtr desktop);
[DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr desktop);
"@
$mine = [ZsTest.Desk]::OpenInputDesktop(0, $false, 0x0100)
$other = [ZsTest.Desk]::CreateDesktopW('zs-rdp-split-test', [IntPtr]::Zero, [IntPtr]::Zero, 0, 0x10000000, [IntPtr]::Zero)
$away = $false; $back = $false
try {
  if ($mine -ne [IntPtr]::Zero -and $other -ne [IntPtr]::Zero) { $away = [ZsTest.Desk]::SwitchDesktop($other); Start-Sleep -Seconds 4 }
} finally {
  if ($mine -ne [IntPtr]::Zero) { $back = [ZsTest.Desk]::SwitchDesktop($mine) }
  if ($other -ne [IntPtr]::Zero) { [void][ZsTest.Desk]::CloseDesktop($other) }
  if ($mine -ne [IntPtr]::Zero) { [void][ZsTest.Desk]::CloseDesktop($mine) }
}
"switched away=$away; back=$back" | Set-Content -Path (Join-Path 'DIR' 'switch.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # A screen that changes, for a measurement: a window of 640 by 480 in which a rectangle of 200 by 150 is
    # painted in another colour about 50 times a second, for 8 seconds. Written to paint.txt: how many.
    $paintScript = Join-Path $dir 'paint.ps1'
    Set-Content -Path $paintScript -Encoding ASCII -Value (@'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$f = New-Object Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.ShowInTaskbar = $false; $f.TopMost = $true
$f.Bounds = New-Object Drawing.Rectangle 100, 100, 640, 480
$f.Show()
$g = $f.CreateGraphics()
$r = New-Object Random 7
$watch = [Diagnostics.Stopwatch]::StartNew()
$n = 0
while ($watch.Elapsed.TotalSeconds -lt 8) {
  $b = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb($r.Next(256), $r.Next(256), $r.Next(256)))
  $g.FillRectangle($b, $r.Next(440), $r.Next(330), 200, 150)
  $b.Dispose()
  $n++
  [Windows.Forms.Application]::DoEvents()
  Start-Sleep -Milliseconds 15
}
$g.Dispose(); $f.Close()
"painted $n rectangles in $([Math]::Round($watch.Elapsed.TotalSeconds, 1)) s" | Set-Content -Path (Join-Path 'DIR' 'paint.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    # The hard case for a measurement: the whole screen changing, with detail that does not press small. A
    # window over the whole screen in which 150 squares of 80 by 80, each of a colour of its own, are painted
    # at places of their own, a picture after another as fast as it goes, for 8 seconds. Written to
    # paintfull.txt: how many pictures.
    $paintFullScript = Join-Path $dir 'paintfull.ps1'
    Set-Content -Path $paintFullScript -Encoding ASCII -Value (@'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$f = New-Object Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.ShowInTaskbar = $false; $f.TopMost = $true
$f.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$f.Show()
$g = $f.CreateGraphics()
$r = New-Object Random 11
$w = $f.Width; $h = $f.Height
$watch = [Diagnostics.Stopwatch]::StartNew()
$n = 0
while ($watch.Elapsed.TotalSeconds -lt 8) {
  for ($i = 0; $i -lt 150; $i++) {
    $b = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb($r.Next(256), $r.Next(256), $r.Next(256)))
    $g.FillRectangle($b, $r.Next($w), $r.Next($h), 80, 80)
    $b.Dispose()
  }
  $n++
  [Windows.Forms.Application]::DoEvents()
}
$g.Dispose(); $f.Close()
"painted the whole screen $n times in $([Math]::Round($watch.Elapsed.TotalSeconds, 1)) s" | Set-Content -Path (Join-Path 'DIR' 'paintfull.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    try {
      # The account's own session to the console (as SYSTEM; nothing is typed).
      [void](Run-AsSystem 'ZestSSH rdp split test attach' "$env:WINDIR\System32\tscon.exe" "$mine /dest:console" 20)
      Start-Sleep -Seconds 3
      $out.attached = Sessions
      Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
      $out.cursorBefore = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue

      # The probe, as SYSTEM; while it runs, who its two processes are.
      $log = Join-Path $dir 'probe.log'
      # A COM class registered for the account alone (HKEY_CURRENT_USER), its library one of Windows' own
      # that knows no such class: asked for it, COM answers "class not available" (0x80040111) where the
      # registration counts (the library was loaded), "class not registered" (0x80040154) where it does
      # not. A program of the person's own asks first (the control); then the helper, which has UI access.
      # A variable the person set for themselves (HKEY_CURRENT_USER\Environment): the helper, which has UI
      # access, must not be started with it, nor with their PATH.
      Set-ItemProperty -Path 'HKCU:\Environment' -Name 'ZS_RDP_TEST_PLANTED' -Value '1'
      $out.planted = $true
      $clsid = [guid]::NewGuid().ToString()
      $out.clsid = $clsid
      $key = "HKCU:\Software\Classes\CLSID\{$clsid}"
      New-Item -Path "$key\InprocServer32" -Force | Out-Null
      Set-ItemProperty -Path "$key\InprocServer32" -Name '(default)' -Value "$env:WINDIR\System32\scrrun.dll"
      Set-ItemProperty -Path "$key\InprocServer32" -Name 'ThreadingModel' -Value 'Both'
      $comScript = Join-Path $dir 'com.ps1'
      Set-Content -Path $comScript -Encoding ASCII -Value (@'
$label = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
$answer = 'an object was made'
try { [void][Activator]::CreateInstance([type]::GetTypeFromCLSID([guid]'THECLASS')) } catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; $answer = '0x{0:x8}' -f $e.HResult }
"me=$label; COM answered $answer" | Set-Content -Path (Join-Path 'DIR' 'com.txt') -Encoding ASCII
'@ -replace 'DIR', $dir -replace 'THECLASS', $clsid)
      Run-InSession 'ZestSSH rdp split test com' $comScript 20
      $out.comOwn = "$(Get-Content (Join-Path $dir 'com.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      $a = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\cmd.exe" -Argument "/c `"`"$exe`" probe 123 234 $clsid 2> `"$log`"`""
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName 'ZestSSH rdp split test probe' -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName 'ZestSSH rdp split test probe'
      $seen = @{}
      $end = (Get-Date).AddSeconds(25)
      do {
        Start-Sleep -Milliseconds 400
        foreach ($proc in Get-CimInstance Win32_Process -Filter "Name='zestssh-host-rdp.exe'") {
          # (A process that ended between the listing and the question is not asked again.)
          $owner = try { Invoke-CimMethod -InputObject $proc -MethodName GetOwner -ErrorAction Stop } catch { $null }
          if ($null -eq $owner) { continue }
          $kind = if ($proc.CommandLine -match ' helper ') { 'helper' } else { 'service' }
          $seen[$kind] = "$($owner.Domain)\$($owner.User) in session $($proc.SessionId)"
        }
      } while ((Get-ScheduledTask -TaskName 'ZestSSH rdp split test probe').State -eq 'Running' -and (Get-Date) -lt $end)
      $out.probeEnded = (Get-ScheduledTask -TaskName 'ZestSSH rdp split test probe').State -ne 'Running'
      if (-not $out.probeEnded) { Stop-ScheduledTask -TaskName 'ZestSSH rdp split test probe' }
      Unregister-ScheduledTask -TaskName 'ZestSSH rdp split test probe' -Confirm:$false
      $out.service = $seen['service']
      $out.helper = $seen['helper']
      $out.probeLog = (Get-Content $log -Raw -ErrorAction SilentlyContinue)
      Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
      $out.cursorAfter = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      $hl = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Temp') -Filter 'zestssh-host-rdp-helper.log' -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
      $out.helperLog = if ($hl) { Get-Content $hl.FullName -Raw } else { '(none)' }
      $out.left = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue).Count

      # The service itself, as SYSTEM, under its TLS; and a real client in the VM against 127.0.0.1.
      $slog = Join-Path $dir 'service.log'
      $connect = Join-Path $dir 'connect.json'
      $a = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\cmd.exe" -Argument "/c `"`"$exe`" service 3391 `"$connect`" 2> `"$slog`"`""
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName 'ZestSSH rdp split test service' -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName 'ZestSSH rdp split test service'
      $fingerprint = ''
      $end = (Get-Date).AddSeconds(25)
      do {
        Start-Sleep -Milliseconds 400
        $said = Get-Content $slog -Raw -ErrorAction SilentlyContinue
        if ("$said" -match 'certificate SHA-256 ([0-9a-f]{64})') { $fingerprint = $Matches[1] }
      } while ($fingerprint -eq '' -and (Get-Date) -lt $end)
      $out.fingerprint = $fingerprint
      # What a viewer needs, from the service's file (read here as an administrator, as ZestSSH would through
      # SSH), and who may open that file.
      $secret = ''
      if (Test-Path $connect) {
        $told = Get-Content $connect -Raw | ConvertFrom-Json
        $secret = "$($told.secret)"
        $out.fileAgrees = ($told.port -eq 3391 -and "$($told.certificateSha256)" -eq $fingerprint)
        $acl = Get-Acl $connect
        $out.fileRights = (@($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique) -join ',') + $(if ($acl.AreAccessRulesProtected) { ' protected' } else { ' inheriting' })
      }
      $out.saidOnErrorStream = [bool]("$said" -match 'secret [0-9a-f]{8}')
      # The secret stays in the VM: a file for the client to read, and its length for the test.
      $out.secretLength = "$secret".Length
      $secretFile = Join-Path $dir 'secret.txt'
      $otherFile = Join-Path $dir 'other-secret.txt'
      Set-Content -Path $secretFile -Value "$secret" -Encoding ASCII
      Set-Content -Path $otherFile -Value ('0' * 64) -Encoding ASCII
      Start-Sleep -Seconds 1
      $out.listen = @(Get-NetTCPConnection -LocalPort 3391 -State Listen -ErrorAction SilentlyContinue | ForEach-Object { $_.LocalAddress }) -join ','
      # (A program's own words on its error stream are not this test's errors: each run's are read from files.)
      function Run-Client([string[]]$arguments) {
        $o = Join-Path $dir 'client.out'; $e = Join-Path $dir 'client.err'
        $c = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList $arguments -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $o -RedirectStandardError $e
        "exit $($c.ExitCode)`n" + (Get-Content $o -Raw -ErrorAction SilentlyContinue) + (Get-Content $e -Raw -ErrorAction SilentlyContinue)
      }
      $out.clientOther = Run-Client @('127.0.0.1:3391', ('0' * 64), "`"$secretFile`"")
      $out.clientNoSecret = Run-Client @('127.0.0.1:3391', $fingerprint, "`"$otherFile`"", '11', '22')
      $out.clientRight = if ($fingerprint) { Run-Client @('127.0.0.1:3391', $fingerprint, "`"$secretFile`"", '345', '456') } else { '(no fingerprint to hold it to)' }
      Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
      Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
      $out.cursorService = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      $out.clientAgain = Run-Client @('127.0.0.1:3391', $fingerprint, "`"$secretFile`"", '55', '66')
      Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
      Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
      $out.cursorAgain = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      # While a viewer is there, the desktop is switched away and back. The helper must wait for the screen to
      # come back, not end: the service ends with its helper, and the viewer with the service.
      $switchSecret = Join-Path $dir 'switch-secret.txt'
      Set-Content -Path $switchSecret -Value "$((Get-Content $connect -Raw | ConvertFrom-Json).secret)" -Encoding ASCII
      $out.switchHelperBefore = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | ForEach-Object { $_.Id }) -join ','
      $so = Join-Path $dir 'switch.out'; $se = Join-Path $dir 'switch.err'
      $staying = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3391', $fingerprint, "`"$switchSecret`"", '400', '300', '22') -PassThru -WindowStyle Hidden -RedirectStandardOutput $so -RedirectStandardError $se
      [void]$staying.Handle
      Start-Sleep -Seconds 4
      Run-InSession 'ZestSSH rdp split test switch' $switchScript 30
      $out.switched = "$(Get-Content (Join-Path $dir 'switch.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      Start-Sleep -Seconds 3
      $out.switchHelperAfter = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | ForEach-Object { $_.Id }) -join ','
      $out.switchServiceThere = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq 0 }).Count
      [void]$staying.WaitForExit(40000)
      if (-not $staying.HasExited) { $staying.Kill() }
      $out.switchViewer = "exit $($staying.ExitCode)`n" + (Get-Content $so -Raw -ErrorAction SilentlyContinue) + (Get-Content $se -Raw -ErrorAction SilentlyContinue)
      $hl = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Temp') -Filter 'zestssh-host-rdp-helper.log' -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
      $out.switchHelperLog = if ($hl) { Get-Content $hl.FullName -Raw } else { '' }
      # The real thing: a UAC prompt, on Windows' secure desktop, while a viewer is there. A program of the
      # person's own asks to be run as administrator (and is not waited for); the prompt is left for 4 seconds
      # and then ended from here (its process, consent.exe: nothing is typed or clicked).
      $uacSecret = Join-Path $dir 'uac-secret.txt'
      Set-Content -Path $uacSecret -Value "$((Get-Content $connect -Raw | ConvertFrom-Json).secret)" -Encoding ASCII
      $out.uacHelperBefore = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | ForEach-Object { $_.Id }) -join ','
      $awayBefore = @("$(if ($hl) { Get-Content $hl.FullName -Raw })" -split "`n" | Where-Object { $_ -match 'the screen was taken away' }).Count
      $uo = Join-Path $dir 'uac.out'; $ue = Join-Path $dir 'uac.err'
      $uacViewer = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3391', $fingerprint, "`"$uacSecret`"", '410', '310', '20') -PassThru -WindowStyle Hidden -RedirectStandardOutput $uo -RedirectStandardError $ue
      [void]$uacViewer.Handle
      Start-Sleep -Seconds 4
      $uacScript = Join-Path $dir 'uac.ps1'
      Set-Content -Path $uacScript -Encoding ASCII -Value 'try { Start-Process cmd.exe -ArgumentList "/c exit" -Verb RunAs } catch { }'
      $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$uacScript`""
      $p = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive
      Register-ScheduledTask -TaskName 'ZestSSH rdp split test uac' -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName 'ZestSSH rdp split test uac'
      $prompt = $false
      for ($i = 0; $i -lt 40 -and -not $prompt; $i++) { Start-Sleep -Milliseconds 250; $prompt = [bool](Get-Process consent -ErrorAction SilentlyContinue) }
      $out.uacPrompt = $prompt
      Start-Sleep -Seconds 4
      Get-Process consent -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 4
      Unregister-ScheduledTask -TaskName 'ZestSSH rdp split test uac' -Confirm:$false -ErrorAction SilentlyContinue
      $out.uacPromptLeft = @(Get-Process consent -ErrorAction SilentlyContinue).Count
      $out.uacHelperAfter = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | ForEach-Object { $_.Id }) -join ','
      [void]$uacViewer.WaitForExit(40000)
      if (-not $uacViewer.HasExited) { $uacViewer.Kill() }
      $out.uacViewer = "exit $($uacViewer.ExitCode)`n" + (Get-Content $uo -Raw -ErrorAction SilentlyContinue) + (Get-Content $ue -Raw -ErrorAction SilentlyContinue)
      $hl = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Temp') -Filter 'zestssh-host-rdp-helper.log' -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
      $out.uacAway = @("$(if ($hl) { Get-Content $hl.FullName -Raw })" -split "`n" | Where-Object { $_ -match 'the screen was taken away' }).Count - $awayBefore
      # A measurement: what a changing screen costs. A viewer stays 16 seconds; for 8 of them a window is
      # painted over and over; how many pictures it was sent and how many bytes, and what processor time the
      # service and the helper used meanwhile. (A VM without a graphics card: the numbers say that it works
      # and roughly at what cost, not what a real computer does.)
      $paintSecret = Join-Path $dir 'paint-secret.txt'
      Set-Content -Path $paintSecret -Value "$((Get-Content $connect -Raw | ConvertFrom-Json).secret)" -Encoding ASCII
      $po = Join-Path $dir 'paint.out'; $pe = Join-Path $dir 'paint.err'
      $watching = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3391', $fingerprint, "`"$paintSecret`"", '420', '320', '16') -PassThru -WindowStyle Hidden -RedirectStandardOutput $po -RedirectStandardError $pe
      [void]$watching.Handle
      Start-Sleep -Seconds 4
      function Cpu-Of([bool]$helper) { $p = Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { ($_.SessionId -ne 0) -eq $helper } | Select-Object -First 1; if ($p) { $p.TotalProcessorTime.TotalSeconds } else { -1 } }
      $helperCpu = Cpu-Of $true; $serviceCpu = Cpu-Of $false
      $paintWatch = [Diagnostics.Stopwatch]::StartNew()
      Run-InSession 'ZestSSH rdp split test paint' $paintScript 30
      $out.paintSeconds = [Math]::Round($paintWatch.Elapsed.TotalSeconds, 1)
      $out.paintHelperCpu = [Math]::Round((Cpu-Of $true) - $helperCpu, 2)
      $out.paintServiceCpu = [Math]::Round((Cpu-Of $false) - $serviceCpu, 2)
      $out.painted = "$(Get-Content (Join-Path $dir 'paint.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      [void]$watching.WaitForExit(40000)
      if (-not $watching.HasExited) { $watching.Kill() }
      $out.paintViewer = "exit $($watching.ExitCode)`n" + (Get-Content $po -Raw -ErrorAction SilentlyContinue) + (Get-Content $pe -Raw -ErrorAction SilentlyContinue)
      # The same with the whole screen changing.
      Set-Content -Path $paintSecret -Value "$((Get-Content $connect -Raw | ConvertFrom-Json).secret)" -Encoding ASCII
      Remove-Item $po, $pe -Force -ErrorAction SilentlyContinue
      $watching = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3391', $fingerprint, "`"$paintSecret`"", '430', '330', '16') -PassThru -WindowStyle Hidden -RedirectStandardOutput $po -RedirectStandardError $pe
      [void]$watching.Handle
      Start-Sleep -Seconds 4
      $helperCpu = Cpu-Of $true; $serviceCpu = Cpu-Of $false
      $paintWatch = [Diagnostics.Stopwatch]::StartNew()
      Run-InSession 'ZestSSH rdp split test paint' $paintFullScript 30
      $out.paintFullSeconds = [Math]::Round($paintWatch.Elapsed.TotalSeconds, 1)
      $out.paintFullHelperCpu = [Math]::Round((Cpu-Of $true) - $helperCpu, 2)
      $out.paintFullServiceCpu = [Math]::Round((Cpu-Of $false) - $serviceCpu, 2)
      $out.paintedFull = "$(Get-Content (Join-Path $dir 'paintfull.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      [void]$watching.WaitForExit(40000)
      if (-not $watching.HasExited) { $watching.Kill() }
      $out.paintFullViewer = "exit $($watching.ExitCode)`n" + (Get-Content $po -Raw -ErrorAction SilentlyContinue) + (Get-Content $pe -Raw -ErrorAction SilentlyContinue)
      # The whole way as ZestSSH is to go it, through SSH (the VM's own sshd on 127.0.0.1, an administrator's
      # key made for this run and taken out again, the keys file put back byte for byte): the connect file
      # is read by an SSH session, the port reached through an SSH tunnel, the certificate held to the
      # fingerprint the file gave, the secret from the file given. Nothing of it is read from the disk here.
      $out.sshd = "$((Get-Service sshd -ErrorAction SilentlyContinue).Status)"
      $keysFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
      $hadKeys = Test-Path $keysFile
      $keysText = if ($hadKeys) { [IO.File]::ReadAllText($keysFile) } else { $null }
      $keysSddl = if ($hadKeys) { (Get-Acl $keysFile).Sddl } else { $null }
      $tunnel = $null
      try {
        if ($out.sshd -eq 'Running') {
          $key = Join-Path $dir 'ssh-key'
          & ssh-keygen.exe -q -t ed25519 -N '""' -C 'zestssh-rdp-split-test' -f $key 2>$null | Out-Null
          if (-not (Test-Path $key)) { & ssh-keygen.exe -q -t ed25519 -N '' -C 'zestssh-rdp-split-test' -f $key 2>$null | Out-Null }
          icacls $key /inheritance:r /grant:r "$($env:USERNAME):(R)" | Out-Null
          $pub = (Get-Content "$key.pub" -Raw).Trim()
          $sep = if ($hadKeys -and $keysText.Length -gt 0 -and -not $keysText.EndsWith("`n")) { "`r`n" } else { '' }
          [IO.File]::AppendAllText($keysFile, $sep + $pub + "`r`n")
          if (-not $hadKeys) { icacls $keysFile /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null }
          $sshOptions = @('-i', $key, '-o', 'BatchMode=yes', '-o', "UserKnownHostsFile=$dir\known_hosts", '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=10')
          # 1. The file, read through SSH.
          $ro = Join-Path $dir 'ssh-read.out'; $re = Join-Path $dir 'ssh-read.err'
          $read = Start-Process ssh.exe -ArgumentList ($sshOptions + @("$account@127.0.0.1", "type `"$connect`"")) -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $ro -RedirectStandardError $re
          $told = $null
          try { $told = (Get-Content $ro -Raw -ErrorAction SilentlyContinue) | ConvertFrom-Json } catch { }
          $out.sshRead = "exit $($read.ExitCode); a port: $([bool]($told.port -eq 3391)); a fingerprint: $("$($told.certificateSha256)".Length -eq 64); a secret: $("$($told.secret)".Length -eq 64)"
          $out.sshReadError = "$(Get-Content $re -Raw -ErrorAction SilentlyContinue)".Trim()
          if ($told -and "$($told.secret)".Length -eq 64) {
            # 2. The port, through a tunnel of SSH's.
            $te = Join-Path $dir 'ssh-tunnel.err'
            $tunnel = Start-Process ssh.exe -ArgumentList ($sshOptions + @('-N', '-L', "127.0.0.1:41791:127.0.0.1:$($told.port)", "$account@127.0.0.1")) -PassThru -WindowStyle Hidden -RedirectStandardError $te
            Start-Sleep -Seconds 5
            # 3. The viewer, to the tunnel's end, with what SSH read.
            $sshSecret = Join-Path $dir 'ssh-secret.txt'
            Set-Content -Path $sshSecret -Value "$($told.secret)" -Encoding ASCII
            $o = Join-Path $dir 'client.out'; $e = Join-Path $dir 'client.err'
            $c = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:41791', "$($told.certificateSha256)", "`"$sshSecret`"", '610', '510') -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $o -RedirectStandardError $e
            $out.sshViewer = "exit $($c.ExitCode)`n" + (Get-Content $o -Raw -ErrorAction SilentlyContinue) + (Get-Content $e -Raw -ErrorAction SilentlyContinue)
            # Which process sshd opens the tunnel's connection from, and with what token: a connection held
            # through the tunnel for a moment, its other end looked up (as the service looks it up).
            $held = New-Object Net.Sockets.TcpClient
            try {
              $held.Connect('127.0.0.1', 41791)
              Start-Sleep -Milliseconds 800
              $row = Get-NetTCPConnection -RemoteAddress 127.0.0.1 -RemotePort $told.port -State Established -ErrorAction SilentlyContinue | Select-Object -First 1
              if ($row) {
                $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$($row.OwningProcess)"
                $owner = Invoke-CimMethod -InputObject $proc -MethodName GetOwner
                $out.sshPeer = "$($proc.Name) as $($owner.Domain)\$($owner.User) in session $($proc.SessionId)"
              } else { $out.sshPeer = '(no connection to the port seen)' }
            } catch { $out.sshPeer = "error: $_" } finally { $held.Close() }
            Start-Sleep -Seconds 1
            Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
            Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
            $out.cursorSsh = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
            $out.sshTunnelError = "$(Get-Content $te -Raw -ErrorAction SilentlyContinue)".Trim()
          }
        }
      } finally {
        if ($tunnel -and -not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -Force -ErrorAction SilentlyContinue }
        if ($hadKeys) {
          [IO.File]::WriteAllText($keysFile, $keysText)
          $acl = Get-Acl $keysFile; $acl.SetSecurityDescriptorSddlForm($keysSddl); Set-Acl $keysFile $acl
        } elseif (Test-Path $keysFile) { Remove-Item $keysFile -Force }
        $nowKeys = if (Test-Path $keysFile) { [IO.File]::ReadAllText($keysFile) } else { $null }
        $out.keysRestored = if ($hadKeys) { $nowKeys -eq $keysText } else { $null -eq $nowKeys }
      }
      # A second viewer in the same run of the service: the secret the file holds now (the service put a new
      # one there as the first was taken), and after it a third in the file.
      $next = ''
      if (Test-Path $connect) {
        $told = Get-Content $connect -Raw | ConvertFrom-Json
        $next = "$($told.secret)"
        $acl = Get-Acl $connect
        $out.nextRights = (@($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique) -join ',') + $(if ($acl.AreAccessRulesProtected) { ' protected' } else { ' inheriting' })
        $out.nextAgrees = ($told.port -eq 3391 -and "$($told.certificateSha256)" -eq $fingerprint)
      }
      $out.nextIsAnother = ($next.Length -eq 64 -and $next -ne $secret)
      $nextFile = Join-Path $dir 'next-secret.txt'
      Set-Content -Path $nextFile -Value "$next" -Encoding ASCII
      # A program of the person's own (not elevated: what a standard account's programs are) connects and
      # says nothing: the service closes it at once, before its sign-in time, and says so in its log.
      Remove-Item (Join-Path $dir 'hold.txt') -Force -ErrorAction SilentlyContinue
      Run-InSession 'ZestSSH rdp split test hold' $holdScript 25
      $out.holdOwn = "$(Get-Content (Join-Path $dir 'hold.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      # (What this session's own programs are: an administrator's with the full token, or not.)
      $out.meLabel = ((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' '
      # In front of it, a connection that says nothing (any local account can make one). The service takes
      # one connection at a time and closes this one when it has not signed in in time (15 seconds), so the
      # viewer behind it waits that long and no longer.
      $silent = New-Object Net.Sockets.TcpClient
      # (A service that is gone by now is a failed check below, not the end of the run.)
      try { $silent.Connect('127.0.0.1', 3391) } catch { $out.silentError = "$_" }
      Start-Sleep -Milliseconds 500
      $watch = [Diagnostics.Stopwatch]::StartNew()
      $out.clientSecond = if ($out.nextIsAnother) { Run-Client @('127.0.0.1:3391', $fingerprint, "`"$nextFile`"", '77', '88') } else { '(no new secret in the file)' }
      $out.secondWaited = [int]$watch.Elapsed.TotalSeconds
      # Closed by the service: its end can be read (nothing is there to read), or the socket fails.
      try { $out.silentClosed = ($silent.Client.Poll(2000000, [Net.Sockets.SelectMode]::SelectRead) -and $silent.Client.Available -eq 0) } catch { $out.silentClosed = $true }
      $silent.Close()
      Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
      Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
      $out.cursorSecond = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      $third = if (Test-Path $connect) { "$((Get-Content $connect -Raw | ConvertFrom-Json).secret)" } else { '' }
      $out.thirdIsAnother = ($third.Length -eq 64 -and $third -ne $next -and $third -ne $secret)
      $out.serviceAlive = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue).Count
      Stop-ScheduledTask -TaskName 'ZestSSH rdp split test service' -ErrorAction SilentlyContinue
      Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
      Start-Sleep -Milliseconds 500
      $out.serviceLog = "$(Get-Content $slog -Raw -ErrorAction SilentlyContinue)" -replace 'one-time secret [0-9a-f]+', 'one-time secret (not shown)'

      # Supervised: the service started again whenever it ends. Its helper is ended from here (as signing
      # out, or a program of the person's own, would end it): a new service and a new helper must be up
      # within seconds, with a new certificate and secret in the file, and serve a viewer.
      $slog3 = Join-Path $dir 'service-supervised.log'
      $connect3 = Join-Path $dir 'connect-supervised.json'
      $a = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\cmd.exe" -Argument "/c `"`"$exe`" supervise 3393 `"$connect3`" 2> `"$slog3`"`""
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName 'ZestSSH rdp split test service' -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName 'ZestSSH rdp split test service'
      function Told3 { if (Test-Path $connect3) { try { Get-Content $connect3 -Raw | ConvertFrom-Json } catch { $null } } }
      $first3 = $null
      $end = (Get-Date).AddSeconds(25)
      do { Start-Sleep -Milliseconds 400; $first3 = Told3 } while (-not $first3 -and (Get-Date) -lt $end)
      Start-Sleep -Seconds 1
      $out.supervisedStarted = [bool]$first3
      $secret3 = Join-Path $dir 'supervised-secret.txt'
      function View3($told, [int]$x, [int]$y) {
        Set-Content -Path $secret3 -Value "$($told.secret)" -Encoding ASCII
        $o3 = Join-Path $dir 'supervised.out'; $e3 = Join-Path $dir 'supervised.err'
        $c = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3393', "$($told.certificateSha256)", "`"$secret3`"", "$x", "$y") -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $o3 -RedirectStandardError $e3
        "exit $($c.ExitCode)`n" + (Get-Content $o3 -Raw -ErrorAction SilentlyContinue) + (Get-Content $e3 -Raw -ErrorAction SilentlyContinue)
      }
      if ($first3) {
        $out.supervisedFirst = View3 $first3 510 410
        $helper3 = Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Select-Object -First 1
        $out.supervisedHelperBefore = "$($helper3.Id)"
        if ($helper3) { Stop-Process -Id $helper3.Id -Force }
        # A new file: another certificate than the one the ended service had.
        $again3 = $null
        $watch3 = [Diagnostics.Stopwatch]::StartNew()
        do { Start-Sleep -Milliseconds 400; $now3 = Told3; if ($now3 -and "$($now3.certificateSha256)" -ne "$($first3.certificateSha256)") { $again3 = $now3 } } while (-not $again3 -and $watch3.Elapsed.TotalSeconds -lt 30)
        $out.supervisedBackAfter = [Math]::Round($watch3.Elapsed.TotalSeconds, 1)
        Start-Sleep -Seconds 1
        $out.supervisedHelperAfter = "$((Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Select-Object -First 1).Id)"
        $out.supervisedSecond = if ($again3) { View3 $again3 520 420 } else { '(the service did not come back)' }
        Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
        $out.cursorSupervised = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      }
      # Still supervised: the person's session loses the console (it is disconnected from it, as when
      # someone else takes the screen and the keyboard). The service must end, with its helper, and not
      # serve from a session nobody is at; when the session has the console again it is started anew.
      if ($out.supervisedStarted) {
        $serving = Get-CimInstance Win32_Process -Filter "Name='zestssh-host-rdp.exe'" | Where-Object { $_.CommandLine -match ' service ' } | Select-Object -First 1
        $out.consoleServiceBefore = "$($serving.ProcessId)"
        $before3 = Told3
        [void](Run-AsSystem 'ZestSSH rdp split test detach' "$env:WINDIR\System32\tsdiscon.exe" "$mine" 20)
        $watch4 = [Diagnostics.Stopwatch]::StartNew()
        do { Start-Sleep -Milliseconds 400 } while ($serving -and (Get-Process -Id $serving.ProcessId -ErrorAction SilentlyContinue) -and $watch4.Elapsed.TotalSeconds -lt 15)
        $out.consoleEndedAfter = [Math]::Round($watch4.Elapsed.TotalSeconds, 1)
        $out.consoleServiceGone = -not [bool]($serving -and (Get-Process -Id $serving.ProcessId -ErrorAction SilentlyContinue))
        Start-Sleep -Seconds 5
        $out.consoleHelpersAway = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 }).Count
        [void](Run-AsSystem 'ZestSSH rdp split test attach' "$env:WINDIR\System32\tscon.exe" "$mine /dest:console" 20)
        $back4 = $null
        $watch4 = [Diagnostics.Stopwatch]::StartNew()
        do { Start-Sleep -Milliseconds 400; $now4 = Told3; if ($now4 -and "$($now4.certificateSha256)" -ne "$($before3.certificateSha256)" -and @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 }).Count -gt 0) { $back4 = $now4 } } while (-not $back4 -and $watch4.Elapsed.TotalSeconds -lt 30)
        $out.consoleBackAfter = [Math]::Round($watch4.Elapsed.TotalSeconds, 1)
        Start-Sleep -Seconds 2
        $back4 = Told3
        $out.consoleViewer = if ($back4) { View3 $back4 540 440 } else { '(the service did not come back)' }
        Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
        $out.cursorConsole = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
      }
      # (The one that starts it again goes first, or it would start one more.)
      Stop-ScheduledTask -TaskName 'ZestSSH rdp split test service' -ErrorAction SilentlyContinue
      Get-CimInstance Win32_Process -Filter "Name='zestssh-host-rdp.exe'" | Where-Object { $_.CommandLine -match ' supervise ' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
      Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
      Start-Sleep -Milliseconds 800
      Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
      $out.supervisedLog = "$(Get-Content $slog3 -Raw -ErrorAction SilentlyContinue)"

      # As a Windows service of its own (registered for this test and removed again): started by the
      # service control manager it serves a viewer; Stop ends it, its process and its helper.
      $svc = 'ZestSSHHostRdpTest'
      $connect4 = Join-Path $dir 'connect-winservice.json'
      $out.svcBefore = [bool](Get-Service $svc -ErrorAction SilentlyContinue)
      try {
        New-Service -Name $svc -BinaryPathName "`"$exe`" winservice 3394 `"$connect4`"" -StartupType Manual -DisplayName 'ZestSSH Host RDP (test)' | Out-Null
        Start-Service $svc
        $told4 = $null
        $end = (Get-Date).AddSeconds(25)
        do { Start-Sleep -Milliseconds 400; if (Test-Path $connect4) { try { $told4 = Get-Content $connect4 -Raw | ConvertFrom-Json } catch { } } } while (-not $told4 -and (Get-Date) -lt $end)
        Start-Sleep -Seconds 1
        $out.svcState = "$((Get-Service $svc).Status)"
        $out.svcAccount = "$((Get-CimInstance Win32_Service -Filter "Name='$svc'").StartName)"
        if ($told4) {
          $secret4 = Join-Path $dir 'winservice-secret.txt'
          Set-Content -Path $secret4 -Value "$($told4.secret)" -Encoding ASCII
          $o4 = Join-Path $dir 'winservice.out'; $e4 = Join-Path $dir 'winservice.err'
          $c = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3394', "$($told4.certificateSha256)", "`"$secret4`"", '530', '430') -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $o4 -RedirectStandardError $e4
          $out.svcViewer = "exit $($c.ExitCode)`n" + (Get-Content $o4 -Raw -ErrorAction SilentlyContinue) + (Get-Content $e4 -Raw -ErrorAction SilentlyContinue)
          Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
          Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
          $out.cursorSvc = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
        }
        $svcLog = "$connect4.log"
        if (Test-Path $svcLog) {
          $acl = Get-Acl $svcLog
          $out.svcLogRights = (@($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique) -join ',') + $(if ($acl.AreAccessRulesProtected) { ' protected' } else { ' inheriting' })
          $out.svcLog = "$(Get-Content $svcLog -Raw -ErrorAction SilentlyContinue)"
        }
        $out.svcProcesses = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | ForEach-Object { if ($_.SessionId -eq 0) { 'session 0' } else { 'the person''s session' } } | Sort-Object) -join ', '
        Stop-Service $svc -ErrorAction SilentlyContinue
        $end = (Get-Date).AddSeconds(20)
        do { Start-Sleep -Milliseconds 400 } while ("$((Get-Service $svc).Status)" -ne 'Stopped' -and (Get-Date) -lt $end)
        Start-Sleep -Seconds 2
        $out.svcStopped = "$((Get-Service $svc).Status)"
        $out.svcLeft = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue).Count
      } catch {
        $out.svcError = "$_"
      } finally {
        if (Get-Service $svc -ErrorAction SilentlyContinue) {
          Stop-Service $svc -Force -ErrorAction SilentlyContinue
          & sc.exe delete $svc | Out-Null
        }
        Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
        $out.svcRemoved = -not [bool](Get-Service $svc -ErrorAction SilentlyContinue)
      }

      # Attended: the service again, with 14 seconds for the person to answer the helper's question.
      $slog2 = Join-Path $dir 'service-attended.log'
      $connect2 = Join-Path $dir 'connect-attended.json'
      $a = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\cmd.exe" -Argument "/c `"`"$exe`" service 3392 `"$connect2`" attended 14 2> `"$slog2`"`""
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName 'ZestSSH rdp split test service' -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName 'ZestSSH rdp split test service'
      $fingerprint2 = ''
      $end = (Get-Date).AddSeconds(25)
      do {
        Start-Sleep -Milliseconds 400
        if ("$(Get-Content $slog2 -Raw -ErrorAction SilentlyContinue)" -match 'attended, certificate SHA-256 ([0-9a-f]{64})') { $fingerprint2 = $Matches[1] }
      } while ($fingerprint2 -eq '' -and (Get-Date) -lt $end)
      $out.attendedStarted = ($fingerprint2 -ne '')
      # A client with the secret the file holds now, started and not waited for; what it said when it ended.
      $asked = Join-Path $dir 'asked-secret.txt'
      function Start-Asking([int]$x, [int]$y, [int]$stay = 0) {
        Set-Content -Path $asked -Value "$((Get-Content $connect2 -Raw | ConvertFrom-Json).secret)" -Encoding ASCII
        Remove-Item (Join-Path $dir 'asking.out'), (Join-Path $dir 'asking.err'), (Join-Path $dir 'box.txt') -Force -ErrorAction SilentlyContinue
        $started = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:3392', $fingerprint2, "`"$asked`"", "$x", "$y", "$stay") -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $dir 'asking.out') -RedirectStandardError (Join-Path $dir 'asking.err')
        # (Its handle is taken now: a process not waited for says no exit code without it.)
        [void]$started.Handle
        $started
      }
      function Look-AtMark([switch]$Elevated) {
        Remove-Item (Join-Path $dir 'mark.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test mark' $markScript 20 -Elevated:$Elevated
        "$(Get-Content (Join-Path $dir 'mark.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      }
      function Cover-It {
        Remove-Item (Join-Path $dir 'cover.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test cover' $coverScript 20
        "$(Get-Content (Join-Path $dir 'cover.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
      }
      function Wait-Asking($client, [int]$seconds) {
        [void]$client.WaitForExit($seconds * 1000)
        if (-not $client.HasExited) { $client.Kill() }
        "exit $($client.ExitCode)`n" + (Get-Content (Join-Path $dir 'asking.out') -Raw -ErrorAction SilentlyContinue) + (Get-Content (Join-Path $dir 'asking.err') -Raw -ErrorAction SilentlyContinue)
      }
      if ($out.attendedStarted) {
        # 1. The question is there, and a program of the person's own (not elevated) tries to say Yes to it.
        $c = Start-Asking 11 12
        Start-Sleep -Seconds 1
        Run-InSession 'ZestSSH rdp split test box' $boxScript 20
        $out.boxOwn = (Get-Content (Join-Path $dir 'box.txt') -Raw -ErrorAction SilentlyContinue)
        $out.coverBox = Cover-It
        $out.clientUnanswered = Wait-Asking $c 40
        # 2. Too soon after that (no answer counts as No): refused without a question.
        $c = Start-Asking 13 14
        Start-Sleep -Seconds 1
        Run-InSession 'ZestSSH rdp split test box' $boxScript 20
        $out.boxTooSoon = (Get-Content (Join-Path $dir 'box.txt') -Raw -ErrorAction SilentlyContinue)
        $out.clientTooSoon = Wait-Asking $c 40
        # 2b. After the pause, the keyboard alone (from an elevated program, which Windows lets reach the
        # box): no key says Yes, so the question is not answered and the viewer is sent nothing.
        Start-Sleep -Seconds 31
        $c = Start-Asking 17 18
        Start-Sleep -Seconds 1
        Remove-Item (Join-Path $dir 'keys.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test keys' $keysScript 25 -Elevated
        $out.keysElevated = "$(Get-Content (Join-Path $dir 'keys.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
        $out.clientKeys = Wait-Asking $c 40
        # 3. After the pause (30 seconds), Yes: said by an elevated program, the only kind the test has that
        # Windows lets reach the box (a person would click it).
        Start-Sleep -Seconds 31
        $out.markBefore = Look-AtMark
        # The viewer stays 40 seconds unless it is stopped.
        $c = Start-Asking 210 220 40
        Start-Sleep -Seconds 1
        Run-InSession 'ZestSSH rdp split test box' $boxScript 20 -Elevated
        $out.boxElevated = (Get-Content (Join-Path $dir 'box.txt') -Raw -ErrorAction SilentlyContinue)
        Remove-Item (Join-Path $dir 'cursor.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test cursor' $cursorScript 20
        $out.cursorAllowed = (Get-Content (Join-Path $dir 'cursor.txt') -Raw -ErrorAction SilentlyContinue)
        # 4. While it is there: the mark, which a program of the person's own can neither click nor hide.
        $out.markOwn = Look-AtMark
        $out.coverMark = Cover-It
        Remove-Item (Join-Path $dir 'open.txt') -Force -ErrorAction SilentlyContinue
        Run-InSession 'ZestSSH rdp split test open' $openScript 20
        $out.openHelper = "$(Get-Content (Join-Path $dir 'open.txt') -Raw -ErrorAction SilentlyContinue)".Trim()
        Start-Sleep -Seconds 1
        $out.viewerStillThere = -not $c.HasExited
        # 5. A click on the mark (from an elevated program, as the Yes was): the viewer is stopped.
        $out.markElevated = Look-AtMark -Elevated
        $out.clientAllowed = Wait-Asking $c 15
        $out.markAfterStop = Look-AtMark
        # 6. Another viewer that goes by itself after 12 seconds: the mark is there while it is, and goes with it.
        $c = Start-Asking 230 240 12
        Start-Sleep -Seconds 1
        Run-InSession 'ZestSSH rdp split test box' $boxScript 20 -Elevated
        $out.markSecond = Look-AtMark
        $out.clientLeft = Wait-Asking $c 30
        Start-Sleep -Seconds 1
        $out.markAfterLeft = Look-AtMark
      }
      Stop-ScheduledTask -TaskName 'ZestSSH rdp split test service' -ErrorAction SilentlyContinue
      Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
      Start-Sleep -Milliseconds 500
      $out.attendedLog = "$(Get-Content $slog2 -Raw -ErrorAction SilentlyContinue)"
      $hl = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Temp') -Filter 'zestssh-host-rdp-helper.log' -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
      $out.helperLogAll = if ($hl) { Get-Content $hl.FullName -Raw } else { '(none)' }
    } finally {
      # Back as it was: the session disconnected from the console, the test's files and tasks gone.
      # (A supervisor first, should one be left: it would start a service again.)
      Get-CimInstance Win32_Process -Filter "Name='zestssh-host-rdp.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match ' supervise ' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
      Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
      Start-Sleep -Milliseconds 500
      Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force
      if (-not $keep) { [void](Run-AsSystem 'ZestSSH rdp split test detach' "$env:WINDIR\System32\tsdiscon.exe" "$mine" 20) }
      Start-Sleep -Seconds 2
      Get-ScheduledTask -TaskName 'ZestSSH rdp split test*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
      if ($out.clsid) { Remove-Item -Path "HKCU:\Software\Classes\CLSID\{$($out.clsid)}" -Recurse -Force -ErrorAction SilentlyContinue }
      Remove-ItemProperty -Path 'HKCU:\Environment' -Name 'ZS_RDP_TEST_PLANTED' -ErrorAction SilentlyContinue
      Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Temp') -Filter 'zestssh-host-rdp-helper.log' -Recurse -Depth 1 -ErrorAction SilentlyContinue | Remove-Item -Force
      Get-ChildItem $dir -Force | Remove-Item -Force
      [IO.Directory]::Delete($dir)
      $out.after = Sessions
      $out.cleaned = -not (Test-Path $dir)
    }
    [pscustomobject]$out
  }

  if ($run.error) { Check 'a session to attach' $false $run.error; return }
  $consoleLine = @($run.attached -split "`n" | Where-Object { $_ -match 'console' })[0]
  Check "the account's own session is at the console for the run" ($consoleLine -match "console\s+$Account\s") "$consoleLine".Trim()
  Check 'the probe ended by itself' ([bool]$run.probeEnded)
  Check 'the service side ran as SYSTEM in session 0' ($run.service -match 'SYSTEM in session 0$') "$($run.service)"
  Check "the helper ran as the person, in their session ($($run.sessionId))" ($run.helper -match "\\$Account in session $($run.sessionId)$") "$($run.helper)"
  $log = "$($run.probeLog)"
  Check 'both pipes were taken from the helper' ($log -match 'both pipes taken from the helper')
  $screen = if ($log -match "the helper's screen is (\d+)x(\d+)") { "$($Matches[1])x$($Matches[2])" } else { '' }
  Check "the helper said its screen ($screen)" ($screen -ne '')
  $lit = if ($log -match 'first picture: (\d+) part\(s\), (\d+) bytes, .* (\d+) pixels not black') { [int64]$Matches[3] } else { -1 }
  Check 'the first picture came, with a desktop in it (pixels not black)' ($lit -gt 1000) (($log -split "`n" | Where-Object { $_ -match 'first picture' }) -join '').Trim()
  Check 'the pointer was put where the service said (read in the session)' ("$($run.cursorAfter)" -match '^123,234 ') "before $("$($run.cursorBefore)".Trim()); after $("$($run.cursorAfter)".Trim())"
  Check 'the helper ended with the service (no process left)' ($run.left -eq 0) "left $($run.left)"
  # What COM gives the helper: a class registered for the account alone must not count for it (a library
  # of the person's choosing inside the helper would have its UI access).
  $helperCom = (($run.helperLog -split "`n" | Where-Object { $_ -match 'COM, asked for the class' } | Select-Object -First 1) -join '').Trim()
  Check 'a COM class registered for the account alone counts for a program of the person''s own (the control: its library is loaded)' `
    ("$($run.comOwn)" -match 'Medium Mandatory Level' -and "$($run.comOwn)" -match 'COM answered 0x80040111') "$($run.comOwn)"
  Check 'and does not count for the helper, which has UI access (class not registered)' ($helperCom -match ': 0x80040154$') $helperCom

  $helperStart = (($run.helperLog -split "`n" | Where-Object { $_ -match ' started: ' } | Select-Object -First 1) -join '').Trim()
  Check 'the screen the helper captures is the primary one (at 0,0), where the pointer is put, and it has UI access' `
    ($helperStart -match " started: the screen is $screen at 0,0; UI access: true$" -and "$($run.helperLog)" -notmatch 'not the primary one') ($helperStart -replace '^\d+ \d+ ', '')
  $helperEnv = (($run.helperLog -split "`n" | Where-Object { $_ -match ' environment: ' } | Select-Object -First 1) -join '').Trim()
  $helperPath = (($run.helperLog -split "`n" | Where-Object { $_ -match ' PATH is ' } | Select-Object -First 1) -join '').Trim()
  Check 'the helper is started with an environment of the service''s making: not a variable the person set, and PATH is System32 alone' `
    ([bool]$run.planted -and $helperEnv -match ' environment: .*SystemRoot' -and $helperEnv -notmatch 'ZS_RDP_TEST_PLANTED' -and $helperPath -match ' PATH is [A-Za-z]:\\Windows\\System32$') "$(($helperEnv -replace '^\d+ \d+ ', '')); $(($helperPath -replace '^\d+ \d+ ', ''))"

  # The service itself, under TLS, and IronRDP's client.
  Check 'the service says its certificate''s fingerprint' ("$($run.fingerprint)".Length -eq 64) "$($run.fingerprint)"
  Check 'it listens on 127.0.0.1 alone' ("$($run.listen)" -eq '127.0.0.1') "$($run.listen)"
  $other = "$($run.clientOther)"
  Check 'a client holding another fingerprint is refused at TLS' ($other -match '^exit 1' -and $other -match 'TLS' -and $other -notmatch 'connected:') (($other -replace '\s+', ' ').Trim().Substring(0, [Math]::Min(150, ($other -replace '\s+', ' ').Trim().Length)))
  Check 'the service made a one-time secret (64 characters; it stays in the VM)' ($run.secretLength -eq 64) "length $($run.secretLength)"
  Check 'it is in a file with the port and the fingerprint, administrators'' and SYSTEM''s alone, and not on the error stream' `
    ([bool]$run.fileAgrees -and "$($run.fileRights)" -eq 'S-1-5-18,S-1-5-32-544 protected' -and -not $run.saidOnErrorStream) "$($run.fileRights)"
  $none = "$($run.clientNoSecret)"
  Check 'a client holding the fingerprint but not the secret is sent nothing' ($none -notmatch 'pictures: [1-9]' -and $none -notmatch 'a picture at') (($none -replace '\s+', ' ').Trim().Substring(0, [Math]::Min(150, ($none -replace '\s+', ' ').Trim().Length)))
  $right = "$($run.clientRight)"
  $picture = (($right -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'a client with the fingerprint and the secret is sent the screen (after two refused: the service went on)' `
    ($right -match '^exit 0' -and $right -match "the screen: $screen" -and $right -match 'pictures: [1-9]') "$picture"
  Check 'the client''s pointer move arrives in the session (and the refused client''s did not)' ("$($run.cursorService)" -match '^345,456 ') "$("$($run.cursorService)".Trim())"
  $again = "$($run.clientAgain)"
  Check 'the secret, used, opens nothing a second time' ($again -notmatch 'pictures: [1-9]' -and $again -notmatch 'a picture at' -and "$($run.cursorAgain)" -match '^345,456 ') "pointer still $("$($run.cursorAgain)".Trim())"
  $sw = "$($run.switchViewer)"
  Check 'the desktop switched away and back while a viewer was there (4 seconds on another desktop)' ("$($run.switched)" -eq 'switched away=True; back=True' -and $sw -match 'pictures: [1-9]') "$($run.switched)"
  Check 'the helper waited for the screen to come back: the same helper, the service still there, the viewer not closed' `
    ("$($run.switchHelperBefore)" -match '^\d+$' -and "$($run.switchHelperAfter)" -eq "$($run.switchHelperBefore)" -and $run.switchServiceThere -eq 1 -and $sw -match 'stayed 22 s' -and "$($run.switchHelperLog)" -match 'the screen was taken away' -and "$($run.switchHelperLog)" -match 'the screen is back') "helper before $($run.switchHelperBefore), after $($run.switchHelperAfter); the viewer: $((($sw -split "`n" | Where-Object { $_ -match 'closed by|stayed|Error' }) -join ' ').Trim())"
  $uv = "$($run.uacViewer)"
  Check 'a real UAC prompt (the secure desktop) under a viewer: the same helper after it, the viewer not closed' `
    ([bool]$run.uacPrompt -and $run.uacPromptLeft -eq 0 -and "$($run.uacHelperBefore)" -match '^\d+$' -and "$($run.uacHelperAfter)" -eq "$($run.uacHelperBefore)" -and $uv -match 'stayed 20 s') "the prompt was shown: $($run.uacPrompt); the screen was taken away $($run.uacAway) time(s) during it; the viewer: $((($uv -split "`n" | Where-Object { $_ -match 'closed by|stayed|Error' }) -join ' ').Trim())"
  $pv = "$($run.paintViewer)"
  $pictures = 0; $bytes = 0
  if ($pv -match 'during the stay: (\d+) pictures, (\d+) bytes') { $pictures = [int]$Matches[1]; $bytes = [long]$Matches[2] }
  Check 'a screen that changes is sent as it changes (a window painted about 50 times a second for 8 seconds: at least 5 pictures a second of it)' `
    ("$($run.painted)" -match '^painted \d+ rectangles' -and $pv -match 'stayed 16 s' -and $pictures -ge 40) "$($run.painted); the viewer was sent $pictures pictures, $([Math]::Round($bytes / 1MB, 1)) MB in its 16 s; while the painting ran ($($run.paintSeconds) s with its start): the helper used $($run.paintHelperCpu) s of processor time, the service $($run.paintServiceCpu) s"
  $pf = "$($run.paintFullViewer)"
  $picturesFull = 0; $bytesFull = 0
  if ($pf -match 'during the stay: (\d+) pictures, (\d+) bytes') { $picturesFull = [int]$Matches[1]; $bytesFull = [long]$Matches[2] }
  Check 'the whole screen changing, with detail, for 8 seconds: the viewer is sent it and is not closed' `
    ("$($run.paintedFull)" -match '^painted the whole screen \d+ times' -and $pf -match 'stayed 16 s' -and $picturesFull -ge 40) "$($run.paintedFull); the viewer was sent $picturesFull pictures, $([Math]::Round($bytesFull / 1MB, 1)) MB in its 16 s; while the painting ran ($($run.paintFullSeconds) s with its start): the helper used $($run.paintFullHelperCpu) s of processor time, the service $($run.paintFullServiceCpu) s"
  $sv = "$($run.sshViewer)"
  $picture5 = (($sv -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'through SSH, the whole way: the file read by an administrator''s SSH session, the port through an SSH tunnel, the certificate held to the file''s fingerprint, the file''s secret: the screen is sent and the pointer moves' `
    ("$($run.sshd)" -eq 'Running' -and "$($run.sshRead)" -eq 'exit 0; a port: True; a fingerprint: True; a secret: True' -and $sv -match '^exit 0' -and $sv -match 'pictures: [1-9]' -and "$($run.cursorSsh)" -match '^610,510 ') "sshd $($run.sshd); read: $($run.sshRead) $($run.sshReadError); $picture5; pointer $("$($run.cursorSsh)".Trim()) $(if ($sv -notmatch 'pictures: [1-9]') { $run.sshTunnelError })"
  Check 'and the administrators'' keys file is as it was (the key made for the run is out again)' ([bool]$run.keysRestored)
  Check 'the file holds another secret once the first is taken, with the same rights, port and fingerprint' `
    ([bool]$run.nextIsAnother -and [bool]$run.nextAgrees -and "$($run.nextRights)" -eq 'S-1-5-18,S-1-5-32-544 protected') "$($run.nextRights)"
  $second = "$($run.clientSecond)"
  $picture2 = (($second -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'a second viewer, with that secret, is sent the screen by the same service and moves the pointer' `
    ($second -match '^exit 0' -and $second -match "the screen: $screen" -and $second -match 'pictures: [1-9]' -and "$($run.cursorSecond)" -match '^77,88 ') "$picture2; pointer $("$($run.cursorSecond)".Trim())"
  Check 'through SSH, the tunnel''s connection comes from the administrator''s own sshd session process (which the service admits)' `
    ("$($run.sshPeer)" -match "^sshd.*\\$Account in session \d+$") "$($run.sshPeer)"
  Check 'a program of the person''s own (not elevated, as a standard account''s) that connects and says nothing is closed at once, and the service says so' `
    ("$($run.holdOwn)" -match 'Medium Mandatory Level' -and "$($run.holdOwn)" -match 'closed by the service=True after (\d+) ms' -and [int]$Matches[1] -lt 3000 -and "$($run.serviceLog)" -match 'closed at once; the last: process \d+: its program runs as') "$($run.holdOwn)"
  # The test's own programs here run as an administrator with the full token (PowerShell Direct): admitted,
  # so their silent connection still waits out its sign-in time, as any administrator's program could.
  Check 'a connection that said nothing from an administrator''s program, in front of that viewer, was closed after the sign-in time (15 s) and did not keep it out' `
    ("$($run.meLabel)" -match 'High Mandatory Level' -and [bool]$run.silentClosed -and $run.secondWaited -ge 12 -and $run.secondWaited -le 45) "the viewer was done after $($run.secondWaited) s; the silent connection closed: $($run.silentClosed); the test runs as $($run.meLabel)"
  Check 'and a third secret is in the file after it' ([bool]$run.thirdIsAnother)
  # Supervised.
  $s1 = "$($run.supervisedFirst)"; $s2 = "$($run.supervisedSecond)"
  Check 'supervised: with its helper ended, the service is started again within seconds, with a new helper, certificate and secret' `
    ([bool]$run.supervisedStarted -and $s1 -match 'pictures: [1-9]' -and "$($run.supervisedHelperBefore)" -match '^\d+$' -and "$($run.supervisedHelperAfter)" -match '^\d+$' -and "$($run.supervisedHelperAfter)" -ne "$($run.supervisedHelperBefore)" -and $run.supervisedBackAfter -lt 20 -and "$($run.supervisedLog)" -match 'the service ended .*starting it again') "back after $($run.supervisedBackAfter) s; helper $($run.supervisedHelperBefore), then $($run.supervisedHelperAfter)"
  $picture4 = (($s2 -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'supervised: a viewer with what the file says now is sent the screen and moves the pointer' `
    ($s2 -match '^exit 0' -and $s2 -match 'pictures: [1-9]' -and "$($run.cursorSupervised)" -match '^520,420 ') "$picture4; pointer $("$($run.cursorSupervised)".Trim())"

  $cv = "$($run.consoleViewer)"
  Check 'supervised: when the person''s session loses the console the service ends, and no helper is left in a session nobody is at' `
    ("$($run.consoleServiceBefore)" -match '^\d+$' -and [bool]$run.consoleServiceGone -and $run.consoleHelpersAway -eq 0 -and "$($run.supervisedLog)" -match 'the console is session \d+''s now') "the service ended after $($run.consoleEndedAfter) s; helpers left: $($run.consoleHelpersAway)"
  # (While nobody is at the console the service is not started at all: no process every few seconds.)
  $between = if ("$($run.supervisedLog)" -match '(?s)nobody is at the console.*?someone is at the console') { $Matches[0] } else { '' }
  Check 'supervised: while nobody is at the console the service is not started (it waits, and says so once), and is started when someone is' `
    ($between -ne '' -and $between -notmatch 'the service ended' -and $between -notmatch 'the helper is process') (($between -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join ' | ')
  $picture7 = (($cv -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'supervised: with the console again it is started anew and a viewer is sent the screen and moves the pointer' `
    ($cv -match '^exit 0' -and $cv -match 'pictures: [1-9]' -and "$($run.cursorConsole)" -match '^540,440 ') "back after $($run.consoleBackAfter) s; $picture7; pointer $("$($run.cursorConsole)".Trim())"

  # As a Windows service.
  $wv = "$($run.svcViewer)"
  $picture6 = (($wv -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'as a Windows service of its own (LocalSystem): started by the service control manager, a viewer is sent the screen and moves the pointer' `
    (-not $run.svcBefore -and "$($run.svcState)" -eq 'Running' -and "$($run.svcAccount)" -eq 'LocalSystem' -and $wv -match '^exit 0' -and $wv -match 'pictures: [1-9]' -and "$($run.cursorSvc)" -match '^530,430 ' -and "$($run.svcProcesses)" -eq "session 0, session 0, the person's session") "$($run.svcState) as $($run.svcAccount); processes: $($run.svcProcesses); $picture6; pointer $("$($run.cursorSvc)".Trim()) $($run.svcError)"
  Check 'its log is beside the connect file, administrators'' and SYSTEM''s alone, and holds what the service said' `
    ("$($run.svcLogRights)" -eq 'S-1-5-18,S-1-5-32-544 protected' -and "$($run.svcLog)" -match 'serving the helper''s 1024x768 on 127.0.0.1:3394' -and "$($run.svcLog)" -notmatch 'secret [0-9a-f]{8}') "$($run.svcLogRights)"
  Check 'Stop ends the service, its process and its helper (nothing is left), and the test''s service is removed' `
    ("$($run.svcStopped)" -eq 'Stopped' -and $run.svcLeft -eq 0 -and [bool]$run.svcRemoved) "$($run.svcStopped); left $($run.svcLeft); removed $($run.svcRemoved)"

  # Attended.
  $said = "$($run.helperLogAll)"
  Check 'attended: the service starts with the question''s pipes taken from the helper' ([bool]$run.attendedStarted -and "$($run.attendedLog)" -match "the question's pipes taken")
  $own = "$($run.boxOwn)".Trim()
  Check 'attended: the question is on the person''s screen while a viewer with the secret waits' ($own -match 'found=True') $own
  $unanswered = "$($run.clientUnanswered)"
  Check 'attended: a program of the person''s own (not elevated) cannot say Yes to it; unanswered, the viewer is sent nothing' `
    ($own -match 'Medium Mandatory Level' -and $own -match 'yes message posted=False \(error 5\)' -and $unanswered -match '^exit 1' -and $unanswered -notmatch 'pictures: [1-9]' -and $unanswered -notmatch 'a picture at' -and $said -match 'the question was not answered: a viewer refused' -and $said -notmatch 'allowed a viewer[\s\S]*the question was not answered') $own
  $soon = "$($run.clientTooSoon)"
  Check 'attended: a viewer right after that is refused without a question' `
    ("$($run.boxTooSoon)" -match 'found=False' -and $soon -notmatch 'pictures: [1-9]' -and $said -match 'refused without a question') "$($run.boxTooSoon)".Trim()
  $keys = "$($run.clientKeys)"
  Check 'attended: no key says Yes, even from an elevated program (Y, Tab and Enter, Space): unanswered, the viewer is sent nothing' `
    ("$($run.keysElevated)" -match 'found=True' -and "$($run.keysElevated)" -match 'High Mandatory Level' -and "$($run.keysElevated)" -match 'keys Y, Tab, Enter, Space, Y sent' -and $keys -match '^exit 1' -and $keys -notmatch 'pictures: [1-9]' -and $keys -notmatch 'a picture at') "$($run.keysElevated)"
  $allowed = "$($run.clientAllowed)"
  $picture3 = (($allowed -split "`n" | Where-Object { $_ -match '^a picture at' } | Select-Object -First 1) -join '').Trim()
  Check 'attended: after the pause, Yes (from an elevated program): the viewer is sent the screen and moves the pointer' `
    ("$($run.boxElevated)" -match 'found=True' -and "$($run.boxElevated)" -match 'High Mandatory Level' -and $allowed -match '^exit 0' -and $allowed -match 'pictures: [1-9]' -and $said -match 'the person allowed a viewer' -and "$($run.cursorAllowed)" -match '^210,220 ') "$picture3; pointer $("$($run.cursorAllowed)".Trim()); $("$($run.boxElevated)".Trim())"
  $own = "$($run.markOwn)"
  Check 'attended: no mark before a viewer is let in; while one is there the mark is on the screen' ("$($run.markBefore)" -match 'found=False' -and $own -match 'found=True') "before: $($run.markBefore); then: $own"
  Check 'attended: a program of the person''s own can neither click the mark nor hide it, and the viewer stays' `
    ($own -match 'Medium Mandatory Level' -and $own -match 'click posted=False \(errors 5, 5\)' -and $own -match 'visible=True' -and [bool]$run.viewerStillThere) $own
  Check 'attended: a window of the person''s own, always on top over the whole screen, does not cover the box' `
    ("$($run.coverBox)" -match 'what=box; found=True' -and "$($run.coverBox)" -match 'with the cover up: on top=True') "$($run.coverBox)"
  Check 'attended: nor the mark' `
    ("$($run.coverMark)" -match 'what=mark; found=True' -and "$($run.coverMark)" -match 'with the cover up: on top=True') "$($run.coverMark)"
  $open = "$($run.openHelper)"
  Check 'a program of the person''s own is refused the helper''s process for writing or reading its memory, starting a thread in it and copying its handles' `
    ($open -match 'helper found=True' -and $open -match 'Medium Mandatory Level' -and $open -match 'start a thread in it=refused \(5\)' -and $open -match 'change its memory=refused \(5\)' -and $open -match 'read its memory=refused \(5\)' -and $open -match 'write its memory=refused \(5\)' -and $open -match 'copy its handles=refused \(5\)') $open
  Check 'attended: a click on the mark (from an elevated program) stops the viewer: its connection is closed, the mark goes' `
    ("$($run.markElevated)" -match 'click posted=True' -and $allowed -match 'closed by the server after \d+ s' -and "$($run.markAfterStop)" -match 'found=False' -and $said -match 'the person clicked the mark' -and "$($run.attendedLog)" -match 'the person at the screen stopped the viewer') "$((($allowed -split "`n" | Where-Object { $_ -match 'closed by|stayed' }) -join '').Trim()); after: $($run.markAfterStop)"
  Check 'attended: a viewer that goes by itself: the mark is there while it is, and goes with it' `
    ("$($run.markSecond)" -match 'found=True' -and "$($run.clientLeft)" -match 'stayed 12 s' -and "$($run.markAfterLeft)" -match 'found=False') "while: $($run.markSecond); after: $($run.markAfterLeft)"
  $after = @($run.after -split "`n" | Where-Object { $_ -match "\s$Account\s" })[0]
  $state = if ($KeepSession) { 'Active' } else { 'Disc' }
  Check "after: the session is $(if ($KeepSession) { 'left signed in at the console' } else { 'disconnected again' }), the files and tasks gone" ($after -match $state -and $run.cleaned) "$after".Trim()
  Write-Host '--- the probe said:'; Write-Host $log.Trim()
  Write-Host '--- the helper said:'; Write-Host "$($run.helperLog)".Trim()
  Write-Host '--- the service said:'; Write-Host "$($run.serviceLog)".Trim()
  Write-Host '--- the client said:'; Write-Host $right.Trim()
  Write-Host '--- attended, the service said:'; Write-Host "$($run.attendedLog)".Trim()
  Write-Host '--- attended, the helper said (all runs):'; Write-Host $said.Trim()
  Write-Host '--- attended, the unanswered client said:'; Write-Host $unanswered.Trim()
} finally {
  Remove-PSSession $session
}
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} checks, {1} failed" -f $results.Count, $failed)
exit $failed
