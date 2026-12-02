<#
  The ZestSSH Host's own screen server (version B) opened by the app's own path, against a Hyper-V test VM:
  the Host's script installs it there (-OwnScreen 1, its program in a folder of Program Files, as the MSI
  puts it), the test account's own disconnected session is put on the console (as SYSTEM, nothing typed),
  and test/native/zest_host_rdp_integration_test.dart runs on this PC (headless: flutter test, no window)
  with a throwaway admin key made here: ZestSSH's ScreenShellService and Rust engine reach the VM by SSH,
  read the connect file, tunnel to the port, hold the certificate and give the secret.

    1. unattended: the screen and its pictures, twice (a new secret each time)
    2. attended, nobody answers: the app waits for the person, then says No as theirs (ZS-1833)
    3. attended, Yes: said by an elevated program in the account's session (the only kind Windows lets
       reach the box: a person would click it), then the screen

  Then uninstalled, and nothing of it left. Never this PC's own Windows; nothing is captured or typed here.

  .\test_windows_host_app_vm.ps1 -VmName ZestSSH-WinSrv2025 -Account zestlive -PasswordFile <the test account's password file> `
     -TightVncDir <folder with tvnserver.exe> -Exe <zestssh-host-rdp.exe> [-Repo <the app's checkout>]
  The password file is read into a credential and never printed.
#>
param(
  [Parameter(Mandatory)] [string]$VmName,
  [Parameter(Mandatory)] [string]$Account,
  [Parameter(Mandatory)] [string]$PasswordFile,
  [Parameter(Mandatory)] [string]$TightVncDir,
  [Parameter(Mandatory)] [string]$Exe,
  [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
  [string]$Script = (Join-Path $PSScriptRoot '..\..\host\windows\ZestSSHHost.ps1'),
  [int]$AskSeconds = 8,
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

# A throwaway admin key, made here: the app signs in with it, the Host is given its public half.
$work = Join-Path $env:TEMP ('zshost-app-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
$key = Join-Path $work 'admin'
& ssh-keygen.exe -q -t ed25519 -N '""' -C 'zestssh-host-app-test' -f $key 2>$null | Out-Null
if (-not (Test-Path $key)) { & ssh-keygen.exe -q -t ed25519 -N '' -C 'zestssh-host-app-test' -f $key 2>$null | Out-Null }
$pub = (Get-Content "$key.pub" -Raw).Trim()
# (Not a link-local address: one the VM gave itself where DHCP did not answer is not reached from here.
# Then `ipconfig /renew` in the VM.)
$address = @((Get-VMNetworkAdapter -VMName $VmName).IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and $_ -notmatch '^169\.254\.' })[0]
Check 'the VM has an address on this PC''s switch' ([bool]$address) "$address"
if (-not $address) { exit 1 }

$secure = ConvertTo-SecureString ((Get-Content $PasswordFile -Raw).Trim()) -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential(".\$Account", $secure)
$session = New-PSSession -VMName $VmName -Credential $cred

# The app's own path, on this PC, for one mode: what flutter test said, and whether it passed.
function Invoke-App([string]$Mode) {
  $env:ZESTSSH_TEST_HOST_RDP_HOST = $address
  $env:ZESTSSH_TEST_HOST_RDP_USER = $Account
  $env:ZESTSSH_TEST_HOST_RDP_KEY = $key
  $env:ZESTSSH_TEST_HOST_RDP_MODE = $Mode
  Push-Location $Repo
  try {
    $said = & flutter test --no-pub test/native/zest_host_rdp_integration_test.dart -r expanded 2>&1 | Out-String
    # (One test runs, the other two are skipped by the mode.)
    $ok = ($LASTEXITCODE -eq 0) -and ($said -match '\+1 ~2: All tests passed')
  } finally {
    Pop-Location
    foreach ($n in 'HOST', 'USER', 'KEY', 'MODE') { Remove-Item "env:ZESTSSH_TEST_HOST_RDP_$n" -ErrorAction SilentlyContinue }
  }
  return [pscustomobject]@{ ok = $ok; said = (@($said -split "`r?`n" | Where-Object { $_ -match "Host's own screen|attended|PASS|FAIL|Expected|Actual|ZS-18|passed|failed|Some tests" }) -join "`n") }
}

# Installs the Host on the VM in [Mode] and waits for the server's connect file (someone is at the
# console: the account's session, put there once).
function Install-OnVm([string]$Mode) {
  Invoke-Command -Session $session -ArgumentList $pub, $Mode, $AskSeconds {
    param($pub, $mode, $ask)
    $dir = 'C:\zshost-test'
    $connect = Join-Path $env:ProgramData 'ZestSSH Host\rdp-connect.json'
    $out = [ordered]@{}
    $out.install = try {
      & (Join-Path $dir 'ZestSSHHost.ps1') -Action Install -AdminKeys $pub -Mode $mode -OwnScreen 1 -OwnScreenAsk $ask `
        -OwnScreenExe 'C:\Program Files\ZestSSH Host test\zestssh-host-rdp.exe' -TightVncDir (Join-Path $dir 'TightVNC') -FirewallProfiles Any | Out-Null
      'installed'
    } catch { "refused: $($_.Exception.Message)" }
    $end = (Get-Date).AddSeconds(40)
    do { Start-Sleep -Milliseconds 500 } while (-not (Test-Path $connect) -and (Get-Date) -lt $end)
    $out.connectFile = Test-Path $connect
    $out.attendedInFile = if (Test-Path $connect) { "$((Get-Content $connect -Raw | ConvertFrom-Json).attended)" } else { '' }
    [pscustomobject]$out
  }
}

try {
  Invoke-Command -Session $session {
    if (Test-Path C:\zshost-test\ZestSSHHost.ps1) {
      try { & C:\zshost-test\ZestSSHHost.ps1 -Action Uninstall -TightVncDir C:\zshost-test\TightVNC | Out-Null } catch { }
    }
    Remove-Item C:\zshost-test -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item 'C:\Program Files\ZestSSH Host test' -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory C:\zshost-test\TightVNC -Force | Out-Null
    New-Item -ItemType Directory 'C:\Program Files\ZestSSH Host test' -Force | Out-Null
  }
  Copy-Item -ToSession $session -Path $Script -Destination C:\zshost-test\ZestSSHHost.ps1
  Get-ChildItem $TightVncDir -File | Where-Object { $_.Name -in 'tvnserver.exe', 'sas.dll', 'screenhooks32.dll', 'screenhooks64.dll', 'hookldr.exe', 'LICENSE.txt' } |
    ForEach-Object { Copy-Item -ToSession $session -Path $_.FullName -Destination C:\zshost-test\TightVNC\ }
  Copy-Item -ToSession $session -Path (Resolve-Path $Exe).Path -Destination 'C:\Program Files\ZestSSH Host test\zestssh-host-rdp.exe'

  # The account's session on the console (as SYSTEM, nothing typed), for the whole run.
  $attached = Invoke-Command -Session $session -ArgumentList $Account {
    param($account)
    $mine = (& query.exe user 2>&1 | Where-Object { $_ -match "^[ >]$account\s" }) -split '\s+' | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1
    if ($mine) {
      $a = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\tscon.exe" -Argument "$mine /dest:console"
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName 'ZestSSH Host app test attach' -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName 'ZestSSH Host app test attach'
      Start-Sleep -Seconds 3
      Unregister-ScheduledTask -TaskName 'ZestSSH Host app test attach' -Confirm:$false
    }
    $mine
  }
  Check 'the test account has a session to put on the console' ([bool]$attached) "session $attached"

  # 1. Unattended.
  $i = Install-OnVm 'unattended'
  Check 'unattended: installed, the server wrote its connect file, saying nobody is asked' ("$($i.install)" -eq 'installed' -and $i.connectFile -and "$($i.attendedInFile)" -eq 'False') "$($i.install); file $($i.connectFile); attended '$($i.attendedInFile)'"
  $r = Invoke-App 'unattended'
  Check 'unattended: the app reads the file through SSH, tunnels, holds the certificate, gives the secret: the screen, twice' $r.ok $r.said

  # 2. Attended, nobody answers.
  $i = Install-OnVm 'attended'
  Check "attended: installed, the connect file says the person is asked" ("$($i.install)" -eq 'installed' -and $i.connectFile -and "$($i.attendedInFile)" -eq 'True') "$($i.install); file $($i.connectFile); attended '$($i.attendedInFile)'"
  $r = Invoke-App 'attended-no'
  Check 'attended, nobody answers: the app waited for the person, then said No as theirs (ZS-1833)' $r.ok $r.said

  # 3. Attended, Yes (after the Host's pause that follows a No: 30 seconds).
  Start-Sleep -Seconds 32
  Invoke-Command -Session $session -ArgumentList $Account {
    param($account)
    $dir = 'C:\zshost-test'
    Remove-Item (Join-Path $dir 'yes.txt') -Force -ErrorAction SilentlyContinue
    # Waits up to 90 seconds for the Host's box, then says Yes to it (the message a click on Yes makes).
    Set-Content -Path (Join-Path $dir 'yes.ps1') -Encoding ASCII -Value (@'
Add-Type -Namespace ZsTest -Name Yes -MemberDefinition @"
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindWindowW(string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindWindowExW(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll", SetLastError = true)] public static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
"@
$box = [IntPtr]::Zero
for ($i = 0; $i -lt 360 -and $box -eq [IntPtr]::Zero; $i++) { $box = [ZsTest.Yes]::FindWindowW('#32770', 'ZestSSH Host'); if ($box -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 } }
$said = "found=$($box -ne [IntPtr]::Zero)"
if ($box -ne [IntPtr]::Zero) {
  Start-Sleep -Milliseconds 1500
  $yes = [ZsTest.Yes]::FindWindowExW($box, [IntPtr]::Zero, 'Button', '&Yes')
  $ok = [ZsTest.Yes]::PostMessageW($yes, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)
  $said += "; yes clicked=$ok"
}
$said | Set-Content -Path (Join-Path 'DIR' 'yes.txt') -Encoding ASCII
'@ -replace 'DIR', $dir)
    $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dir\yes.ps1`""
    $p = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName 'ZestSSH Host app test yes' -Action $a -Principal $p -Force | Out-Null
    Start-ScheduledTask -TaskName 'ZestSSH Host app test yes'
  }
  $r = Invoke-App 'attended-yes'
  $yes = Invoke-Command -Session $session {
    $end = (Get-Date).AddSeconds(20)
    while ((Get-ScheduledTask -TaskName 'ZestSSH Host app test yes').State -eq 'Running' -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 300 }
    Unregister-ScheduledTask -TaskName 'ZestSSH Host app test yes' -Confirm:$false
    "$(Get-Content C:\zshost-test\yes.txt -Raw -ErrorAction SilentlyContinue)".Trim()
  }
  Check 'attended, Yes at the computer (an elevated program in the session): the app waited, then the screen' ($r.ok -and $yes -match 'yes clicked=True') "$yes`n$($r.said)"
} finally {
  try {
    $left = Invoke-Command -Session $session -ArgumentList $Account, $pub, ([bool]$KeepSession) {
      param($account, $pub, $keep)
      $mine = (& query.exe user 2>&1 | Where-Object { $_ -match "^[ >]$account\s" }) -split '\s+' | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1
      try { & C:\zshost-test\ZestSSHHost.ps1 -Action Uninstall -TightVncDir C:\zshost-test\TightVNC | Out-Null } catch { }
      if ($mine -and -not $keep) {
        $a = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\tsdiscon.exe" -Argument "$mine"
        $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName 'ZestSSH Host app test detach' -Action $a -Principal $p -Force | Out-Null
        Start-ScheduledTask -TaskName 'ZestSSH Host app test detach'
        Start-Sleep -Seconds 3
        Unregister-ScheduledTask -TaskName 'ZestSSH Host app test detach' -Confirm:$false
      }
      Start-Sleep -Seconds 2
      $keysFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
      $out = [ordered]@{
        service = [bool](Get-Service ZestSSHHostScreen -ErrorAction SilentlyContinue)
        processes = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue).Count
        files = (@((Join-Path $env:ProgramData 'ZestSSH Host\rdp-connect.json'), (Join-Path $env:ProgramData 'ZestSSH Host\host.json') | Where-Object { Test-Path $_ }) -join ', ')
        key = (Test-Path $keysFile) -and (Select-String -Path $keysFile -SimpleMatch $pub -Quiet)
        firewall = [bool](Get-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -ErrorAction SilentlyContinue)
        session = ((& query.exe user 2>&1 | Where-Object { $_ -match "^[ >]$account\s" }) -replace '\s+', ' ').Trim()
      }
      Remove-Item C:\zshost-test -Recurse -Force -ErrorAction SilentlyContinue
      Remove-Item 'C:\Program Files\ZestSSH Host test' -Recurse -Force -ErrorAction SilentlyContinue
      [pscustomobject]$out
    }
    Check 'uninstalled: no service, process, file, admin key or firewall rule of it' (-not $left.service -and $left.processes -eq 0 -and "$($left.files)" -eq '' -and -not $left.key -and -not $left.firewall) "service $($left.service), processes $($left.processes), files '$($left.files)', key $($left.key), firewall $($left.firewall)"
    if ($KeepSession) { Check 'the account is left signed in at the console' ("$($left.session)" -match 'console \d+ Active') "$($left.session)" }
  } catch { Check 'uninstalled' $false "$($_.Exception.Message)" }
  Remove-PSSession $session
  Add-Type -AssemblyName Microsoft.VisualBasic
  [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($work, 'OnlyErrorDialogs', 'SendToRecycleBin')
}
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} checks, {1} failed" -f $results.Count, $failed)
exit $failed
