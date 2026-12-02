<#
  The Windows Host's settings as it reads them (Get-Settings), checked on any PC without installing
  anything: the script's own functions are taken from it (its syntax tree, nothing of it run) and given
  the settings a command line or a CONFIG file would. Made-up keys only.

  Also what only an administrator may decide: the settings files it reads as SYSTEM, the settings it keeps
  when an MSI upgrade passes none, the arguments the MSI may pass, and the MSI itself (ZestSSHHost.wxs: when
  its custom actions run, what it passes and how). The script is run once for real here, with -Action
  Status and an argument the MSI must never pass, to see that it refuses before doing anything.

  .\test_windows_host_settings.ps1 [-Script <ZestSSHHost.ps1>] [-Wxs <ZestSSHHost.wxs>]
#>
param(
  [string]$Script = (Join-Path $PSScriptRoot '..\..\host\windows\ZestSSHHost.ps1'),
  [string]$Wxs = (Join-Path $PSScriptRoot '..\..\host\windows\ZestSSHHost.wxs')
)
$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
  $results.Add([pscustomobject]@{ Check = $Name; Ok = $Ok; Detail = $Detail })
  Write-Host ('{0}  {1}  {2}' -f ($(if ($Ok) { 'PASS' } else { 'FAIL' })), $Name, $Detail)
}

$ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Script).Path, [ref]$null, [ref]$null)
$taken = @()
foreach ($f in $ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in 'Get-Settings', 'Split-Keys', 'Test-PublicKeyLine', 'ConvertTo-Flag', 'Assert-AdminOnlyWrites', 'Assert-SshDirAdminOnly', 'Get-UnexpectedMsiArguments',
    'Assert-SettingsFileTrusted', 'Get-AdministratorSids', 'Test-AdministratorSid') {
    . ([scriptblock]::Create($f.Extent.Text))
    $taken += $f.Name
  }
}
Check 'the functions are in the script' (@('Get-Settings', 'Split-Keys', 'Test-PublicKeyLine' | Where-Object { $taken -notcontains $_ }).Count -eq 0) ($taken -join ', ')

# The Host's saved settings, as its own state would give them (Read-SavedSettings reads them from the Host's
# folder, which is not touched here).
$script:SavedForTest = $null
function Read-SavedSettings { return $script:SavedForTest }

