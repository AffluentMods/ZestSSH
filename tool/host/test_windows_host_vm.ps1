<#
  The Windows Host (5.0, step 6.1) on a Hyper-V test VM, end to end: install with a throwaway admin key,
  then from this PC open the screen through SSH only (an SSH tunnel to 127.0.0.1:5900 in the VM, the RFB
  handshake, VNC authentication with the password read through SSH, ServerInit), check that nothing but
  sshd answers from the network, then uninstall and check what is left. Never this PC's own Windows.

  .\test_windows_host_vm.ps1 -VmName ZestSSH-WinSrv2025 -Account zestlive -PasswordFile <the test account's password file> -TightVncDir <folder with tvnserver.exe>
  The password file is read into a credential and never printed.
#>
param(
  [Parameter(Mandatory)] [string]$VmName,
  [Parameter(Mandatory)] [string]$Account,
  [Parameter(Mandatory)] [string]$PasswordFile,
  [Parameter(Mandatory)] [string]$TightVncDir,
  [string]$Script = (Join-Path $PSScriptRoot '..\..\host\windows\ZestSSHHost.ps1'),
  [ValidateSet('unattended', 'attended')] [string]$Mode = 'unattended',
  # The test VM's network is Public (Hyper-V's Default Switch): SSH is let in from it for the test.
  [string]$FirewallProfiles = 'Any',
  # The team CA instead of an admin key: a throwaway CA signs the key for principal zest-admin, the Host
  # takes the CA alone, with SSH passwords off.
  [switch]$Ca,
  # The security pass, S5: sshd stopped (Manual) before the install, as on a computer that ran no SSH
  # server: the Host starts it with passwords off, and uninstalling stops it again.
  [switch]$SshdWasStopped,
  [switch]$KeepInstalled
)
$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
  $results.Add([pscustomobject]@{ Check = $Name; Ok = $Ok; Detail = $Detail })
  Write-Host ('{0}  {1}  {2}' -f ($(if ($Ok) { 'PASS' } else { 'FAIL' })), $Name, $Detail)
}

