<#
  The Windows Host's own screen server (version B) as the Host's script installs it, on a Hyper-V test VM:
  installed with -OwnScreen 1 (its program in a folder of Program Files, as the MSI puts it), a service of
  its own as SYSTEM, named in host.json; refused where its program sits in a folder others may change. With
  the test account's own disconnected session put on the console (as SYSTEM, nothing typed), the server
  writes its connect file for administrators and SYSTEM alone and listens on 127.0.0.1 only; then the whole
  way as ZestSSH goes it, inside the VM: the file read by an SSH session signed in with the Host's admin key,
  an SSH tunnel to the port, the viewer (host/rdp's probe_client) held to the file's certificate and giving
  its secret, which is then used up. Uninstalled, nothing of it is left. Never this PC's own Windows.

  .\test_windows_host_own_screen_vm.ps1 -VmName ZestSSH-WinSrv2025 -Account zestlive -PasswordFile <the test account's password file> `
     -TightVncDir <folder with tvnserver.exe> -Exe <zestssh-host-rdp.exe> -Client <probe_client.exe>
  The password file is read into a credential and never printed. The account must have a session (signed in
  once and disconnected), as the split test (test_rdp_split_vm.ps1) needs too.
#>
param(
  [Parameter(Mandatory)] [string]$VmName,
  [Parameter(Mandatory)] [string]$Account,
  [Parameter(Mandatory)] [string]$PasswordFile,
  [Parameter(Mandatory)] [string]$TightVncDir,
  [Parameter(Mandatory)] [string]$Exe,
  [Parameter(Mandatory)] [string]$Client,
  [string]$Script = (Join-Path $PSScriptRoot '..\..\host\windows\ZestSSHHost.ps1'),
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
  # Where the MSI puts it (Program Files: administrators only), and once more where it must be refused.
  Copy-Item -ToSession $session -Path (Resolve-Path $Exe).Path -Destination 'C:\Program Files\ZestSSH Host test\zestssh-host-rdp.exe'
  Copy-Item -ToSession $session -Path (Resolve-Path $Exe).Path -Destination 'C:\zshost-test\zestssh-host-rdp.exe'
  Copy-Item -ToSession $session -Path (Resolve-Path $Client).Path -Destination 'C:\zshost-test\probe_client.exe'

  $run = Invoke-Command -Session $session -ArgumentList $Account, ([bool]$KeepSession) {
    param($account, $keep)
    $ErrorActionPreference = 'Stop'
    $out = [ordered]@{}
    $dir = 'C:\zshost-test'
    $data = Join-Path $env:ProgramData 'ZestSSH Host'
    $connect = Join-Path $data 'rdp-connect.json'
    $hostScript = Join-Path $dir 'ZestSSHHost.ps1'
    $good = 'C:\Program Files\ZestSSH Host test\zestssh-host-rdp.exe'
    function Run-AsSystem([string]$name, [string]$execute, [string]$arguments, [int]$seconds) {
      $a = New-ScheduledTaskAction -Execute $execute -Argument $arguments
      $p = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
      Register-ScheduledTask -TaskName $name -Action $a -Principal $p -Force | Out-Null
      Start-ScheduledTask -TaskName $name
      $end = (Get-Date).AddSeconds($seconds)
      do { Start-Sleep -Milliseconds 300 } while ((Get-ScheduledTask -TaskName $name).State -eq 'Running' -and (Get-Date) -lt $end)
      Unregister-ScheduledTask -TaskName $name -Confirm:$false
    }
    # A throwaway admin key, given to the Host's install as an administrator's.
    $key = Join-Path $dir 'admin'
    & ssh-keygen.exe -q -t ed25519 -N '""' -C 'zestssh-host-own-screen-test' -f $key 2>$null | Out-Null
    if (-not (Test-Path $key)) { & ssh-keygen.exe -q -t ed25519 -N '' -C 'zestssh-host-own-screen-test' -f $key 2>$null | Out-Null }
    icacls $key /inheritance:r /grant:r "$($env:USERNAME):(R)" | Out-Null
    $pub = (Get-Content "$key.pub" -Raw).Trim()

    # 1. Refused: its program in a folder that is not administrators' alone.
    $out.refused = try { & $hostScript -Action Install -AdminKeys $pub -OwnScreen 1 -OwnScreenExe (Join-Path $dir 'zestssh-host-rdp.exe') -TightVncDir (Join-Path $dir 'TightVNC') -FirewallProfiles Any | Out-Null; 'installed' } catch { "$($_.Exception.Message)" }
    $out.refusedService = [bool](Get-Service ZestSSHHostScreen -ErrorAction SilentlyContinue)
    # Refused before anything changed: no firewall rule, no key added, no TightVNC service.
    $keysFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    $out.refusedLeft = (@(
        $(if (Get-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -ErrorAction SilentlyContinue) { 'firewall rule' }),
        $(if ((Test-Path $keysFile) -and (Select-String -Path $keysFile -SimpleMatch $pub -Quiet)) { 'the admin key' }),
        $(if (Get-Service tvnserver -ErrorAction SilentlyContinue) { 'tvnserver' })
      ) | Where-Object { $_ }) -join ', '

    # 2. Installed from Program Files.
    $out.install = try { & $hostScript -Action Install -AdminKeys $pub -OwnScreen 1 -OwnScreenExe $good -TightVncDir (Join-Path $dir 'TightVNC') -FirewallProfiles Any | Out-Null; 'installed' } catch { "refused: $($_.Exception.Message)" }
    $svc = Get-CimInstance Win32_Service -Filter "Name='ZestSSHHostScreen'"
    $out.service = if ($svc) { "$($svc.State); $($svc.StartMode); $($svc.StartName)" } else { 'none' }
    $out.servicePath = if ($svc) { "$($svc.PathName)" } else { '' }
    $hj = try { Get-Content (Join-Path $data 'host.json') -Raw | ConvertFrom-Json } catch { $null }
    $out.hostJson = if ($hj) { (@($hj.screens | ForEach-Object { "$($_.kind)@$($_.host):$($_.port)" }) -join ', ') } else { 'none' }
    $out.hostJsonHasNoSecretOfIt = if ($hj) { -not [bool](@($hj.screens | Where-Object { $_.kind -eq 'zestssh-rdp' -and $_.PSObject.Properties['secret'] })) } else { $false }

    # 3. Someone at the console (the account's own session, as SYSTEM; nothing typed): the server starts.
    $mine = (& query.exe user 2>&1 | Where-Object { $_ -match "^[ >]$account\s" }) -split '\s+' | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1
    $out.sessionId = $mine
    $tunnel = $null
    try {
      if ($mine) { Run-AsSystem 'ZestSSH Host own screen test attach' "$env:WINDIR\System32\tscon.exe" "$mine /dest:console" 20 }
      $end = (Get-Date).AddSeconds(40)
      do { Start-Sleep -Milliseconds 500 } while (-not (Test-Path $connect) -and (Get-Date) -lt $end)
      $out.connectFile = Test-Path $connect
      if (Test-Path $connect) {
        $acl = Get-Acl $connect
        $out.connectRights = (@($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique) -join ',') + $(if ($acl.AreAccessRulesProtected) { ' protected' } else { ' inheriting' })
        Start-Sleep -Seconds 2
        $out.listening = (@(Get-NetTCPConnection -State Listen -LocalPort 3390 -ErrorAction SilentlyContinue | ForEach-Object { "$($_.LocalAddress)" } | Sort-Object -Unique) -join ',')
        # 4. The whole way through SSH, as ZestSSH goes it.
        $ssh = @('-i', $key, '-o', 'BatchMode=yes', '-o', "UserKnownHostsFile=$dir\known_hosts", '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=10')
        function Read-Connect {
          $ro = Join-Path $dir 'read.out'
          # (One argument holding the command with its quotes, escaped for Windows' command line: the path
          # has a space. ZestSSH sends its command over the SSH channel as one string, as it is.)
          $command = '"type \"' + $connect + '\""'
          $p = Start-Process ssh.exe -ArgumentList ($ssh + @("$account@127.0.0.1", $command)) -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $ro -RedirectStandardError (Join-Path $dir 'read.err')
          $j = try { (Get-Content $ro -Raw) | ConvertFrom-Json } catch { $null }
          return [pscustomobject]@{ exit = $p.ExitCode; json = $j; error = "$(Get-Content (Join-Path $dir 'read.err') -Raw -ErrorAction SilentlyContinue)".Trim() }
        }
        $first = Read-Connect
        $out.sshRead = "exit $($first.exit); port $($first.json.port); fingerprint $("$($first.json.certificateSha256)".Length) hex; secret $("$($first.json.secret)".Length) hex"
        $out.sshReadError = $first.error
        if ($first.json) {
          $tunnel = Start-Process ssh.exe -ArgumentList ($ssh + @('-N', '-L', "127.0.0.1:41790:127.0.0.1:$($first.json.port)", "$account@127.0.0.1")) -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $dir 'tunnel.err')
          Start-Sleep -Seconds 4
          $secretFile = Join-Path $dir 'secret.txt'
          Set-Content -Path $secretFile -Value "$($first.json.secret)" -Encoding ASCII
          $o = Join-Path $dir 'viewer.out'; $e = Join-Path $dir 'viewer.err'
          $c = Start-Process (Join-Path $dir 'probe_client.exe') -ArgumentList @('127.0.0.1:41790', "$($first.json.certificateSha256)", "`"$secretFile`"") -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $o -RedirectStandardError $e
          $out.viewer = "exit $($c.ExitCode)`n" + (Get-Content $o -Raw -ErrorAction SilentlyContinue) + (Get-Content $e -Raw -ErrorAction SilentlyContinue)
          Remove-Item $secretFile -Force
          Start-Sleep -Seconds 1
          $second = Read-Connect
          $out.secretChanged = ($second.json -and "$($second.json.secret)".Length -eq 64 -and "$($second.json.secret)" -ne "$($first.json.secret)")
          $out.sameCertificate = ($second.json -and "$($second.json.certificateSha256)" -eq "$($first.json.certificateSha256)")
        }
      }
    } finally {
      if ($tunnel -and -not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -Force -ErrorAction SilentlyContinue }
      if ($mine -and -not $keep) { Run-AsSystem 'ZestSSH Host own screen test detach' "$env:WINDIR\System32\tsdiscon.exe" "$mine" 20 }
    }

    # 5. Uninstalled: nothing of it left.
    $out.uninstall = try { & $hostScript -Action Uninstall -TightVncDir (Join-Path $dir 'TightVNC') | Out-Null; 'done' } catch { "failed: $($_.Exception.Message)" }
    Start-Sleep -Seconds 2
    $out.serviceAfter = [bool](Get-Service ZestSSHHostScreen -ErrorAction SilentlyContinue)
    $out.processesAfter = @(Get-Process zestssh-host-rdp -ErrorAction SilentlyContinue).Count
    $out.filesAfter = (@($connect, "$connect.log", (Join-Path $data 'host.json') | Where-Object { Test-Path $_ }) -join ', ')
    $out.listeningAfter = (@(Get-NetTCPConnection -State Listen -LocalPort 3390 -ErrorAction SilentlyContinue).Count)
    $out.keyAfter = (Test-Path $keysFile) -and (Select-String -Path $keysFile -SimpleMatch $pub -Quiet)
    Remove-Item $key, "$key.pub", (Join-Path $dir 'known_hosts') -Force -ErrorAction SilentlyContinue
    [pscustomobject]$out
  }

  Check 'refused where its program sits in a folder others may change, and no service is left' ("$($run.refused)" -match 'may be changed by' -and -not $run.refusedService) "$($run.refused)"
  Check 'refused before anything changed: no firewall rule, admin key or VNC service of it' ("$($run.refusedLeft)" -eq '') "$($run.refusedLeft)"
  Check 'installed from Program Files' ("$($run.install)" -eq 'installed') "$($run.install)"
  Check 'a service of its own, running, automatic, as SYSTEM' ("$($run.service)" -eq 'Running; Auto; LocalSystem') "$($run.service)"
  Check 'the service runs winservice on 3390 with the connect file in the data folder' ("$($run.servicePath)" -match 'zestssh-host-rdp\.exe" winservice 3390 "C:\\ProgramData\\ZestSSH Host\\rdp-connect\.json"') "$($run.servicePath)"
  Check 'host.json names it beside VNC, with its port and nothing else of it' ("$($run.hostJson)" -match 'zestssh-rdp@127\.0\.0\.1:3390' -and $run.hostJsonHasNoSecretOfIt) "$($run.hostJson)"
  Check 'the test account has a session to put on the console' ([bool]$run.sessionId) "session $($run.sessionId)"
  Check 'someone at the console: the connect file is written' ([bool]$run.connectFile) ''
  Check 'the connect file is for administrators and SYSTEM alone' ("$($run.connectRights)" -eq 'S-1-5-18,S-1-5-32-544 protected') "$($run.connectRights)"
  Check 'it listens on 127.0.0.1 alone' ("$($run.listening)" -eq '127.0.0.1') "$($run.listening)"
  Check 'the connect file read through SSH: a port, 64 hex, 64 hex' ("$($run.sshRead)" -match '^exit 0; port 3390; fingerprint 64 hex; secret 64 hex$') "$($run.sshRead) $($run.sshReadError)"
  $viewer = "$($run.viewer)"
  Check 'through an SSH tunnel, held to its certificate and giving its secret, the viewer is sent the screen' ($viewer -match '^exit 0' -and $viewer -match 'pictures: [1-9]') (($viewer -replace '\s+', ' ').Trim())
  Check 'the secret is used up: the file holds the next one, the certificate the same' ($run.secretChanged -and $run.sameCertificate) "changed $($run.secretChanged), same certificate $($run.sameCertificate)"
  Check 'uninstalled: the admin key it was given is gone' (-not $run.keyAfter) "$($run.keyAfter)"
  Check 'uninstalled: no service, no process, no file, nothing listening' ("$($run.uninstall)" -eq 'done' -and -not $run.serviceAfter -and $run.processesAfter -eq 0 -and "$($run.filesAfter)" -eq '' -and $run.listeningAfter -eq 0) "service $($run.serviceAfter), processes $($run.processesAfter), files '$($run.filesAfter)', listening $($run.listeningAfter)"
} finally {
  try {
    Invoke-Command -Session $session {
      Remove-Item C:\zshost-test -Recurse -Force -ErrorAction SilentlyContinue
      Remove-Item 'C:\Program Files\ZestSSH Host test' -Recurse -Force -ErrorAction SilentlyContinue
    }
  } catch { }
  Remove-PSSession $session
}
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} checks, {1} failed" -f $results.Count, $failed)
exit $failed
