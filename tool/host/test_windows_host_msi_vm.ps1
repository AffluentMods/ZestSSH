<#
  The Windows Host's MSI on a Hyper-V test VM, through every way Windows Installer runs it: a first
  install, a repair (by an administrator, and by an account that is not one, with settings and a settings
  file of its own and a value that breaks out of its quotes), a major upgrade without settings and with
  them, a failed upgrade and a failed first install (each rolled back), and the uninstall. After each, what
  the Host has on the VM: the marked block in sshd_config, which test keys are in
  administrators_authorized_keys, the services, the VNC password's hash (a new one is made each time the
  script runs, so it says whether the script ran), the Host's state and its undo record.

  The repairs by an account that is not an administrator run msiexec as -StandardAccount (a standard test
  account of the VM's, in Users alone, with its password file), signed in to the VM by PowerShell Direct
  (an interactive, unelevated sign-in), and are skipped where none is given. (A scheduled task's batch
  sign-in, LOCAL SERVICE's included, cannot reach Windows Installer: 1601.) Every msiexec here is given
  REBOOT=ReallySuppress: a repair that finds the services' programs in use needs a restart, and a quiet one
  would restart the VM.

  Build first (host/windows/build.ps1): -Version 0.1.0, -Version 0.1.1, and -Version 0.1.2 -TestRollback 1
  (WIXFAILWHENDEFERRED=1 makes that one fail at its end, after the script ran). Made-up keys only; the VM's
  own sshd keeps running throughout and is put back as it was.

  .\test_windows_host_msi_vm.ps1 -VmName <VM> -Account <test account> -PasswordFile <its password file>
#>
param(
  [Parameter(Mandatory)] [string]$VmName,
  [Parameter(Mandatory)] [string]$Account,
  [Parameter(Mandatory)] [string]$PasswordFile,
  [string]$StandardAccount = '',
  [string]$StandardPasswordFile = '',
  [string]$Out = (Join-Path $PSScriptRoot '..\..\host\windows\out')
)
$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
  $results.Add([pscustomobject]@{ Check = $Name; Ok = $Ok; Detail = $Detail })
  Write-Host ('{0}  {1}  {2}' -f ($(if ($Ok) { 'PASS' } else { 'FAIL' })), $Name, $Detail)
}
$msi = @{
  old = Join-Path $Out 'ZestSSH-Host-0.1.0.msi'
  new = Join-Path $Out 'ZestSSH-Host-0.1.1.msi'
  fail = Join-Path $Out 'ZestSSH-Host-0.1.2-TEST-ROLLBACK.msi'
}
foreach ($m in $msi.Values) { if (-not (Test-Path $m)) { throw "Build it first: $m" } }

# Made-up keys (valid in form; nobody holds their private halves).
$keyA = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRlbW8ta2V5LWZvci10ZXN0cy1vbmx5LW5vdC1yZWFsMDE msi-test-A'
$keyB = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRlbW8ta2V5LWZvci10ZXN0cy1vbmx5LW5vdC1yZWFsMDI msi-test-B'
$keyEvil = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRlbW8ta2V5LWZvci10ZXN0cy1vbmx5LW5vdC1yZWFsMDM msi-test-standard-account'

$secure = ConvertTo-SecureString ((Get-Content $PasswordFile -Raw).Trim()) -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential(".\$Account", $secure)
$session = New-PSSession -VMName $VmName -Credential $cred

# What the Host has on the VM now.
function Get-Look {
  Invoke-Command -Session $session {
    $data = 'C:\ProgramData\ZestSSH Host'
    $cfg = 'C:\ProgramData\ssh\sshd_config'
    $keysFile = 'C:\ProgramData\ssh\administrators_authorized_keys'
    $hash = { param($p) if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.Substring(0, 16) } else { 'none' } }
    $status = { param($n) $s = Get-Service -Name $n -ErrorAction SilentlyContinue; if ($s) { "$($s.Status)/$($s.StartType)" } else { 'none' } }
    $product = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
      Where-Object { "$($_.PSObject.Properties['DisplayName'].Value)" -eq 'ZestSSH Host' } | Select-Object -First 1
    $state = $null
    if (Test-Path -LiteralPath "$data\state.json") { try { $state = Get-Content -LiteralPath "$data\state.json" -Raw | ConvertFrom-Json } catch { } }
    $block = if (Test-Path $cfg) { @(Get-Content $cfg) } else { @() }
    $begin = [array]::IndexOf($block, ($block | Where-Object { $_ -like '# ZestSSH Host begin*' } | Select-Object -First 1))
    $end = [array]::IndexOf($block, '# ZestSSH Host end')
    [pscustomobject]@{
      Product = $(if ($product) { "$($product.DisplayVersion) $($product.PSChildName)" } else { 'none' })
      Code = $(if ($product) { "$($product.PSChildName)" } else { '' })
      NoRepair = $(if ($product -and $product.PSObject.Properties['NoRepair']) { [int]$product.NoRepair } else { 0 })
      NoModify = $(if ($product -and $product.PSObject.Properties['NoModify']) { [int]$product.NoModify } else { 0 })
      SshdConfig = & $hash $cfg
      Block = $(if ($begin -ge 0 -and $end -gt $begin) { ($block[($begin + 1)..($end - 1)] -join ' | ') } else { 'none' })
      Keys = $(if (Test-Path $keysFile) { (@(Get-Content $keysFile | Where-Object { $_.Trim() -ne '' } | ForEach-Object { ($_ -split ' ')[-1] }) -join ',') } else { 'no file' })
      Sshd = & $status 'sshd'
      Tvn = & $status 'tvnserver'
      OwnScreen = & $status 'ZestSSHHostScreen'
      VncPassword = & $hash "$data\vnc-password"
      State = & $hash "$data\state.json"
      Settings = $(if ($state -and $state.PSObject.Properties['settings'] -and $state.settings) { "mode $($state.settings.mode), ownScreen $($state.settings.ownScreen), keys $(@($state.settings.adminKeys).Count)" } else { 'none' })
      Undo = Test-Path -LiteralPath "$data\install-undo.json"
      Files = (@(Get-ChildItem -LiteralPath $data -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object) -join ',')
    }
  }
}
function Show($what, $look) {
  Write-Host ("  [{0}] product {1}; sshd_config {2}; block: {3}; keys: {4}; sshd {5}, tvnserver {6}, screen {7}; vnc-password {8}; settings {9}; undo record {10}; files {11}" -f `
      $what, $look.Product, $look.SshdConfig, $look.Block, $look.Keys, $look.Sshd, $look.Tvn, $look.OwnScreen, $look.VncPassword, $look.Settings, $look.Undo, $look.Files)
}
# msiexec on the VM as the test account (an administrator, elevated): its exit code; the log is kept there.
function Invoke-Msi([string]$Arguments, [string]$Log) {
  Invoke-Command -Session $session -ArgumentList $Arguments, $Log {
    param($a, $log)
    $p = Start-Process msiexec.exe -ArgumentList "$a /qn REBOOT=ReallySuppress /l*v `"C:\zshost-msi\logs\$log`"" -Wait -PassThru
    $p.ExitCode
  }
}
# Lines of a log on the VM that match [Pattern].
function Get-LogLines([string]$Log, [string]$Pattern) {
  Invoke-Command -Session $session -ArgumentList $Log, $Pattern {
    param($log, $pattern)
    @(Get-Content "C:\zshost-msi\logs\$log" -Encoding Unicode -ErrorAction SilentlyContinue | Where-Object { $_ -match $pattern } |
        ForEach-Object { $_.Trim() }) -join "`n"
  }
}