$work = Join-Path $env:TEMP ('zshost-settings-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
# The work folder as an administrator's own folder is: this account, SYSTEM and Administrators alone (the
# temporary folder may let others in, and the script refuses settings files there).
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User
$acl = New-Object Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
foreach ($sid in $me, (New-Object Security.Principal.SecurityIdentifier('S-1-5-18')), (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544'))) {
  $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
}
$acl.SetOwner($me)
Set-Acl -Path $work -AclObject $acl
$key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRlbW8ta2V5LWZvci10ZXN0cy1vbmx5LW5vdC1yZWFsMDE admin@example.com'

# The script's parameters, as a command line with nothing but a CONFIG file gives them.
function Read-Settings($Json, [string]$KeysOnlyArg = '0', [string]$RdpArg = '0', [string]$ModeArg = 'unattended', [string]$OwnScreenArg = '0') {
  $path = Join-Path $work 'config.json'
  Set-Content -Path $path -Value ($Json | ConvertTo-Json -Depth 4) -Encoding UTF8
  $script:AdminKeys = ''; $script:AdminKeysFile = ''; $script:CaKey = ''; $script:Principals = ''
  $script:Mode = $ModeArg; $script:AttendLimit = 60; $script:KeysOnly = $KeysOnlyArg; $script:Rdp = $RdpArg
  $script:OwnScreen = $OwnScreenArg; $script:OwnScreenAsk = 60; $script:FirewallProfiles = 'Domain,Private'
  $script:Config = $path
  return Get-Settings
}

try {
  # S10 (the security pass): "0" in a CONFIG file is no.
  foreach ($no in @('0', 0, 'false', $false)) {
    $s = Read-Settings @{ adminKeys = @($key); rdp = $no; keysOnly = $no }
    Check "rdp and keysOnly given as $(ConvertTo-Json $no -Compress) are off" (-not $s.rdp -and -not $s.keysOnly) "rdp $($s.rdp), keysOnly $($s.keysOnly)"
  }
  foreach ($yes in @('1', 1, 'true', $true)) {
    $s = Read-Settings @{ adminKeys = @($key); rdp = $yes; keysOnly = $yes }
    Check "rdp and keysOnly given as $(ConvertTo-Json $yes -Compress) are on" ($s.rdp -and $s.keysOnly) "rdp $($s.rdp), keysOnly $($s.keysOnly)"
  }
  foreach ($odd in @('yes', 'no', 2, '')) {
    $err = try { [void](Read-Settings @{ adminKeys = @($key); rdp = $odd }); 'taken' } catch { $_.Exception.Message }
    Check "rdp given as $(ConvertTo-Json $odd -Compress) is refused" ($err -ne 'taken') $err
  }
  # attendLimit in a CONFIG file is held to the command line's range (1 to 1440 minutes).
  foreach ($bad in @(0, -5, 1441)) {
    $err = try { [void](Read-Settings @{ adminKeys = @($key); attendLimit = $bad }); 'taken' } catch { $_.Exception.Message }
    Check "attendLimit $bad is refused" ($err -ne 'taken') $err
  }
  $s = Read-Settings @{ adminKeys = @($key); attendLimit = 30 }
  Check 'attendLimit 30 is taken' ($s.attendLimit -eq 30) "$($s.attendLimit)"
  # The command line's own values are as they were.
  $s = Read-Settings @{ adminKeys = @($key) } -KeysOnlyArg '1' -RdpArg '1'
  Check 'the command line: -KeysOnly 1 -Rdp 1' ($s.keysOnly -and $s.rdp) "keysOnly $($s.keysOnly), rdp $($s.rdp)"
  $s = Read-Settings @{ adminKeys = @($key) } -KeysOnlyArg '0' -RdpArg '0'
  Check 'the command line: -KeysOnly 0 -Rdp 0' (-not $s.keysOnly -and -not $s.rdp) "keysOnly $($s.keysOnly), rdp $($s.rdp)"
  # S5: auto (the default) is decided at the install, by whether the Host brought or started SSH.
  $s = Read-Settings @{ adminKeys = @($key) } -KeysOnlyArg 'auto'
  Check 'the command line: -KeysOnly auto is left to the install' ($null -eq $s.keysOnly) "keysOnly $($s.keysOnly)"
  $s = Read-Settings @{ adminKeys = @($key); keysOnly = '0' } -KeysOnlyArg 'auto'
  Check 'a CONFIG file says otherwise' ($false -eq $s.keysOnly) "keysOnly $($s.keysOnly)"
  # The Host's own screen server (version B): off unless asked, on the command line or in a CONFIG file,
  # and "0" there is no.
  $s = Read-Settings @{ adminKeys = @($key) }
  Check "the Host's own screen server is off unless asked" (-not $s.ownScreen) "ownScreen $($s.ownScreen)"
  $s = Read-Settings @{ adminKeys = @($key) } -OwnScreenArg '1'
  Check 'the command line: -OwnScreen 1' ($s.ownScreen) "ownScreen $($s.ownScreen)"
  foreach ($no in @('0', 0, $false)) {
    $s = Read-Settings @{ adminKeys = @($key); ownScreen = $no } -OwnScreenArg '1'
    Check "ownScreen given as $(ConvertTo-Json $no -Compress) in a CONFIG file is off" (-not $s.ownScreen) "ownScreen $($s.ownScreen)"
  }
  $err = try { [void](Read-Settings @{ adminKeys = @($key); ownScreen = 'yes' }); 'taken' } catch { $_.Exception.Message }
  Check 'ownScreen given as "yes" is refused' ($err -ne 'taken') $err
  # Attended mode asks the person at the screen. TightVNC and the Host's own screen server ask; Windows' own
  # Remote Desktop never does (it signs a person in a session of its own), so attended mode refuses it,
  # before anything is changed, and says what does ask.
  $err = try { [void](Read-Settings @{ adminKeys = @($key); mode = 'attended'; rdp = 1 }); 'taken' } catch { $_.Exception.Message }
  Check "attended mode with Windows' own Remote Desktop is refused" ($err -ne 'taken' -and $err -match 'OWNSCREEN') $err
  $err = try { [void](Read-Settings @{ adminKeys = @($key); mode = 'attended' } -RdpArg '1'); 'taken' } catch { $_.Exception.Message }
  Check 'the same from the command line (-Rdp 1)' ($err -ne 'taken') $err
  $s = Read-Settings @{ adminKeys = @($key); mode = 'attended'; ownScreen = 1 }
  Check "attended mode with the Host's own screen server is taken (it asks)" ($s.mode -eq 'attended' -and $s.ownScreen) "mode $($s.mode), ownScreen $($s.ownScreen)"
  $s = Read-Settings @{ adminKeys = @($key); rdp = 1 }
  Check "unattended, Windows' own Remote Desktop is taken" ($s.rdp) "rdp $($s.rdp)"
  # How long the person has to answer the Host's own screen server: 60 seconds unless said, 5 to 120.
  $s = Read-Settings @{ adminKeys = @($key); mode = 'attended'; ownScreen = 1 }
  Check 'the person has 60 seconds unless said' ($s.ownScreenAsk -eq 60) "$($s.ownScreenAsk)"
  $s = Read-Settings @{ adminKeys = @($key); mode = 'attended'; ownScreen = 1; ownScreenAsk = 30 }
  Check 'ownScreenAsk 30 in a CONFIG file is taken' ($s.ownScreenAsk -eq 30) "$($s.ownScreenAsk)"
  foreach ($bad in @(4, 121, 'soon')) {
    $err = try { [void](Read-Settings @{ adminKeys = @($key); ownScreen = 1; ownScreenAsk = $bad }); 'taken' } catch { $_.Exception.Message }
    Check "ownScreenAsk $(ConvertTo-Json $bad -Compress) is refused" ($err -ne 'taken') $err
  }
  # Where the screen server is installed from must be a folder only administrators change (the service
  # runs it as SYSTEM): Program Files is, a folder everyone may write to is not.
  $err = try { Assert-AdminOnlyWrites $env:ProgramFiles; 'taken' } catch { $_.Exception.Message }
  Check 'Program Files is a place it is installed from' ($err -eq 'taken') $err
  $open = Join-Path $work 'open'
  New-Item -ItemType Directory -Path $open | Out-Null
  $acl = Get-Acl $open
  $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')), 'Modify', 'Allow')))
  Set-Acl $open $acl
  $err = try { Assert-AdminOnlyWrites $open; 'taken' } catch { $_.Exception.Message }
  Check 'a folder Users may change is not' ($err -ne 'taken') $err
  # Attended mode is TightVNC's question and time limit, which Remote Desktop does not have: the two
  # together are refused, however they are given.
  foreach ($case in @(
      @{ Name = 'the command line'; Json = @{ adminKeys = @($key) }; Mode = 'attended'; Rdp = '1' },
      @{ Name = 'a CONFIG file'; Json = @{ adminKeys = @($key); mode = 'attended'; rdp = 1 }; Mode = 'unattended'; Rdp = '0' },
      @{ Name = 'attended on the command line, rdp in a CONFIG file'; Json = @{ adminKeys = @($key); rdp = $true }; Mode = 'attended'; Rdp = '0' },
      @{ Name = 'rdp on the command line, attended in a CONFIG file'; Json = @{ adminKeys = @($key); mode = 'attended' }; Mode = 'unattended'; Rdp = '1' })) {
    $err = try { [void](Read-Settings $case.Json -RdpArg $case.Rdp -ModeArg $case.Mode); 'taken' } catch { $_.Exception.Message }
    Check "attended with RDP is refused ($($case.Name))" ($err -ne 'taken' -and $err -like '*Attended mode and RDP*') $err
  }
  $s = Read-Settings @{ adminKeys = @($key) } -ModeArg 'attended'
  Check 'attended without RDP is taken' ($s.mode -eq 'attended' -and -not $s.rdp) "mode $($s.mode), rdp $($s.rdp)"
  $s = Read-Settings @{ adminKeys = @($key) } -RdpArg '1'
  Check 'unattended with RDP is taken' ($s.mode -eq 'unattended' -and $s.rdp) "mode $($s.mode), rdp $($s.rdp)"
  # No lockout: with no admin key and no CA the install is refused, whatever KeysOnly says (auto would turn
  # passwords off where the Host brings or starts OpenSSH Server), and before sshd is touched.
  foreach ($k in 'auto', '1', '0') {
    $err = try { [void](Read-Settings @{} -KeysOnlyArg $k); 'taken' } catch { $_.Exception.Message }
    Check "no admin key and no CA is refused (KeysOnly $k)" ($err -ne 'taken' -and $err -like '*nobody could sign in*') $err
  }
  foreach ($k in $true, $false) {
    $err = try { [void](Read-Settings @{ keysOnly = $k; caKey = '' }); 'taken' } catch { $_.Exception.Message }
    Check "the same from a CONFIG file (keysOnly $k)" ($err -ne 'taken' -and $err -like '*nobody could sign in*') $err
  }
  $err = try { [void](Read-Settings @{ caKey = $key }); 'taken' } catch { $_.Exception.Message }
  Check 'a CA with no principals is refused' ($err -ne 'taken' -and $err -like '*principals*') $err
  $install = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Install-Host' }, $true).Body.Extent.Text
  $readAt = $install.IndexOf('Get-Settings'); $sshdAt = $install.IndexOf('Install-Sshd'); $blockAt = $install.IndexOf('Set-SshdBlock')
  Check 'Install-Host reads (and refuses) the settings before it touches sshd' ($readAt -ge 0 -and $readAt -lt $sshdAt -and $sshdAt -lt $blockAt) "Get-Settings at $readAt, Install-Sshd at $sshdAt, Set-SshdBlock at $blockAt"
  $undoAt = $install.IndexOf('Start-Undo'); $dirAt = $install.IndexOf('Initialize-DataDir')
  Check 'Install-Host starts its undo record before it changes anything (right after its folder is there)' ($undoAt -gt $dirAt -and $undoAt -lt $sshdAt) "Initialize-DataDir at $dirAt, Start-Undo at $undoAt, Install-Sshd at $sshdAt"

  # An MSI upgrade passes no settings (Windows Installer keeps none): the Host keeps the ones it was
  # installed with last, all of them, from its own state. Before, it refused (no key) and the MSI's rollback
  # uninstalled the Host.
  function Read-Bare([string]$ModeArg = 'unattended', [string]$RdpArg = '0') {
    $script:AdminKeys = ''; $script:AdminKeysFile = ''; $script:CaKey = ''; $script:Principals = ''; $script:Config = ''
    $script:Mode = $ModeArg; $script:AttendLimit = 60; $script:KeysOnly = 'auto'; $script:Rdp = $RdpArg
    $script:OwnScreen = '0'; $script:OwnScreenAsk = 60; $script:FirewallProfiles = 'Domain,Private'
    return Get-Settings
  }
  $script:SavedForTest = [pscustomobject]@{ adminKeys = @($key); caKey = ''; principals = ''; mode = 'attended'; attendLimit = 30; keysOnly = $true
    rdp = $false; ownScreen = $true; ownScreenAsk = 45; firewallProfiles = 'Any' }
  $s = Read-Bare -RdpArg '1'
  Check 'installed again with no key, CA or CONFIG: the settings it was installed with last, all of them' `
    ($s.kept -and @($s.adminKeys) -contains $key -and $s.mode -eq 'attended' -and $s.attendLimit -eq 30 -and $s.keysOnly -eq $true -and -not $s.rdp -and $s.ownScreen -and $s.ownScreenAsk -eq 45 -and $s.firewallProfiles -eq 'Any') `
    "kept $($s.kept), mode $($s.mode), rdp $($s.rdp), ownScreen $($s.ownScreen), ask $($s.ownScreenAsk), profiles $($s.firewallProfiles)"
  $s = Read-Settings @{ adminKeys = @($key) }
  Check 'with a key given, the given settings and none of the kept ones' (-not $s.kept -and $s.mode -eq 'unattended' -and -not $s.ownScreen) "kept $($s.kept), mode $($s.mode)"
  $script:SavedForTest = $null
  $err = try { [void](Read-Bare); 'taken' } catch { $_.Exception.Message }
  Check 'with nothing given and nothing kept, still refused' ($err -like '*nobody could sign in*') $err

  # Run by the MSI, the script takes the MSI's parameters only.
  $extra = @(Get-UnexpectedMsiArguments @{ FromMsi = '1'; RunId = 'x'; Action = 'Install'; AdminKeys = 'k'; Config = 'c'; Mode = 'attended' })
  Check "the MSI's own parameters are taken" ($extra.Count -eq 0) ($extra -join ',')
  foreach ($p in 'TightVncDir', 'OwnScreenExe', 'DataDir', 'VncPort', 'OwnScreenPort') {
    $extra = @(Get-UnexpectedMsiArguments @{ FromMsi = '1'; Action = 'Install'; $p = 'x' })
    Check "-$p from the MSI is refused" ($extra -contains $p) ($extra -join ',')
  }
  # For real: the MSI's command line as Windows Installer formats it, with an ADMINKEYS that breaks out of its
  # quotes and adds -TightVncDir (and, as a bare word, what positional binding would have taken), run with
  # -Action Status in place of Install. Refused before anything is done; without -FromMsi 1 Status runs.
  [xml]$wix = Get-Content -LiteralPath $Wxs -Raw
  $ns = New-Object Xml.XmlNamespaceManager($wix.NameTable); $ns.AddNamespace('w', 'http://wixtoolset.org/schemas/v4/wxs')
  $line = $wix.SelectSingleNode("//w:SetProperty[@Id='ZestHostInstall']", $ns).Value
  $props = @{ ADMINKEYS = 'ssh-ed25519 AAAA" -TightVncDir "C:\Users\demo\evil'; ADMINKEYSFILE = ''; CAKEY = ''; PRINCIPALS = ''; MODE = 'unattended'; ATTENDLIMIT = '60'
    KEYSONLY = 'auto'; RDP = '0'; OWNSCREEN = '0'; OWNSCREENASK = '60'; SSHPROFILES = 'Domain,Private'; CONFIG = ''; ZestRunId = 'test'; INSTALLFOLDER = (Split-Path -Parent (Resolve-Path $Script).Path) + '\'
    System64Folder = "$env:WINDIR\System32\" }
  $formatted = [regex]::Replace($line, '\[(\w+)\]', { param($m) $props[$m.Groups[1].Value] })
  $formatted = $formatted.Replace('-Action Install', '-Action Status')
  $exe = ($formatted -split '"')[1]
  # (Its folder a throwaway one: Status only reads, and reads nothing of this PC's Host.)
  $arguments = $formatted.Substring($exe.Length + 2).Trim() + " -DataDir `"$work\data`""
  $o = Join-Path $work 'msi.out'; $e = Join-Path $work 'msi.err'
  $p = Start-Process -FilePath $exe -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $o -RedirectStandardError $e
  $said = "$(Get-Content $o -Raw -ErrorAction SilentlyContinue) $(Get-Content $e -Raw -ErrorAction SilentlyContinue)"
  Check "the MSI's command line with a value that breaks out of its quotes: refused before anything is done" ($p.ExitCode -ne 0 -and $said -match "takes only the MSI's settings, not: .*TightVncDir") "exit $($p.ExitCode): $(($said -replace '\s+', ' ').Trim().Substring(0, [Math]::Min(160, ($said -replace '\s+', ' ').Trim().Length)))"
  $p = Start-Process -FilePath $exe -ArgumentList ($arguments -replace '-FromMsi 1 ', '') -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $o -RedirectStandardError $e
  $said = "$(Get-Content $o -Raw -ErrorAction SilentlyContinue)"
  Check '(the control: without -FromMsi 1, the same line is taken and Status runs)' ($p.ExitCode -eq 0 -and $said -match '"sshd"') "exit $($p.ExitCode)"

  # Settings files are read as SYSTEM: only one only administrators can change is taken.
  $good = Join-Path $work 'good.json'
  Set-Content -Path $good -Value (@{ adminKeys = @($key) } | ConvertTo-Json) -Encoding UTF8
  $err = try { Assert-SettingsFileTrusted $good; 'taken' } catch { $_.Exception.Message }
  Check "a settings file in an administrator's own folder is taken" ($err -eq 'taken') $err
  $open = Join-Path $work 'users-may-change.json'
  Set-Content -Path $open -Value '{}' -Encoding UTF8
  $a = Get-Acl $open
  $a.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')), 'Modify', 'Allow')))
  Set-Acl $open $a
  $err = try { Assert-SettingsFileTrusted $open; 'taken' } catch { $_.Exception.Message }
  Check 'a settings file Users may change is refused' ($err -ne 'taken' -and $err -match 'S-1-5-32-545') $err
  $openDir = Join-Path $work 'users-may-write'
  New-Item -ItemType Directory -Path $openDir | Out-Null
  $a = Get-Acl $openDir
  $a.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier('S-1-5-11')), 'Write', 'Allow')))
  Set-Acl $openDir $a
  $inOpen = Join-Path $openDir 'config.json'
  Set-Content -Path $inOpen -Value '{}' -Encoding UTF8
  $err = try { Assert-SettingsFileTrusted $inOpen; 'taken' } catch { $_.Exception.Message }
  Check 'a settings file in a folder Authenticated Users may write to is refused' ($err -ne 'taken' -and $err -match 'S-1-5-11') $err
  $err = try { [void](Read-Settings @{ adminKeys = @($key) }); 'taken' } catch { $_.Exception.Message }
  Check 'Get-Settings checks the CONFIG file (its own, here, is taken)' ($err -eq 'taken') $err
  $script:AdminKeys = ''; $script:AdminKeysFile = $open; $script:CaKey = ''; $script:Config = ''
  $err = try { [void](Get-Settings); 'taken' } catch { $_.Exception.Message }
  Check 'and the ADMINKEYSFILE (one Users may change is refused)' ($err -ne 'taken' -and $err -match 'not an administrator') $err

  # The MSI (ZestSSHHost.wxs): its script runs on a first install or a major upgrade by an administrator only,
  # never on a repair, a modify or an uninstall's rollback; what it passes is quoted and comes from an
  # administrator alone.
  $customs = @($wix.SelectNodes('//w:InstallExecuteSequence/w:Custom', $ns))
  $cond = { param($id) "$(($customs | Where-Object { $_.Action -eq $id }).Condition)" }
  foreach ($id in 'ZestHostRollback', 'ZestHostInstall', 'ZestHostCommit') {
    $c = & $cond $id
    Check "MSI: $id runs only on a first install or an upgrade, by an administrator" `
      ($c -match '\bNOT Installed\b' -and $c -match '\bNOT REMOVE\b' -and $c -match '\bNOT REINSTALL\b' -and $c -match '\bAdminUser\b' -and $c -notmatch '\bOR\b') $c
  }
  $prop = { param($id) $wix.SelectSingleNode("//w:Property[@Id='$id']", $ns) }
  Check 'MSI: AdminUser is the real thing (MSIUSEREALADMINDETECTION=1), repair and modify are not offered' `
    ((& $prop 'MSIUSEREALADMINDETECTION').Value -eq '1' -and (& $prop 'ARPNOREPAIR').Value -eq '1' -and (& $prop 'ARPNOMODIFY').Value -eq '1')
  $launch = $wix.SelectSingleNode('//w:Launch', $ns)
  Check 'MSI: installing needs an administrator (a launch condition)' ($launch -and "$($launch.Condition)" -match 'AdminUser') "$($launch.Condition)"
  $settingsProps = 'ADMINKEYS', 'ADMINKEYSFILE', 'CAKEY', 'PRINCIPALS', 'MODE', 'ATTENDLIMIT', 'KEYSONLY', 'RDP', 'OWNSCREEN', 'OWNSCREENASK', 'SSHPROFILES', 'CONFIG'
  $secure = @($settingsProps | Where-Object { $n = & $prop $_; $n -and $n.GetAttribute('Secure') -eq 'yes' })
  Check 'MSI: no setting is a secure property (a standard user can pass those to an elevated install)' ($secure.Count -eq 0) ($secure -join ',')
  $unquoted = @([regex]::Matches($line, '(?<!")\[[A-Z][A-Za-z0-9]*\](?!")') | ForEach-Object { $_.Value } | Where-Object { $_ -notin '[System64Folder]', '[INSTALLFOLDER]' })
  Check 'MSI: every property passed to the script is in quotes' ($unquoted.Count -eq 0 -and $line -match '-FromMsi 1 -RunId "\[ZestRunId\]" -Action Install ') ($unquoted -join ',')
  $missing = @($settingsProps | Where-Object { $line -notmatch "`"\[$_\]`"" })
  Check 'MSI: and every setting is passed' ($missing.Count -eq 0) ($missing -join ',')
  $rollback = $wix.SelectSingleNode("//w:SetProperty[@Id='ZestHostRollback']", $ns).Value
  $commit = $wix.SelectSingleNode("//w:SetProperty[@Id='ZestHostCommit']", $ns).Value
  Check 'MSI: the rollback undoes this run alone (-Action Rollback with the run), never -Action Uninstall' `
    ($rollback -match '-FromMsi 1 -RunId "\[ZestRunId\]" -Action Rollback"?$' -and $rollback -notmatch 'Uninstall' -and $commit -match '-Action Commit') $rollback
  # Each file is installed under its own name (without Name, WiX v4 names it after its Source, bind path and
  # all: the script was not where the custom action runs it from).
  $unnamed = @($wix.SelectNodes('//w:File', $ns) | Where-Object { -not $_.GetAttribute('Name') -or $_.GetAttribute('Name') -match '[!()]' } | ForEach-Object { $_.Source })
  Check 'MSI: every file has its own name' ($unnamed.Count -eq 0) ($unnamed -join ',')
  Check 'MSI: Windows Installer never restarts the computer by itself (a repair any account starts could)' ((& $prop 'REBOOT').Value -eq 'ReallySuppress') "$((& $prop 'REBOOT').Value)"
  $upgrade = $wix.SelectSingleNode('//w:MajorUpgrade', $ns)
  Check 'MSI: the old version is removed inside the upgrade, so that a failed upgrade puts it back' ("$($upgrade.Schedule)" -eq 'afterInstallInitialize') "$($upgrade.Schedule)"
  $kinds = @{}
  foreach ($ca in $wix.SelectNodes('//w:CustomAction', $ns)) { $kinds[$ca.Id] = "$($ca.Execute)/$($ca.Impersonate)" }
  Check 'MSI: rollback, install and commit run as SYSTEM in their own phases' `
    ($kinds['ZestHostRollback'] -eq 'rollback/no' -and $kinds['ZestHostInstall'] -eq 'deferred/no' -and $kinds['ZestHostCommit'] -eq 'commit/no') (($kinds.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')

  # OpenSSH's folder that others can change: refused, saying what was done before the check. After
  # Add-WindowsCapability it was "Nothing was changed", though OpenSSH Server had just been added.
  $script:SshDir = $work
  function Test-AdminOnlyFolder($Path) { $false }
  $before = try { Assert-SshDirAdminOnly; 'taken' } catch { $_.Exception.Message }
  Check 'a folder others can change, before anything was done: refused, nothing changed' ($before -like '*Nothing was changed.*') $before
  $after = try { Assert-SshDirAdminOnly @('OpenSSH Server was added to Windows'); 'taken' } catch { $_.Exception.Message }
  Check 'after OpenSSH Server was added: refused, and it says so' ($after -like '*Only this was changed: OpenSSH Server was added to Windows*' -and $after -notlike '*Nothing was changed*') $after
} finally {
  Add-Type -AssemblyName Microsoft.VisualBasic
  [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($work, 'OnlyErrorDialogs', 'SendToRecycleBin')
}
$failed = @($results | Where-Object { -not $_.Ok }).Count
Write-Host ("{0} checks, {1} failed" -f $results.Count, $failed)
exit $failed