$secure = ConvertTo-SecureString ((Get-Content $PasswordFile -Raw).Trim()) -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential(".\$Account", $secure)
$session = New-PSSession -VMName $VmName -Credential $cred
$ip = @((Get-VMNetworkAdapter -VMName $VmName).IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' })[0]
Write-Host "VM $VmName at $ip"

# A throwaway admin key for this run.
$work = Join-Path $env:TEMP ("zshost-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
$key = Join-Path $work 'admin'
& ssh-keygen -q -t ed25519 -N '""' -C 'zestssh-host-test' -f $key | Out-Null
if (-not (Test-Path $key)) { & ssh-keygen -q -t ed25519 -N '' -C 'zestssh-host-test' -f $key | Out-Null }
$pub = (Get-Content "$key.pub" -Raw).Trim()
$caPub = ''
if ($Ca) {
  $caKey = Join-Path $work 'ca'
  & ssh-keygen -q -t ed25519 -N '""' -C 'zestssh-host-test-ca' -f $caKey | Out-Null
  if (-not (Test-Path $caKey)) { & ssh-keygen -q -t ed25519 -N '' -C 'zestssh-host-test-ca' -f $caKey | Out-Null }
  & ssh-keygen -q -s $caKey -I 'zestssh-host-test' -n 'zest-admin' -V '+1h' "$key.pub" | Out-Null
  $caPub = (Get-Content "$caKey.pub" -Raw).Trim()
}
# OpenSSH on Windows refuses a private key others can read.
icacls $key /inheritance:r /grant:r "$($env:USERNAME):(R)" | Out-Null
$knownHosts = Join-Path $work 'known_hosts'
$sshBase = @('-i', $key, '-o', 'BatchMode=yes', '-o', "UserKnownHostsFile=$knownHosts", '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=15')

try {
  Invoke-Command -Session $session {
    # What an earlier run left (one stopped halfway): undone first, its files then free to go.
    if (Test-Path C:\zshost-test\ZestSSHHost.ps1) {
      try { & C:\zshost-test\ZestSSHHost.ps1 -Action Uninstall -TightVncDir C:\zshost-test\TightVNC | Out-Null } catch { }
    }
    Remove-Item C:\zshost-test -Recurse -Force -ErrorAction SilentlyContinue
    Get-ChildItem 'C:\ProgramData' -Directory -Filter 'ZestSSH Host.untrusted-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force
    New-Item -ItemType Directory C:\zshost-test\TightVNC -Force | Out-Null
  }
  Copy-Item -ToSession $session -Path $Script -Destination C:\zshost-test\ZestSSHHost.ps1
  Get-ChildItem $TightVncDir -File | Where-Object { $_.Name -in 'tvnserver.exe', 'sas.dll', 'screenhooks32.dll', 'screenhooks64.dll', 'hookldr.exe', 'LICENSE.txt' } |
    ForEach-Object { Copy-Item -ToSession $session -Path $_.FullName -Destination C:\zshost-test\TightVNC\ }

  if ($SshdWasStopped) {
    Invoke-Command -Session $session { Stop-Service sshd -Force; Set-Service sshd -StartupType Manual }
  }

  # The security pass, S6: Remote Desktop listens on every network, and only Windows Firewall keeps it to
  # SSH. With the firewall off for this VM's network (Public) for the moment of the install, RDP=1 is
  # refused and nothing is changed; the firewall is on again at once whatever happens.
  $s6 = Invoke-Command -Session $session -ArgumentList $pub {
    param($pub)
    $ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
    $before = (Get-ItemProperty $ts).fDenyTSConnections
    Set-NetFirewallProfile -Profile Public -Enabled False
    try {
      $r = try { & C:\zshost-test\ZestSSHHost.ps1 -Action Install -AdminKeys $pub -Rdp 1 -TightVncDir C:\zshost-test\TightVNC; 'installed' } catch { "refused: $($_.Exception.Message)" }
    } finally {
      Set-NetFirewallProfile -Profile Public -Enabled True
    }
    $after = (Get-ItemProperty $ts).fDenyTSConnections
    # (Where it was taken, what it did is undone before the rest of the test.)
    if ($r -eq 'installed') { try { & C:\zshost-test\ZestSSHHost.ps1 -Action Uninstall -TightVncDir C:\zshost-test\TightVNC | Out-Null } catch { } }
    [pscustomobject]@{ Result = "$r"; Before = $before; After = $after; Firewall = "$((Get-NetFirewallProfile -Profile Public).Enabled)"; Service = [bool](Get-Service tvnserver -ErrorAction SilentlyContinue) }
  }
  Check 'S6: RDP=1 with the firewall off for a network is refused, and nothing is changed' `
    ($s6.Result -like 'refused:*firewall*' -and $s6.After -eq $s6.Before -and $s6.Firewall -eq 'True' -and -not $s6.Service) `
    "$($s6.Result.Substring(0, [Math]::Min(90, $s6.Result.Length))) / fDenyTSConnections $($s6.Before) then $($s6.After), firewall on again $($s6.Firewall)"

  # The security pass (S1, S2): another account was there first. At the Host's place, a folder the Users
  # group owns and may change, with a vnc-password in it held open (as that account's program would hold
  # it); and TightVNC's key, made with the rights a new key under HKLM\SOFTWARE gets (Users may read it),
  # opened for reading and kept open.
  $planted = Invoke-Command -Session $session {
    $d = 'C:\ProgramData\ZestSSH Host'
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
    New-Item -ItemType Directory -Path $d | Out-Null
    icacls $d /grant '*S-1-5-32-545:(OI)(CI)F' | Out-Null
    icacls $d /setowner '*S-1-5-32-545' | Out-Null
    $f = Join-Path $d 'vnc-password'
    [IO.File]::WriteAllText($f, 'planted!')
    $global:plantedHandle = New-Object IO.FileStream($f, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
    $k = 'HKLM:\SOFTWARE\TightVNC\Server'
    if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
    $global:heldKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\TightVNC\Server')
    (Get-Acl -LiteralPath $d).GetOwner([Security.Principal.SecurityIdentifier]).Value
  }
  Check 'planted: a folder the Users group owns, a file in it held open, a handle to the key' ($planted -eq 'S-1-5-32-545') "$planted"
  # While the planted file is held, the folder can be neither trusted nor moved aside: nothing is installed,
  # and nothing is written into it.
  $held = Invoke-Command -Session $session -ArgumentList $pub, $Mode, $FirewallProfiles {
    param($pub, $mode, $profiles)
    $r = try { & C:\zshost-test\ZestSSHHost.ps1 -Action Install -AdminKeys $pub -Mode $mode -FirewallProfiles $profiles -TightVncDir C:\zshost-test\TightVNC; 'installed' } catch { "refused: $($_.Exception.Message)" }
    $global:plantedHandle.Position = 0
    $buf = New-Object byte[] 64
    $n = $global:plantedHandle.Read($buf, 0, 64)
    $global:plantedHandle.Dispose()
    # (What it reads is never printed: it could be the screen's password.)
    $read = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
    [pscustomobject]@{ Result = "$r"; Planted = ($read -eq 'planted!'); Length = $n }
  }
  Check 'S1: a folder another account owns, held open: the install refuses it and writes nothing in it' ($held.Result -like 'refused:*is in use*' -and $held.Planted) "$($held.Result.Substring(0, [Math]::Min(90, $held.Result.Length))) / the held file still holds what was planted: $($held.Planted) ($($held.Length) bytes)"

  # Install (the planted folder no longer held: it is moved aside).
  $install = Invoke-Command -Session $session -ArgumentList $pub, $Mode, $FirewallProfiles, $caPub, $Account {
    param($pub, $mode, $profiles, $caPub, $account)
    try {
      if ($caPub) {
        & C:\zshost-test\ZestSSHHost.ps1 -Action Install -CaKey $caPub -Principals "zest-admin=$account" -KeysOnly 1 -Mode $mode -FirewallProfiles $profiles -TightVncDir C:\zshost-test\TightVNC
      } else {
        & C:\zshost-test\ZestSSHHost.ps1 -Action Install -AdminKeys $pub -Mode $mode -FirewallProfiles $profiles -TightVncDir C:\zshost-test\TightVNC
      }
      'ok'
    } catch { "error: $($_.Exception.Message)" }
  }
  Check 'install' ($install -contains 'ok') "$install"

  $inside = Invoke-Command -Session $session {
    $l = @(Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -in 22, 5900, 5800 } | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" })
    $acl = { param($p) @((Get-Acl $p).Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique) -join ',' }
    [pscustomobject]@{
      Listen = $l
      Sshd = [string](Get-Service sshd).Status
      Tvn = [string](Get-Service tvnserver).Status
      SecretAcl = & $acl 'C:\ProgramData\ZestSSH Host\vnc-password'
      KeysAcl = if (Test-Path 'C:\ProgramData\ssh\administrators_authorized_keys') { & $acl 'C:\ProgramData\ssh\administrators_authorized_keys' } else { 'none' }
      Query = (Get-ItemProperty 'HKLM:\SOFTWARE\TightVNC\Server').IpAccessControl
      HostJson = Get-Content 'C:\ProgramData\ZestSSH Host\host.json' -Raw
      # (Nothing from a pipeline crosses to this PC as an empty object, which is true: a string; '' for none
      # comes back as null.)
      Task = [string](Get-ScheduledTask -TaskName 'ZestSSH Host attend limit' -ErrorAction SilentlyContinue |
        ForEach-Object { '{0} | {1} | {2}' -f $_.Principal.UserId, $_.Actions[0].Arguments, $_.Triggers[0].Repetition.Interval })
      CopyAcl = if (Test-Path 'C:\ProgramData\ZestSSH Host\ZestSSHHost.ps1') { & $acl 'C:\ProgramData\ZestSSH Host\ZestSSHHost.ps1' } else { 'none' }
      Effective = (& (Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe') -T 2>$null | Where-Object { $_ -match '^(passwordauthentication|trustedusercakeys|authorizedprincipalsfile) ' }) -join '; '
      DirOwner = (Get-Acl 'C:\ProgramData\ZestSSH Host').GetOwner([Security.Principal.SecurityIdentifier]).Value
      DirAcl = & $acl 'C:\ProgramData\ZestSSH Host'
      # (Only the planted text is shown; anything else is never printed.)
      Aside = @(Get-ChildItem 'C:\ProgramData' -Directory -Filter 'ZestSSH Host.untrusted-*' | ForEach-Object {
          $t = Get-Content (Join-Path $_.FullName 'vnc-password') -Raw -ErrorAction SilentlyContinue
          if ($t -eq 'planted!') { $t } else { 'something else' } }) -join ','
      KeyAcl = @((Get-Acl 'HKLM:\SOFTWARE\TightVNC\Server').Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique) -join ','
      HeldKey = try { $v = $global:heldKey.GetValue('Password'); if ($null -eq $v) { 'nothing' } else { "read $(@($v).Count) bytes" } } catch { 'nothing' }
    }
  }
  Check "S1: the Host's folder is owned by Administrators and theirs and SYSTEM's alone; the planted one moved aside" `
    ($inside.DirOwner -eq 'S-1-5-32-544' -and $inside.DirAcl -eq 'S-1-5-18,S-1-5-32-544' -and $inside.Aside -eq 'planted!') "owner $($inside.DirOwner), $($inside.DirAcl), aside '$($inside.Aside)'"
  Check "S2: a handle to TightVNC's key opened before the install reads no password; the key is Administrators' and SYSTEM's alone" `
    ($inside.HeldKey -eq 'nothing' -and $inside.KeyAcl -eq 'S-1-5-18,S-1-5-32-544') "$($inside.HeldKey); $($inside.KeyAcl)"
  if ($SshdWasStopped) {
    Check 'S5: the Host started sshd, so passwords are off (keys only by default)' ($inside.Effective -match 'passwordauthentication no') $inside.Effective
  } elseif (-not $Ca) {
    Check 'S5: sshd ran before, so passwords are as they were' ($inside.Effective -match 'passwordauthentication yes') $inside.Effective
  }
  if ($Ca) {
    Check 'sshd takes the CA and its principals, and no passwords' ($inside.Effective -match 'passwordauthentication no' -and $inside.Effective -match 'zestssh_host_ca\.pub' -and $inside.Effective -match 'zestssh_host_principals') $inside.Effective
  }
  Check 'sshd and tvnserver run' ($inside.Sshd -eq 'Running' -and $inside.Tvn -eq 'Running') "$($inside.Sshd) $($inside.Tvn)"
  $vncListen = @($inside.Listen | Where-Object { $_ -like '*:5900' })
  Check 'VNC listens on 127.0.0.1 only' ($vncListen.Count -gt 0 -and @($vncListen | Where-Object { $_ -ne '127.0.0.1:5900' }).Count -eq 0) ($vncListen -join ' ')
  Check "TightVNC's web server is off (5800)" (@($inside.Listen | Where-Object { $_ -like '*:5800' }).Count -eq 0) ($inside.Listen -join ' ')
  $keysOk = if ($Ca) { $inside.KeysAcl -eq 'none' } else { $inside.KeysAcl -eq 'S-1-5-18,S-1-5-32-544' }
  Check 'the VNC password and the admin keys: Administrators and SYSTEM only (the CA alone: no keys file)' ($inside.SecretAcl -eq 'S-1-5-18,S-1-5-32-544' -and $keysOk) "$($inside.SecretAcl) / $($inside.KeysAcl)"
  Check "attended mode is TightVNC's query ($Mode)" (($inside.Query -ne '') -eq ($Mode -eq 'attended')) "IpAccessControl=$($inside.Query)"
  # 6.3: attended mode's time limit, a SYSTEM task every minute running the Host's admin-only copy.
  if ($Mode -eq 'attended') {
    Check "attended: the time limit's task, as SYSTEM, every minute, the Host's own copy" `
      ($inside.Task -match '^SYSTEM \| .*-File "C:\\ProgramData\\ZestSSH Host\\ZestSSHHost\.ps1" -Action EnforceLimit -AttendLimit 60 .* \| PT1M$') "$($inside.Task)"
    Check "and that copy is Administrators' and SYSTEM's only" ($inside.CopyAcl -eq 'S-1-5-18,S-1-5-32-544') $inside.CopyAcl
  } else {
    Check 'unattended: no time limit task' ([string]::IsNullOrEmpty($inside.Task)) "$($inside.Task)"
  }
  $hj = $inside.HostJson | ConvertFrom-Json
  Check 'host.json names the screen' ($hj.zestsshHost -eq 1 -and $hj.screens[0].kind -eq 'vnc' -and $hj.screens[0].port -eq 5900 -and $hj.mode -eq $Mode) ($inside.HostJson -replace '\s+', ' ')

  # From the network: only sshd answers.
  $tcp = { param($h, $p) $c = New-Object Net.Sockets.TcpClient; try { $c.ConnectAsync($h, $p).Wait(3000) -and $c.Connected } catch { $false } finally { $c.Dispose() } }
  Check 'SSH answers from the network' (& $tcp $ip 22)
  Check 'VNC does not answer from the network (5900)' (-not (& $tcp $ip 5900))
  Check 'nor 5800' (-not (& $tcp $ip 5800))

  # Through SSH: the password read with the admin key, then the screen through a tunnel. (ssh's own
  # words on stderr are not errors of this test.)
  # Windows PowerShell 5.1 passes a native program's argument with its inner quotes bare, so they are
  # written escaped, as ssh.exe reads them; the remote shell (cmd) gets the path in quotes.
  $ErrorActionPreference = 'Continue'
  $PSNativeCommandArgumentPassing = 'Legacy'
  $password = (& ssh @sshBase "$Account@$ip" 'type \"C:\ProgramData\ZestSSH Host\vnc-password\"' 2>$null | Out-String).Trim()
  Check $(if ($Ca) { "the VNC password is read through SSH with the CA's certificate" } else { 'the VNC password is read through SSH with the admin key' }) ($password.Length -eq 8) "length $($password.Length)"
  $local = Get-Random -Minimum 20000 -Maximum 40000
  $tunnel = Start-Process ssh -ArgumentList (@($sshBase) + @('-N', '-L', "127.0.0.1:${local}:127.0.0.1:5900", "$Account@$ip")) -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 4
  try {
    $c = New-Object Net.Sockets.TcpClient('127.0.0.1', $local)
    $s = $c.GetStream(); $s.ReadTimeout = 40000
    function Read-N([int]$n) { $b = New-Object byte[] $n; $got = 0; while ($got -lt $n) { $r = $s.Read($b, $got, $n - $got); if ($r -le 0) { throw 'closed' }; $got += $r }; return , $b }
    $banner = [Text.Encoding]::ASCII.GetString((Read-N 12))
    Check 'the RFB banner through the tunnel' ($banner -like 'RFB 003.00*') $banner.Trim()
    $s.Write([Text.Encoding]::ASCII.GetBytes("RFB 003.008`n"), 0, 12)
    $count = (Read-N 1)[0]
    $types = Read-N $count
    Check 'VNC authentication is offered (and None is not)' (($types -contains 2) -and -not ($types -contains 1)) ($types -join ',')
    $s.WriteByte(2)
    $challenge = Read-N 16
    $keyBytes = New-Object byte[] 8
    $pw = [Text.Encoding]::ASCII.GetBytes($password)
    for ($i = 0; $i -lt 8; $i++) {
      $b = if ($i -lt $pw.Length) { $pw[$i] } else { 0 }
      $r = 0; for ($j = 0; $j -lt 8; $j++) { if ($b -band (1 -shl $j)) { $r = $r -bor (0x80 -shr $j) } }
      $keyBytes[$i] = [byte]$r
    }
    $des = [Security.Cryptography.DES]::Create(); $des.Mode = 'ECB'; $des.Padding = 'None'; $des.Key = $keyBytes
    $response = $des.CreateEncryptor().TransformFinalBlock($challenge, 0, 16)
    $s.Write($response, 0, 16)
    $result = Read-N 4
    $okAuth = ($result[0] -eq 0 -and $result[1] -eq 0 -and $result[2] -eq 0 -and $result[3] -eq 0)
    if ($Mode -eq 'unattended') {
      Check 'VNC authentication with the password read through SSH' $okAuth ($result -join ',')
      $s.WriteByte(1)
      $init = Read-N 24
      $w = $init[0] * 256 + $init[1]; $h = $init[2] * 256 + $init[3]
      Check 'ServerInit: the screen' ($w -gt 0 -and $h -gt 0) "${w}x$h"
      # 6.3: EnforceLimit (what attended mode's task runs) on this live connection: kept while it is within
      # the limit, ended once it is past it, and said in host.log.
      $opened = Get-Date
      $onVm = { Invoke-Command -Session $session -ArgumentList $args[0] { param($m)
        & C:\zshost-test\ZestSSHHost.ps1 -Action EnforceLimit -AttendLimit $m -TightVncDir C:\zshost-test\TightVNC
        @(Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 5900 -State Established -ErrorAction SilentlyContinue).Count } }
      $kept = & $onVm 5
      Check 'the time limit: a connection within it is kept' ($kept -ge 1) "established $kept"
      $wait = 65 - ((Get-Date) - $opened).TotalSeconds
      if ($wait -gt 0) { Start-Sleep -Seconds ([int][Math]::Ceiling($wait)) }
      $after = & $onVm 1
      $closed = $false
      try {
        # A 1x1 update asked for: a live connection answers, an ended one is closed.
        $s.Write([byte[]](3, 0, 0, 0, 0, 0, 0, 1, 0, 1), 0, 10)
        $s.ReadTimeout = 10000
        $buf = New-Object byte[] 4096
        while ($true) { if ($s.Read($buf, 0, 4096) -le 0) { $closed = $true; break } }
      } catch [System.IO.IOException] {
        # Waiting with nothing more to read is a live connection; a reset is an ended one.
        $inner = $_.Exception.InnerException
        $closed = -not ($inner -is [System.Net.Sockets.SocketException] -and $inner.SocketErrorCode -eq 'TimedOut')
      } catch { $closed = $true }
      Check 'and one past it is ended (on the computer and here)' ($after -eq 0 -and $closed) "established $after, closed $closed"
      $limitLog = Invoke-Command -Session $session {
        [pscustomobject]@{
          Logged = [bool](Select-String -Path 'C:\ProgramData\ZestSSH Host\host.log' -Pattern 'reached the 1-minute limit' -Quiet)
          Tvn = [string](Get-Service tvnserver).Status
        }
      }
      Check 'said in host.log, and the VNC server runs again' ($limitLog.Logged -and $limitLog.Tvn -eq 'Running') "$($limitLog.Tvn)"
    } else {
      # Nobody at the VM answers TightVNC's question (asked once the password is right, before the
      # screen is sent): no answer in 30 seconds is No, and the screen never comes.
      $started = Get-Date
      $screen = $false
      if ($okAuth) {
        try { $s.WriteByte(1); [void](Read-N 24); $screen = $true } catch { }
      }
      Check 'attended: no answer at the screen is No (no screen sent)' (-not $screen) ("auth $($result -join ','), ended after {0:n0} s" -f ((Get-Date) - $started).TotalSeconds)
    }
    $c.Dispose()
  } catch {
    Check 'the screen through SSH' $false $_.Exception.Message
  } finally {
    Stop-Process -Id $tunnel.Id -Force -ErrorAction SilentlyContinue
  }

  if (-not $KeepInstalled) {
    $un = Invoke-Command -Session $session { try { & C:\zshost-test\ZestSSHHost.ps1 -Action Uninstall -TightVncDir C:\zshost-test\TightVNC; 'ok' } catch { "error: $($_.Exception.Message)" } }
    Check 'uninstall' ($un -contains 'ok') "$un"
    $left = Invoke-Command -Session $session -ArgumentList $pub {
      param($pub)
      $keys = if (Test-Path C:\ProgramData\ssh\administrators_authorized_keys) { Get-Content C:\ProgramData\ssh\administrators_authorized_keys -Raw } else { '' }
      [pscustomobject]@{
        Tvn = [bool](Get-Service tvnserver -ErrorAction SilentlyContinue)
        Reg = Test-Path HKLM:\SOFTWARE\TightVNC
        Block = [bool](Select-String -Path C:\ProgramData\ssh\sshd_config -Pattern 'ZestSSH Host' -Quiet)
        Key = $keys.Contains($pub)
        Files = @(Get-ChildItem 'C:\ProgramData\ZestSSH Host' -ErrorAction SilentlyContinue | ForEach-Object Name)
        Listen = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -eq 5900 }).Count
        Sshd = [string](Get-Service sshd -ErrorAction SilentlyContinue).Status
        Rule = [bool](Get-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -ErrorAction SilentlyContinue)
        KeysFile = Test-Path C:\ProgramData\ssh\administrators_authorized_keys
      }
    }
    if ($Ca) { Check 'the CA alone made no admin keys file, and left none' (-not $left.KeysFile) }
    $sshdBefore = if ($SshdWasStopped) { 'Stopped' } else { 'Running' }
    Check "uninstalled: the Host's firewall rule gone, sshd as it was ($sshdBefore)" (-not $left.Rule -and $left.Sshd -eq $sshdBefore) $left.Sshd
    Check 'uninstalled: no TightVNC service, settings, port 5900' (-not $left.Tvn -and -not $left.Reg -and $left.Listen -eq 0)
    Check "uninstalled: sshd_config and the admin keys as they were" (-not $left.Block -and -not $left.Key)
    Check 'uninstalled: only the log is left' (@($left.Files | Where-Object { $_ -ne 'host.log' }).Count -eq 0) ($left.Files -join ',')
    Invoke-Command -Session $session {
      Remove-Item C:\zshost-test -Recurse -Force -ErrorAction SilentlyContinue
      Get-ChildItem 'C:\ProgramData' -Directory -Filter 'ZestSSH Host.untrusted-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force
    }
  }
} finally {
  # The VM's sshd as it is kept for these tests: running, started with Windows.
  if ($SshdWasStopped) { Invoke-Command -Session $session { Set-Service sshd -StartupType Automatic; Start-Service sshd } }
  Remove-PSSession $session
  # This PC's files go to the Recycle Bin (the throwaway key with them).
  Add-Type -AssemblyName Microsoft.VisualBasic
  [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($work, 'OnlyErrorDialogs', 'SendToRecycleBin')
}
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} checks, {1} failed" -f $results.Count, $failed)
exit $failed