try {
  # The VM as it is kept for these tests: no Host, sshd running. What an earlier run left goes first.
  Invoke-Command -Session $session {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
      Where-Object { "$($_.PSObject.Properties['DisplayName'].Value)" -eq 'ZestSSH Host' } |
      ForEach-Object { Start-Process msiexec.exe -ArgumentList "/x $($_.PSChildName) /qn REBOOT=ReallySuppress" -Wait }
    Unregister-ScheduledTask -TaskName 'ZestSSH Host MSI test standard account' -Confirm:$false -ErrorAction SilentlyContinue
    if (Test-Path C:\zshost-msi) { Remove-Item C:\zshost-msi -Recurse -Force }
    New-Item -ItemType Directory C:\zshost-msi\logs -Force | Out-Null
    # (LOCAL SERVICE writes its own log and results here.)
    icacls C:\zshost-msi\logs /grant '*S-1-5-19:(OI)(CI)M' | Out-Null
  }
  foreach ($m in $msi.Values) { Copy-Item -ToSession $session -Path $m -Destination C:\zshost-msi\ }
  $base = Get-Look
  Show 'before' $base

  # 1. A first install, with an admin key, SSH passwords off (a block in sshd_config) and the Host's own
  # screen server.
  $code = Invoke-Msi "/i C:\zshost-msi\ZestSSH-Host-0.1.0.msi ADMINKEYS=`"$keyA`" KEYSONLY=1 OWNSCREEN=1" 'install.log'
  $l1 = Get-Look; Show 'installed 0.1.0' $l1
  Check '1. a first install by an administrator: the block in sshd_config, key A, TightVNC and the screen server running, settings kept, no undo record left' `
    ($code -eq 0 -and $l1.Product -like '0.1.0 *' -and $l1.Block -match 'PasswordAuthentication no' -and $l1.Keys -eq 'msi-test-A' -and $l1.Tvn -like 'Running/*' -and $l1.OwnScreen -like 'Running/*' -and $l1.Settings -eq 'mode unattended, ownScreen True, keys 1' -and -not $l1.Undo) "exit $code"
  Check '1. repair and modify are not offered in Programs and Features' ($l1.NoRepair -eq 1 -and $l1.NoModify -eq 1) "NoRepair $($l1.NoRepair), NoModify $($l1.NoModify)"

  # 2. A repair by an administrator (what Programs and Features' Repair does, msiexec /fa): the script does
  # not run, nothing of the configuration changes, every service still runs.
  $code = Invoke-Msi "/fa $($l1.Code)" 'repair-admin.log'
  $l2 = Get-Look; Show 'repaired by an administrator' $l2
  $skip = Get-LogLines 'repair-admin.log' 'Skipping action: ZestHost(Install|Rollback|Commit)|Doing action: ZestHost(Install|Rollback)\b'
  Check '2. a repair by an administrator: the script does not run (its actions skipped), nothing changes, the services run' `
    ($code -in 0, 3010 -and $skip -match 'Skipping action: ZestHostInstall' -and $skip -notmatch 'Doing action: ZestHostInstall' -and $l2.SshdConfig -eq $l1.SshdConfig -and $l2.Keys -eq $l1.Keys -and $l2.VncPassword -eq $l1.VncPassword -and $l2.State -eq $l1.State -and $l2.Tvn -like 'Running/*' -and $l2.OwnScreen -like 'Running/*') "exit $code; $($skip -replace "`n", '; ')"

  # 2b. The same with settings, as msiexec takes them on a repair (/i with REINSTALL=ALL: /f takes none), by
  # an administrator: still the script does not run, so even an administrator's settings change nothing
  # that way (installing again, or an upgrade, is the way to change them).
  $cfgAdmin = 'C:\zshost-msi\admin-config.json'
  Invoke-Command -Session $session -ArgumentList $cfgAdmin, $keyEvil { param($p, $k) Set-Content -Path $p -Value ('{"adminKeys": ["' + $k + '"]}') -Encoding ASCII }
  $code = Invoke-Msi "/i $($l1.Code) REINSTALL=ALL REINSTALLMODE=amus ADMINKEYS=`"$keyEvil`" CONFIG=`"$cfgAdmin`" OWNSCREEN=0" 'reinstall-admin.log'
  $l2b = Get-Look; Show 'reinstalled by an administrator with settings' $l2b
  $lines = Get-LogLines 'reinstall-admin.log' 'Skipping action: ZestHostInstall|Doing action: ZestHostInstall\b|MSI \(s\).*Command Line:'
  Check '2b. a repair with settings (REINSTALL=ALL ADMINKEYS=... CONFIG=...) by an administrator: the script does not run, nothing changes' `
    ($code -in 0, 3010 -and $lines -match 'Skipping action: ZestHostInstall' -and $lines -notmatch 'Doing action: ZestHostInstall' -and $l2b.Keys -eq $l1.Keys -and $l2b.SshdConfig -eq $l1.SshdConfig -and $l2b.VncPassword -eq $l1.VncPassword -and $l2b.State -eq $l1.State -and $l2b.OwnScreen -like 'Running/*') "exit $code; $($lines -replace "`n", '; ')"

  # 3. Repairs by a standard account (-StandardAccount), with settings of its own: its key, a settings file
  # it owns, and an ADMINKEYS that breaks out of its quotes to add -TightVncDir; as /fa and as /i with
  # REINSTALL=ALL (the form that passes properties). None of its settings may reach the elevated install
  # (none is a secure property), and the script must not run. It signs in to the VM by PowerShell Direct (an
  # interactive sign-in of its own, not elevated: a scheduled task's batch sign-in cannot reach Windows
  # Installer, 1601).
  if (-not $StandardAccount) {
    Write-Host 'SKIP  3. repairs by a standard account: no -StandardAccount given (the VM has none; one is made only with the owner''s say)'
  } else {
    Invoke-Command -Session $session -ArgumentList $StandardAccount { param($s) icacls C:\zshost-msi\logs /grant "${s}:(OI)(CI)M" | Out-Null }
    $stdSecure = ConvertTo-SecureString ((Get-Content $StandardPasswordFile -Raw).Trim()) -AsPlainText -Force
    $stdSession = New-PSSession -VMName $VmName -Credential (New-Object System.Management.Automation.PSCredential(".\$StandardAccount", $stdSecure))
    try {
      $std = Invoke-Command -Session $stdSession -ArgumentList $l1.Code, $keyEvil {
        param($code, $evil)
        $dir = Join-Path $env:TEMP 'zshost-std'
        New-Item -ItemType Directory $dir -Force | Out-Null
        $cfg = Join-Path $dir 'mine.json'
        Set-Content -Path $cfg -Value ('{"adminKeys": ["' + $evil + '"], "ownScreen": 0, "mode": "attended"}') -Encoding ASCII
        $who = (& whoami.exe) + '; admin=' + ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators') +
          '; ' + (((& whoami.exe /groups) | Where-Object { $_ -match 'Mandatory Label' }) -replace '\s+', ' ').Trim() + '; the file owned by ' + (Get-Acl $cfg).Owner
        $props = 'ADMINKEYS="' + $evil + '"" -TightVncDir ""C:\zshost-msi\logs" CONFIG="' + $cfg + '" ADMINKEYSFILE="' + $cfg + '" OWNSCREEN=0 MODE=attended'
        $p1 = Start-Process msiexec.exe -ArgumentList ("/fa $code /qn REBOOT=ReallySuppress /l*v `"C:\zshost-msi\logs\repair-standard.log`" " + $props) -Wait -PassThru
        $p2 = Start-Process msiexec.exe -ArgumentList ("/i $code REINSTALL=ALL REINSTALLMODE=amus /qn REBOOT=ReallySuppress /l*v `"C:\zshost-msi\logs\reinstall-standard.log`" " + $props) -Wait -PassThru
        "$who; /fa exit $($p1.ExitCode); /i REINSTALL=ALL exit $($p2.ExitCode)"
      }
    } finally { Remove-PSSession $stdSession }
    $l3 = Get-Look; Show 'after the standard account''s repairs' $l3
    $pattern = 'Skipping action: ZestHost(Install|Rollback|Commit)|Doing action: ZestHostInstall\b|Ignoring disallowed property|Property\(S\): (AdminUser|RestrictedUserControl|ADMINKEYS|CONFIG|ADMINKEYSFILE|MODE|OWNSCREEN|LogonUser) |MSI \(s\).*Command Line:|MSI \(c\).*Command Line:|MainEngineThread is returning'
    $fa = Get-LogLines 'repair-standard.log' $pattern
    $re = Get-LogLines 'reinstall-standard.log' $pattern
    Write-Host "  [the standard account's /fa, its log] $($fa -replace "`n", ' | ')"
    Write-Host "  [the standard account's /i REINSTALL=ALL, its log] $($re -replace "`n", ' | ')"
    Check '3. two repairs by a standard account, with its own key, its own settings file and an argument broken out of its quotes: none of its settings reaches the install, the script does not run, nothing changes' `
      ($std -match 'admin=False' -and $std -match '/fa exit (0|3010); /i REINSTALL=ALL exit (0|3010)' -and $fa -match 'Skipping action: ZestHostInstall' -and $re -match 'Skipping action: ZestHostInstall' -and "$fa $re" -notmatch 'Doing action: ZestHostInstall' -and $re -match 'RestrictedUserControl = 1' -and $re -notmatch 'Property\(S\): (ADMINKEYS|CONFIG|ADMINKEYSFILE) ' -and $re -match 'Property\(S\): MODE = unattended' -and $l3.Keys -eq $l1.Keys -and $l3.SshdConfig -eq $l1.SshdConfig -and $l3.VncPassword -eq $l1.VncPassword -and $l3.State -eq $l1.State -and $l3.Tvn -like 'Running/*' -and $l3.OwnScreen -like 'Running/*') `
      "$std"
  }

  # 4. A major upgrade with no settings (Windows Installer keeps none): the Host keeps the ones it was
  # installed with last.
  $code = Invoke-Msi '/i C:\zshost-msi\ZestSSH-Host-0.1.1.msi' 'upgrade-bare.log'
  $l4 = Get-Look; Show 'upgraded to 0.1.1 with no settings' $l4
  $said = Get-LogLines 'upgrade-bare.log' 'installed with last'
  Check '4. an upgrade with no settings keeps the ones it had (key A, the screen server), and the script ran' `
    ($code -in 0, 3010 -and $l4.Product -like '0.1.1 *' -and $l4.Keys -eq 'msi-test-A' -and $l4.Block -eq $l1.Block -and $l4.OwnScreen -like 'Running/*' -and $l4.Tvn -like 'Running/*' -and $l4.Settings -eq $l1.Settings -and $l4.VncPassword -ne $l1.VncPassword -and -not $l4.Undo) "exit $code"

  # 5. A failed upgrade, after the script ran with other settings (key B, no screen server): rolled back,
  # the Host as it was before the upgrade.
  $code = Invoke-Msi "/i C:\zshost-msi\ZestSSH-Host-0.1.2-TEST-ROLLBACK.msi ADMINKEYS=`"$keyB`" OWNSCREEN=0 WIXFAILWHENDEFERRED=1" 'upgrade-failed.log'
  $l5 = Get-Look; Show 'after a failed upgrade' $l5
  $ran = Get-LogLines 'upgrade-failed.log' 'Doing action: ZestHostInstall\b|Executing op: CustomActionRollback\(Action=ZestHostRollback|Wix4FailWhenDeferred'
  $hostLog = Invoke-Command -Session $session { @(Get-Content 'C:\ProgramData\ZestSSH Host\host.log' -Tail 30 | Where-Object { $_ -match 'Rollback' }) -join ' | ' }
  Check '5. a failed upgrade (after the script ran with key B and no screen server) is rolled back to the Host as it was: 0.1.1, key A alone, the same sshd_config, VNC password and state, the screen server running' `
    ($code -ne 0 -and $l5.Product -eq $l4.Product -and $l5.Keys -eq 'msi-test-A' -and $l5.SshdConfig -eq $l4.SshdConfig -and $l5.VncPassword -eq $l4.VncPassword -and $l5.State -eq $l4.State -and $l5.OwnScreen -like 'Running/*' -and $l5.Tvn -like 'Running/*' -and -not $l5.Undo -and $hostLog -match 'put back as it was' -and $hostLog -match 'Rollback done') `
    "exit $code; host.log: $hostLog"

  # 6. A failed upgrade where the script itself refuses (a key that is not one): nothing to undo, the Host
  # as it was.
  $code = Invoke-Msi '/i C:\zshost-msi\ZestSSH-Host-0.1.2-TEST-ROLLBACK.msi ADMINKEYS="not-a-key"' 'upgrade-refused.log'
  $l6 = Get-Look; Show 'after an upgrade the script refused' $l6
  Check '6. an upgrade the script refuses (not a key) leaves the Host as it was' `
    ($code -ne 0 -and $l6.Product -eq $l4.Product -and $l6.Keys -eq 'msi-test-A' -and $l6.SshdConfig -eq $l4.SshdConfig -and $l6.VncPassword -eq $l4.VncPassword -and $l6.OwnScreen -like 'Running/*' -and $l6.Tvn -like 'Running/*') "exit $code"

  # 7. A major upgrade with settings: key B added, the screen server off.
  $code = Invoke-Msi "/i C:\zshost-msi\ZestSSH-Host-0.1.2-TEST-ROLLBACK.msi ADMINKEYS=`"$keyB`" OWNSCREEN=0" 'upgrade-settings.log'
  $l7 = Get-Look; Show 'upgraded to 0.1.2 with settings' $l7
  Check '7. an upgrade with settings takes them: key B added (key A, added by the Host before, stays), the screen server gone, TightVNC running' `
    ($code -in 0, 3010 -and $l7.Product -like '0.1.2 *' -and $l7.Keys -eq 'msi-test-A,msi-test-B' -and $l7.OwnScreen -eq 'none' -and $l7.Tvn -like 'Running/*' -and $l7.Settings -eq 'mode unattended, ownScreen False, keys 1' -and -not $l7.Undo) "exit $code"

  # 8. Uninstall: back to the VM as it was before the first install.
  $code = Invoke-Msi "/x $($l7.Code)" 'uninstall.log'
  $l8 = Get-Look; Show 'uninstalled' $l8
  Check '8. uninstalled: sshd_config and the keys as before the first install, no TightVNC or screen server, sshd as it was, only the log left' `
    ($code -in 0, 3010 -and $l8.Product -eq 'none' -and $l8.SshdConfig -eq $base.SshdConfig -and $l8.Keys -eq $base.Keys -and $l8.Tvn -eq 'none' -and $l8.OwnScreen -eq 'none' -and $l8.Sshd -eq $base.Sshd -and $l8.Files -eq 'host.log') "exit $code; files $($l8.Files)"

  # 9. A failed first install, after the script ran: the VM as it was before it (the Host was not there).
  $code = Invoke-Msi "/i C:\zshost-msi\ZestSSH-Host-0.1.2-TEST-ROLLBACK.msi ADMINKEYS=`"$keyA`" OWNSCREEN=1 WIXFAILWHENDEFERRED=1" 'install-failed.log'
  $l9 = Get-Look; Show 'after a failed first install' $l9
  $hostLog = Invoke-Command -Session $session { @(Get-Content 'C:\ProgramData\ZestSSH Host\host.log' -Tail 30 | Where-Object { $_ -match 'Rollback' }) -join ' | ' }
  Check '9. a failed first install (after the script ran) leaves the VM as it was: sshd_config and keys as before, no TightVNC, screen server, state or undo record' `
    ($code -ne 0 -and $l9.Product -eq 'none' -and $l9.SshdConfig -eq $base.SshdConfig -and $l9.Keys -eq $base.Keys -and $l9.Tvn -eq 'none' -and $l9.OwnScreen -eq 'none' -and $l9.Sshd -eq $base.Sshd -and $l9.Files -eq 'host.log' -and $hostLog -match 'was not here before it' -and $hostLog -match 'Rollback done') `
    "exit $code; host.log: $hostLog"
} finally {
  # The VM as it was: no Host, the test's folder gone (its logs read first where a check failed).
  Invoke-Command -Session $session {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
      Where-Object { "$($_.PSObject.Properties['DisplayName'].Value)" -eq 'ZestSSH Host' } |
      ForEach-Object { Start-Process msiexec.exe -ArgumentList "/x $($_.PSChildName) /qn REBOOT=ReallySuppress" -Wait }
    Unregister-ScheduledTask -TaskName 'ZestSSH Host MSI test standard account' -Confirm:$false -ErrorAction SilentlyContinue
  }
  if (@($results | Where-Object { -not $_.Ok }).Count -eq 0) { Invoke-Command -Session $session { Remove-Item C:\zshost-msi -Recurse -Force -ErrorAction SilentlyContinue } }
  else { Write-Host 'Kept on the VM for a look: C:\zshost-msi\logs' }
  Remove-PSSession $session
}
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} checks, {1} failed" -f $results.Count, $failed)
exit $failed
