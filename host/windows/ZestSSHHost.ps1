<#
.SYNOPSIS
  The ZestSSH Host for Windows (5.0, step 6.1): makes this computer's screen reachable from ZestSSH
  through SSH only, by VNC (version A) and, where IT asks, by the Host's own screen server (version B).
  See docs/host/zestssh-host-design.md and docs/host/zestssh-host-own-screen.md.

.DESCRIPTION
  Install:
    - OpenSSH Server (the Windows capability), set to start with Windows.
    - The admins' public keys (administrators_authorized_keys) and/or the team CA (TrustedUserCAKeys with
      a principals file for each account), in a marked block of sshd_config. SSH password sign-in off
      where the Host brought OpenSSH Server or started it (-KeysOnly auto, the default), or as -KeysOnly says. sshd's configuration is checked (sshd -t) before it is restarted, and put back if not.
    - TightVNC Server as a service, listening on 127.0.0.1 only (LoopbackOnly), its web server off, a
      random VNC password kept where only Administrators and SYSTEM read it (ZestSSH reads it through SSH).
      Attended mode: TightVNC asks the person at the screen first, and no answer is No; a VNC connection
      ends at the time limit (-AttendLimit minutes, the Host's task).
    - With -Rdp, Windows' own Remote Desktop on, with its firewall rules off: reachable through SSH only,
      as long as Windows Firewall is on (refused where it is off for a network or lets port 3389 in).
      Never with attended mode (refused: Remote Desktop asks nobody and has no time limit; the Host's own
      screen server is the way to Remote Desktop that asks); installed again without it, Remote Desktop
      the Host turned on is turned off.
    - With -OwnScreen 1, the Host's own screen server (zestssh-host-rdp, RDP) as the service
      "ZestSSH Host screen" (SYSTEM, automatic), on 127.0.0.1 only, with its own TLS and a one-time secret
      for each viewer, written where only Administrators and SYSTEM read it. It shows the screen of the
      person signed in at the computer. Attended mode: it asks that person (-OwnScreenAsk seconds, 60 by
      default, 5 to 120; no answer is No) and shows a mark with Stop while the screen is viewed. The time
      limit is the VNC screen's alone: here the person ends a viewer with the mark's Stop.
    - host.json (what ZestSSH reads to open the screen), state.json (what to undo), host.log.
  Uninstall: undoes what state.json says the Host did, and nothing else.
  Rollback: undoes what one install run changed and nothing else, from the undo record that run wrote
    before it changed anything (install-undo.json): the MSI runs it when its install fails after the script
    ran. A computer that had no Host before that run is left as it was before it; one that had the Host is
    left with the Host as it was.
  Commit: the MSI's install finished: that run's undo record goes.
  Status: what is there, as JSON.

  Installed again with no admin key, keys file, CA or CONFIG (an MSI upgrade without properties: Windows
  Installer keeps none), the Host keeps the settings it was installed with last, read from its own state in
  its Administrators-and-SYSTEM-only folder; the other settings given are not used then.

  Run elevated. The MSI runs it as SYSTEM, with -FromMsi 1 first: then only the settings the MSI passes are
  taken (never -TightVncDir, -OwnScreenExe, -DataDir or the ports). IT may run it directly.

.EXAMPLE
  .\ZestSSHHost.ps1 -Action Install -AdminKeys 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE... admin@example.com' -TightVncDir .\TightVNC
#>
[CmdletBinding(PositionalBinding = $false)]
param(
  # EnforceLimit: attended mode's time limit for the VNC screen, run every minute by the Host's own task (6.3).
  [ValidateSet('Install', 'Uninstall', 'Status', 'EnforceLimit', 'Rollback', 'Commit')]
  [string]$Action = 'Status',
  # 1 where the MSI runs the script (its first argument): only the settings the MSI passes are taken.
  [ValidateSet('0', '1')]
  [string]$FromMsi = '0',
  # The MSI's run, which an install's undo record is kept under: its rollback and commit undo, or forget,
  # that run's changes and no other's.
  [string]$RunId = '',
  # One or more public keys: a line each, or ';' between them.
  [string]$AdminKeys = '',
  [string]$AdminKeysFile = '',
  # The team CA's public key, and principal=account pairs (';' between them).
  [string]$CaKey = '',
  [string]$Principals = '',
  [ValidateSet('unattended', 'attended')]
  [string]$Mode = 'unattended',
  [ValidateRange(1, 1440)]
  [int]$AttendLimit = 60,
  # 1 turns SSH password sign-in off; 1 offers Windows' own RDP beside VNC. (Values, not switches: the
  # MSI passes them with powershell -File, which cannot give a switch a value.)
  # KeysOnly: auto turns SSH passwords off where the Host brought OpenSSH Server or started it (nobody
  # signed in to it with a password before), and leaves them as they were where it already ran.
  [ValidateSet('auto', '0', '1')]
  [string]$KeysOnly = 'auto',
  [ValidateSet('0', '1')]
  [string]$Rdp = '0',
  # 1 runs the Host's own screen server (version B: zestssh-host-rdp, an RDP server on 127.0.0.1 with its
  # own TLS and a one-time secret for each viewer) as a service of its own, beside VNC. Off unless asked.
  [ValidateSet('0', '1')]
  [string]$OwnScreen = '0',
  # Attended mode, the Host's own screen server: how many seconds the person has to answer its question.
  [ValidateRange(5, 120)]
  [int]$OwnScreenAsk = 60,
  # The networks SSH is let in from (Windows Firewall profiles): Domain and Private by default, so that
  # a laptop on a public network keeps SSH closed unless IT says Any (or Public).
  [string]$FirewallProfiles = 'Domain,Private',
  # A JSON file with any of the settings above (adminKeys, caKey, principals, mode, attendLimit, keysOnly, rdp,
  # ownScreen, ownScreenAsk).
  [string]$Config = '',
  # Where TightVNC Server's files are (tvnserver.exe): the MSI installs them beside this script (the
  # default, set below: Windows PowerShell gives no $PSScriptRoot to a default here when the script is run
  # with -File, as the MSI runs it).
  [string]$TightVncDir = '',
  # The Host's own screen server: the MSI installs it beside this script (the default, set below).
  [string]$OwnScreenExe = '',
  [string]$DataDir = (Join-Path $env:ProgramData 'ZestSSH Host'),
  [int]$VncPort = 5900,
  [int]$OwnScreenPort = 3390
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
if ($TightVncDir -eq '') { $TightVncDir = Join-Path $PSScriptRoot 'TightVNC' }
if ($OwnScreenExe -eq '') { $OwnScreenExe = Join-Path $PSScriptRoot 'zestssh-host-rdp.exe' }

# The parameters the MSI passes, and the only ones taken when it runs the script. A value that broke out of
# its quotes could add another (-TightVncDir or -OwnScreenExe, from which a program would run as SYSTEM;
# -DataDir; a second -Action is an error of PowerShell's own). [Bound]: the parameters given.
function Get-UnexpectedMsiArguments([System.Collections.IDictionary]$Bound) {
  $msi = 'FromMsi', 'RunId', 'Action', 'AdminKeys', 'AdminKeysFile', 'CaKey', 'Principals', 'Mode', 'AttendLimit', 'KeysOnly', 'Rdp',
    'OwnScreen', 'OwnScreenAsk', 'FirewallProfiles', 'Config'
  return @($Bound.Keys | Where-Object { $msi -notcontains $_ })
}
if ($FromMsi -eq '1') {
  $unexpected = @(Get-UnexpectedMsiArguments $PSBoundParameters)
  if ($unexpected.Count -gt 0) {
    throw "Run by the MSI, the script takes only the MSI's settings, not: $($unexpected -join ', '). Nothing was changed."
  }
}

$HostVersion = '0.1.0'
$SshDir = Join-Path $env:ProgramData 'ssh'
$SshdConfig = Join-Path $SshDir 'sshd_config'
$AdminKeysPath = Join-Path $SshDir 'administrators_authorized_keys'
$CaPath = Join-Path $SshDir 'zestssh_host_ca.pub'
$PrincipalsDir = Join-Path $SshDir 'zestssh_host_principals'
$BlockBegin = '# ZestSSH Host begin (written by the ZestSSH Host; removed when it is uninstalled)'
$BlockEnd = '# ZestSSH Host end'
$TvnKey = 'HKLM:\SOFTWARE\TightVNC\Server'
$StatePath = Join-Path $DataDir 'state.json'
$LogPath = Join-Path $DataDir 'host.log'
$HostJsonPath = Join-Path $DataDir 'host.json'
$VncSecretPath = Join-Path $DataDir 'vnc-password'
# The Host's own screen server: its service, and the file it writes for ZestSSH (port, certificate,
# one-time secret; administrators and SYSTEM only, written by the server itself) and its log beside it.
# The app reads the file from this one place (zest_host_connect.dart).
$OwnScreenService = 'ZestSSHHostScreen'
$RdpConnectPath = Join-Path $DataDir 'rdp-connect.json'
# Attended mode's time limit for the VNC screen (6.3; the Host's own screen server has none: the person
# ends a viewer with its mark's Stop): a task run as SYSTEM every minute, which runs the Host's own copy of
# this script in its admin-only folder (never the copy it was installed from, which others may change).
$LimitTaskName = 'ZestSSH Host attend limit'
$LimitScriptPath = Join-Path $DataDir 'ZestSSHHost.ps1'
# An install run's undo record (Rollback), written before the run changes anything and added to as it goes.
$UndoPath = Join-Path $DataDir 'install-undo.json'
$script:Undo = $null

# ── Small helpers ──

# The Host's own screen server's service gone, with what it left: its process (and its helper, which ends
# with it), its connect file and its log.
function Remove-OwnScreen {
  if (Get-Service -Name $OwnScreenService -ErrorAction SilentlyContinue) {
    Stop-Service $OwnScreenService -Force -ErrorAction SilentlyContinue
    & sc.exe delete $OwnScreenService | Out-Null
  }
  Get-Process -Name zestssh-host-rdp -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  foreach ($p in $RdpConnectPath, "$RdpConnectPath.log", ($RdpConnectPath -replace '\.json$', '.writing')) {
    if (Test-Path $p) { Remove-Item $p -Force }
  }
}

# Throws unless only administrators, SYSTEM and TrustedInstaller may change what is in [Path] (a program a
# service runs as SYSTEM from there could be replaced otherwise).
function Assert-AdminOnlyWrites([string]$Path) {
  $allowed = 'S-1-5-32-544', 'S-1-5-18', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464', 'S-1-3-0'
  # What changes something: write data or add to it, extended attributes, attributes, delete (a child or
  # the thing), permissions, ownership; and the generic write and all rights an inherited rule may carry.
  # (Not FullControl or Modify as such: they hold the read rights too.)
  $writes = 0x2 -bor 0x4 -bor 0x10 -bor 0x40 -bor 0x100 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x40000000 -bor 0x10000000
  foreach ($rule in (Get-Acl $Path).Access) {
    if ($rule.AccessControlType -ne 'Allow' -or (([int64][int]$rule.FileSystemRights -band $writes) -eq 0)) { continue }
    $sid = try { $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { "$($rule.IdentityReference)" }
    if ($allowed -notcontains $sid) { throw "$Path may be changed by $($rule.IdentityReference): the Host's screen server is not installed from there." }
  }
}

function Write-HostLog([string]$Text) {
  if (-not (Test-Path -LiteralPath $DataDir)) { Initialize-DataDir }
  $line = '{0} {1}' -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'), $Text
  Add-Content -Path $LogPath -Value $line -Encoding UTF8
}

function Assert-Elevated {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'The ZestSSH Host must be installed or removed from an elevated PowerShell (or by its MSI).'
  }
}

# Only Administrators (S-1-5-32-544) and SYSTEM (S-1-5-18) may read or change [Path]: what Windows
# OpenSSH requires of administrators_authorized_keys, and what the VNC password and the Host's files get.
function Set-AdminOnly([string]$Path) {
  $acl = New-Object System.Security.AccessControl.FileSecurity
  $acl.SetAccessRuleProtection($true, $false)
  foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
    $who = New-Object System.Security.Principal.SecurityIdentifier($sid)
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, 'FullControl', 'Allow')))
  }
  $acl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
  Set-Acl -Path $Path -AclObject $acl
}

function New-AdminOnlyFolderSecurity {
  $acl = New-Object System.Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true, $false)
  foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
    $who = New-Object System.Security.Principal.SecurityIdentifier($sid)
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
  }
  $acl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
  return $acl
}

function Set-AdminOnlyFolder([string]$Path) {
  Set-Acl -Path $Path -AclObject (New-AdminOnlyFolderSecurity)
}

# Whether the folder [Path] is Administrators' and SYSTEM's alone: not a link to somewhere else, owned by
# one of them, and nobody else allowed to add to it, change or delete what is in it, or change its rights.
# (CREATOR OWNER's rights go to whoever makes something in it, which then can only be one of them.)
function Test-AdminOnlyFolder([string]$Path) {
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if ($null -eq $item -or -not $item.PSIsContainer) { return $false }
  # (A reparse point, 0x400: a junction or a link to another place.)
  if ((([int]$item.Attributes) -band 0x400) -ne 0) { return $false }
  try { $acl = Get-Acl -LiteralPath $Path } catch { return $false }
  $trusted = @('S-1-5-32-544', 'S-1-5-18')
  if ($trusted -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { return $false }
  # Write or append (add files or folders), their attributes, delete, delete what is inside, change the
  # rights, take ownership; and Windows' generic all and generic write.
  $writes = 0x2 -bor 0x4 -bor 0x10 -bor 0x40 -bor 0x100 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x10000000 -bor 0x40000000
  foreach ($r in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
    if ("$($r.AccessControlType)" -ne 'Allow') { continue }
    if ($trusted -contains $r.IdentityReference.Value -or $r.IdentityReference.Value -eq 'S-1-3-0') { continue }
    if (([int64]$r.FileSystemRights -band $writes) -ne 0) { return $false }
  }
  return $true
}

# The Host's own folder, Administrators' and SYSTEM's alone from the moment it is made. Any account may
# make a folder in ProgramData, and owns what it makes: one that is there already and is not
# Administrators' and SYSTEM's alone (or is a link to elsewhere) is never used, as what is written in it
# could be read, and the script SYSTEM runs from it replaced. It is moved aside; while something holds it
# open it cannot be, and nothing is installed.
function Initialize-DataDir {
  $aside = $null
  if (Test-Path -LiteralPath $DataDir) {
    if (Test-AdminOnlyFolder $DataDir) { return }
    $aside = '{0}.untrusted-{1}' -f (Split-Path $DataDir -Leaf), (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
    try { Rename-Item -LiteralPath $DataDir -NewName $aside -ErrorAction Stop }
    catch {
      throw "$DataDir is not Administrators' and SYSTEM's alone (another account made it, or can change it) and is in use, so it was neither used nor moved aside. Sign that account out, delete the folder, and install again."
    }
  }
  [void][IO.Directory]::CreateDirectory($DataDir, (New-AdminOnlyFolderSecurity))
  # (Made by someone else between the look and the making, it is there already and not ours.)
  if (-not (Test-AdminOnlyFolder $DataDir)) { throw "$DataDir could not be made Administrators' and SYSTEM's alone." }
  if ($aside) { Write-HostLog "A folder that was not Administrators' and SYSTEM's alone was at ${DataDir}: moved aside to $aside, not used" }
}

# [Bytes] as the file [Path]: written to a new file, Administrators' and SYSTEM's from the moment it is
# made, which then takes the name. A handle anyone held to a file of that name never sees what is written.
function Write-AdminOnlyFile([string]$Path, [byte[]]$Bytes) {
  $sec = New-Object System.Security.AccessControl.FileSecurity
  $sec.SetAccessRuleProtection($true, $false)
  foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
    $who = New-Object System.Security.Principal.SecurityIdentifier($sid)
    $sec.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, 'FullControl', 'Allow')))
  }
  $sec.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
  $tmp = Join-Path (Split-Path -Parent $Path) ('.new-' + [guid]::NewGuid().ToString('N'))
  $fs = New-Object System.IO.FileStream($tmp, [IO.FileMode]::CreateNew, [Security.AccessControl.FileSystemRights]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::None, $sec)
  try { $fs.Write($Bytes, 0, $Bytes.Length) } finally { $fs.Dispose() }
  try {
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    [IO.File]::Move($tmp, $Path)
  } catch {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    throw
  }
}

# Whether the file [Path] is Administrators' and SYSTEM's alone, as Test-AdminOnlyFolder asks of a folder.
function Test-AdminOnlyFile([string]$Path) {
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if ($null -eq $item -or $item.PSIsContainer) { return $false }
  if ((([int]$item.Attributes) -band 0x400) -ne 0) { return $false }
  try { $acl = Get-Acl -LiteralPath $Path } catch { return $false }
  $trusted = @('S-1-5-32-544', 'S-1-5-18')
  if ($trusted -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { return $false }
  $writes = 0x2 -bor 0x4 -bor 0x10 -bor 0x40 -bor 0x100 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x10000000 -bor 0x40000000
  foreach ($r in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
    if ("$($r.AccessControlType)" -ne 'Allow' -or $trusted -contains $r.IdentityReference.Value) { continue }
    if (([int64]$r.FileSystemRights -band $writes) -ne 0) { return $false }
  }
  return $true
}

# The SIDs of the local Administrators group's members (accounts and groups), and of the account running the
# script; none where they cannot be read.
function Get-AdministratorSids {
  $sids = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
  try {
    $name = (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
    $group = [ADSI]"WinNT://./$name,group"
    foreach ($m in @($group.Invoke('Members'))) {
      $bytes = $m.GetType().InvokeMember('objectSid', 'GetProperty', $null, $m, $null)
      $sids += (New-Object Security.Principal.SecurityIdentifier([byte[]]$bytes, 0)).Value
    }
  } catch { }
  return $sids
}

# Whether [Sid] may change a settings file: SYSTEM, TrustedInstaller, Administrators, a domain's Domain
# Admins or Enterprise Admins, or a member of the local Administrators group ([Admins]).
function Test-AdministratorSid([string]$Sid, [string[]]$Admins) {
  if ($Sid -in 'S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464') { return $true }
  if ($Sid -match '^S-1-5-21-\d+-\d+-\d+-(512|519)$') { return $true }
  return ($Admins -contains $Sid)
}

# A settings file (CONFIG, ADMINKEYSFILE) says who may sign in as an administrator, and the script reads it
# as SYSTEM: refused where anyone but an administrator owns it or its folder, or may change either (a
# standard account's own file, or one in a folder such an account may write to).
function Assert-SettingsFileTrusted([string]$Path) {
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
  if ($item.PSIsContainer) { throw "$Path is a folder, not a settings file." }
  $admins = Get-AdministratorSids
  # Change it, add to it, its attributes, delete it or what is in a folder, its rights or its owner, and
  # Windows' generic all and generic write.
  $writes = 0x2 -bor 0x4 -bor 0x10 -bor 0x40 -bor 0x100 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x10000000 -bor 0x40000000
  foreach ($p in $item.FullName, $item.DirectoryName) {
    $acl = Get-Acl -LiteralPath $p
    $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if (-not (Test-AdministratorSid $owner $admins)) {
      throw "$p is owned by $owner, not by an administrator: the Host does not take its settings from there. Nothing was changed. Put the file where only administrators can change it (Intune's and Group Policy's own folders are), or give the settings as properties."
    }
    foreach ($r in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
      if ("$($r.AccessControlType)" -ne 'Allow' -or $r.IdentityReference.Value -eq 'S-1-3-0') { continue }
      if ((([int64]$r.FileSystemRights) -band $writes) -eq 0) { continue }
      if (-not (Test-AdministratorSid $r.IdentityReference.Value $admins)) {
        throw "$p may be changed by $($r.IdentityReference.Value), who is not an administrator: the Host does not take its settings from there. Nothing was changed. Put the file where only administrators can change it, or give the settings as properties."
      }
    }
  }
}

# OpenSSH's folder, where the Host writes who may sign in: refused unless it is Administrators' and
# SYSTEM's alone (any account may make it in ProgramData before OpenSSH ever starts, and sshd runs as
# SYSTEM with what is in it). [DoneSoFar] is what this install has done before the check (OpenSSH Server
# added, sshd started), which the refusal says: it was not "Nothing was changed" after those.
function Assert-SshDirAdminOnly([string[]]$DoneSoFar = @()) {
  if ((Test-Path -LiteralPath $SshDir) -and -not (Test-AdminOnlyFolder $SshDir)) {
    $changed = if ($DoneSoFar.Count -gt 0) { "Only this was changed: $($DoneSoFar -join '; '); nothing of the Host's own was written." } else { 'Nothing was changed.' }
    throw "$SshDir is not Administrators' and SYSTEM's alone (another account made it, or can change it): OpenSSH's configuration and keys there could be changed by others. $changed Have an admin check it, delete it if nobody else uses OpenSSH here, and install again."
  }
}

function Read-State {
  if (Test-Path $StatePath) { return (Get-Content $StatePath -Raw | ConvertFrom-Json) }
  return $null
}

# The settings the Host was installed with last, from its own state, where that is Administrators' and
# SYSTEM's alone (its folder and the file); none otherwise, or where an older Host kept none.
function Read-SavedSettings {
  if (-not (Test-AdminOnlyFolder $DataDir)) { return $null }
  if (-not (Test-AdminOnlyFile $StatePath)) { return $null }
  try { $st = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json } catch { return $null }
  if ($st -and $st.PSObject.Properties['settings'] -and $st.settings) { return $st.settings }
  return $null
}

function Save-State($State) {
  Write-AdminOnlyFile $StatePath ((New-Object System.Text.UTF8Encoding($false)).GetBytes(($State | ConvertTo-Json -Depth 6)))
}

# ── The undo record of an install run ──

function Save-Undo {
  if ($null -eq $script:Undo) { return }
  Write-AdminOnlyFile $UndoPath ((New-Object System.Text.UTF8Encoding($false)).GetBytes(($script:Undo | ConvertTo-Json -Depth 8)))
}

# What [Path] held before this run changed it (the first time it is asked: later changes are this run's own).
function Save-FileBefore([string]$Path) {
  if ($null -eq $script:Undo -or $script:Undo.files.Contains($Path)) { return }
  $script:Undo.files[$Path] = if (Test-Path -LiteralPath $Path -PathType Leaf) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path)) } else { $null }
  Save-Undo
}

# The same of a folder of files (the principals' folder).
function Save-FolderBefore([string]$Path) {
  if ($null -eq $script:Undo -or $script:Undo.folders.Contains($Path)) { return }
  $files = $null
  if (Test-Path -LiteralPath $Path -PathType Container) {
    $files = [ordered]@{}
    foreach ($f in @(Get-ChildItem -LiteralPath $Path -File)) { $files[$f.Name] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName)) }
  }
  $script:Undo.folders[$Path] = $files
  Save-Undo
}

# Something this run did that is undone with it (did: addedOpenSsh, startedSshd, addedFirewallRule,
# installedTvnService).
function Add-Did([string]$What, $Value = $true) {
  if ($null -eq $script:Undo) { return }
  $script:Undo.did[$What] = $Value
  Save-Undo
}

# A registry key's values as they are (none: the key is not there).
function Get-RegistryValues([string]$Key) {
  if (-not (Test-Path $Key)) { return $null }
  $k = Get-Item -Path $Key
  return @(foreach ($n in $k.GetValueNames()) {
      $kind = "$($k.GetValueKind($n))"
      $v = $k.GetValue($n, $null, 'DoNotExpandEnvironmentNames')
      [ordered]@{ name = $n; kind = $kind; data = $(if ($kind -eq 'Binary') { [Convert]::ToBase64String([byte[]]$v) } else { $v }) }
    })
}

function Get-ServiceBefore([string]$Name) {
  $s = Get-CimInstance Win32_Service -Filter "Name='$Name'" -ErrorAction SilentlyContinue
  if (-not $s) { return $null }
  return [ordered]@{ path = "$($s.PathName)"; startMode = "$($s.StartMode)"; running = ("$($s.State)" -eq 'Running') }
}

# Begins this run's undo record, before anything is changed: what the Host's services, task, settings and
# files were. Written where only Administrators and SYSTEM read it (the VNC password's file is among them).
function Start-Undo {
  $task = Get-ScheduledTask -TaskName $LimitTaskName -ErrorAction SilentlyContinue
  $script:Undo = [ordered]@{
    runId = $RunId
    at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    hadState = (Test-Path -LiteralPath $StatePath)
    files = [ordered]@{}
    folders = [ordered]@{}
    did = [ordered]@{}
    before = [ordered]@{
      tvnService = [bool](Get-Service -Name tvnserver -ErrorAction SilentlyContinue)
      tvnKey = Get-RegistryValues $TvnKey
      ownScreen = Get-ServiceBefore $OwnScreenService
      limitTask = $(if ($task) { [ordered]@{ execute = "$($task.Actions[0].Execute)"; arguments = "$($task.Actions[0].Arguments)" } } else { $null })
      fDenyTSConnections = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction SilentlyContinue).fDenyTSConnections
    }
  }
  Save-Undo
  foreach ($p in $StatePath, $HostJsonPath, $VncSecretPath, $LimitScriptPath, $AdminKeysPath, $CaPath) { Save-FileBefore $p }
  Save-FolderBefore $PrincipalsDir
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
  [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

# A public key line as OpenSSH reads one: a type it knows and its base64, nothing that could add options.
function Test-PublicKeyLine([string]$Line) {
  return $Line -match '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/=]{40,}( [^\r\n]{0,200})?$'
}

function Split-Keys([string]$Text) {
  return @($Text -split "[`r`n;]+" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}

# VNC's password form: 8 bytes, DES with VNC's fixed key (each byte of it bit-reversed, as VNC's d3des
# has it). It hides the password from a casual look only; the registry value is Administrators' alone.
function ConvertTo-VncPasswordBytes([string]$Password) {
  $plain = New-Object byte[] 8
  $ascii = [Text.Encoding]::ASCII.GetBytes($Password)
  [Array]::Copy($ascii, $plain, [Math]::Min(8, $ascii.Length))
  $des = [Security.Cryptography.DES]::Create()
  $des.Mode = [Security.Cryptography.CipherMode]::ECB
  $des.Padding = [Security.Cryptography.PaddingMode]::None
  $des.Key = [byte[]](0xE8, 0x4A, 0xD6, 0x60, 0xC4, 0x72, 0x1A, 0xE0)
  return $des.CreateEncryptor().TransformFinalBlock($plain, 0, 8)
}

function New-VncPassword {
  # 8 characters (VNC's limit) from a cryptographic source, letters and digits that read unambiguously.
  $alphabet = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789'
  $bytes = New-Object byte[] 64
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  $out = ''
  foreach ($b in $bytes) {
    if ($b -lt (256 - (256 % $alphabet.Length))) { $out += $alphabet[$b % $alphabet.Length] }
    if ($out.Length -eq 8) { break }
  }
  if ($out.Length -ne 8) { throw 'Could not make a password.' }
  return $out
}

# ── sshd ──

function Remove-SshdBlock([string[]]$Lines) {
  $out = New-Object System.Collections.Generic.List[string]
  $inside = $false
  foreach ($l in $Lines) {
    if ($l -eq $BlockBegin) { $inside = $true; continue }
    if ($l -eq $BlockEnd) { $inside = $false; continue }
    if (-not $inside) { $out.Add($l) }
  }
  return , $out.ToArray()
}

# Our lines go first: sshd keeps the first value it reads for most keywords, and a Match block (Windows'
# default ends with one for administrators) must come after every global line.
function Set-SshdBlock([string[]]$BlockLines) {
  $before = Get-Content $SshdConfig -Raw
  $lines = Remove-SshdBlock (Get-Content $SshdConfig)
  $new = @()
  if ($BlockLines.Count -gt 0) { $new += $BlockBegin; $new += $BlockLines; $new += $BlockEnd }
  $new += $lines
  Write-Utf8NoBom $SshdConfig (($new -join "`r`n") + "`r`n")
  $sshd = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
  if (Test-Path $sshd) {
    $check = & $sshd -t 2>&1
    if ($LASTEXITCODE -ne 0) {
      Write-Utf8NoBom $SshdConfig $before
      throw "sshd did not take the new configuration, so it was put back: $check"
    }
  }
}

function Install-Sshd($State, [string]$Profiles) {
  $cap = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' } | Select-Object -First 1
  if ($null -eq $cap) { throw 'This Windows has no OpenSSH Server capability (it needs Windows 10 1809 or later, or Server 2019 or later).' }
  $done = @()
  if ($cap.State -ne 'Installed') {
    Write-HostLog "Adding $($cap.Name)"
    Add-Did 'addedOpenSsh'
    Add-WindowsCapability -Online -Name $cap.Name | Out-Null
    $State.addedOpenSsh = $true
    $done += 'OpenSSH Server was added to Windows (Optional features in Settings removes it)'
  }
  Assert-SshDirAdminOnly $done
  # Started by the Host (it did not run before): its passwords are off unless asked otherwise, and
  # uninstalling puts it back as it was.
  $svc = Get-Service sshd
  if ($svc.Status -ne 'Running') { Add-Did 'startedSshd' "$($svc.StartType)" }
  if ($svc.Status -ne 'Running' -and -not $State.startedSshd) {
    $State.startedSshd = $true
    $State.sshdStartTypeBefore = "$($svc.StartType)"
  }
  Set-Service -Name sshd -StartupType Automatic
  if ((Get-Service sshd).Status -ne 'Running') { Start-Service sshd }
  $done += 'sshd (OpenSSH Server) is set to start automatically and runs'
  if (-not (Test-Path $SshdConfig)) {
    # The service writes its default configuration the first time it starts.
    Start-Sleep -Seconds 2
  }
  Assert-SshDirAdminOnly $done
  # Let SSH in from the networks asked for: Windows' own rule where it covers them, else a rule of the
  # Host's own (undone at uninstall). Windows Server 2025's rule covers Private networks only.
  $want = @($Profiles -split '[,; ]+' | Where-Object { $_ -ne '' })
  foreach ($p in $want) { if ($p -notin 'Domain', 'Private', 'Public', 'Any') { throw "A firewall profile is Domain, Private, Public or Any, not '$p'." } }
  $rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
  $covers = $false
  if ($rule -and "$($rule.Enabled)" -eq 'True') {
    $has = "$($rule.Profile)"
    $covers = ($has -eq 'Any') -or (@($want | Where-Object { $has -notmatch $_ }).Count -eq 0 -and $want -notcontains 'Any')
  }
  if (-not $covers -and -not (Get-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -ErrorAction SilentlyContinue)) {
    Add-Did 'addedFirewallRule'
    New-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -DisplayName 'ZestSSH Host: SSH' -Direction Inbound -Protocol TCP -LocalPort 22 `
      -Program (Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe') -Profile ($want -join ',') -Action Allow | Out-Null
    $State.addedFirewallRule = $true
    Write-HostLog "Firewall: SSH let in from $($want -join ',')"
  }
}

# ── Install ──

# Remote Desktop listens on every network; with its own firewall rules off, Windows Firewall is all that
# keeps it to SSH. Asked for where the firewall is off for a network, lets in what no rule allows, or has
# a rule that lets port 3389 in, it would be open to the network: refused, before anything is changed.
# Remote Desktop's own rules count where it is on already ([TurnsItOn] false): the Host turns them off
# only when it turns Remote Desktop on.
function Assert-FirewallHoldsRdp([bool]$TurnsItOn) {
  $open = @(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { "$($_.Enabled)" -ne 'True' -or "$($_.DefaultInboundAction)" -ne 'Block' } |
    ForEach-Object { $_.Name })
  if ($open.Count -gt 0) {
    throw "Remote Desktop (RDP=1) listens on every network, and Windows Firewall keeps it to SSH; on this computer the firewall is off, or lets in what no rule allows, for: $($open -join ', '). Nothing was changed. Turn the firewall on for every network, or install without RDP."
  }
  $rules = @(Get-NetFirewallPortFilter -PolicyStore ActiveStore | Where-Object { @($_.LocalPort) -contains '3389' } |
    Get-NetFirewallRule -ErrorAction SilentlyContinue |
    Where-Object { "$($_.Enabled)" -eq 'True' -and "$($_.Direction)" -eq 'Inbound' -and "$($_.Action)" -eq 'Allow' -and -not ($TurnsItOn -and $_.Group -eq '@FirewallAPI.dll,-28752') } |
    ForEach-Object { $_.DisplayName })
  if ($rules.Count -gt 0) {
    throw "Remote Desktop (RDP=1) would be open to the network: these firewall rules let port 3389 in: $($rules -join ', '). Nothing was changed. Turn them off, or install without RDP."
  }
}

# A yes or no as a CONFIG file gives one: true, false, 1 or 0, as a number or as text. Anything else is
# refused: [bool] of any text but '' is true, so "0" turned the setting on.
function ConvertTo-Flag($Value, [string]$Name) {
  if ($Value -is [bool]) { return $Value }
  $text = "$Value".Trim().ToLowerInvariant()
  if ($text -eq '1' -or $text -eq 'true') { return $true }
  if ($text -eq '0' -or $text -eq 'false') { return $false }
  throw "$Name is true, false, 1 or 0, not '$Value'."
}

function Get-Settings {
  $s = [ordered]@{ adminKeys = @(); caKey = $CaKey.Trim(); principals = $Principals; mode = $Mode; attendLimit = $AttendLimit; keysOnly = $(if ($KeysOnly -eq 'auto') { $null } else { $KeysOnly -eq '1' }); rdp = ($Rdp -eq '1'); ownScreen = ($OwnScreen -eq '1'); ownScreenAsk = $OwnScreenAsk; firewallProfiles = $FirewallProfiles; kept = $false }
  $keys = @(Split-Keys $AdminKeys)
  # Nothing that says who may sign in (an MSI upgrade without properties, or the script run again bare): the
  # settings the Host was installed with last, all of them, from its own state, where it has some.
  if ($AdminKeys.Trim() -eq '' -and $AdminKeysFile -eq '' -and $CaKey.Trim() -eq '' -and $Config -eq '') {
    $saved = Read-SavedSettings
    if ($null -ne $saved) {
      $keys = @(@($saved.adminKeys) | ForEach-Object { Split-Keys "$_" })
      $s.caKey = "$($saved.caKey)".Trim()
      $s.principals = "$($saved.principals)"
      $s.mode = "$($saved.mode)"
      $s.attendLimit = [int]$saved.attendLimit
      $s.keysOnly = $(if ($null -eq $saved.keysOnly) { $null } else { ConvertTo-Flag $saved.keysOnly 'keysOnly' })
      $s.rdp = ConvertTo-Flag $saved.rdp 'rdp'
      $s.ownScreen = ConvertTo-Flag $saved.ownScreen 'ownScreen'
      $s.ownScreenAsk = [int]$saved.ownScreenAsk
      $s.firewallProfiles = "$($saved.firewallProfiles)"
      $s.kept = $true
    }
  }
  if ($AdminKeysFile -ne '') { Assert-SettingsFileTrusted $AdminKeysFile; $keys += Split-Keys (Get-Content -LiteralPath $AdminKeysFile -Raw) }
  if ($Config -ne '') {
    Assert-SettingsFileTrusted $Config
    $c = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
    if ($c.PSObject.Properties['adminKeys']) { $keys += @($c.adminKeys | ForEach-Object { Split-Keys $_ }) }
    if ($c.PSObject.Properties['caKey']) { $s.caKey = "$($c.caKey)".Trim() }
    if ($c.PSObject.Properties['principals']) { $s.principals = "$($c.principals)" }
    if ($c.PSObject.Properties['mode']) { $s.mode = "$($c.mode)" }
    if ($c.PSObject.Properties['attendLimit']) { $s.attendLimit = [int]$c.attendLimit }
    if ($c.PSObject.Properties['keysOnly']) { $s.keysOnly = ConvertTo-Flag $c.keysOnly 'keysOnly' }
    if ($c.PSObject.Properties['rdp']) { $s.rdp = ConvertTo-Flag $c.rdp 'rdp' }
    if ($c.PSObject.Properties['ownScreen']) { $s.ownScreen = ConvertTo-Flag $c.ownScreen 'ownScreen' }
    if ($c.PSObject.Properties['ownScreenAsk']) {
      $ask = $c.ownScreenAsk
      if (-not ($ask -is [int] -or $ask -is [long] -or "$ask" -match '^[0-9]{1,3}$')) { throw "ownScreenAsk is a number of seconds, not '$ask'." }
      $s.ownScreenAsk = [int]"$ask"
    }
  }
  # (The command line's range, which a CONFIG file's value did not go through.)
  if ($s.attendLimit -lt 1 -or $s.attendLimit -gt 1440) { throw "attendLimit is 1 to 1440 minutes, not $($s.attendLimit)." }
  if ($s.ownScreenAsk -lt 5 -or $s.ownScreenAsk -gt 120) { throw "ownScreenAsk is 5 to 120 seconds, not $($s.ownScreenAsk)." }
  if ($s.mode -notin 'unattended', 'attended') { throw "Mode is unattended or attended, not '$($s.mode)'." }
  # Attended mode asks the person at the screen first (TightVNC asks, and so does the Host's own screen
  # server), and lets them end what they see: a VNC connection at its time limit, a viewer of the Host's
  # own screen server with its mark's Stop. Windows' Remote Desktop has none of it (it signs in without
  # asking the person at the screen, for as long as it likes), so the two are never installed together,
  # however they are given: refused before anything is changed.
  if ($s.mode -eq 'attended' -and $s.rdp) {
    throw "Attended mode and RDP do not go together: attended mode asks the person at the screen first and lets them end a connection (VNC at its time limit, the Host's own screen server with Stop on its mark), and Windows' own Remote Desktop does neither. Nothing was changed. Install attended without RDP (RDP=0), with the Host's own screen server for Remote Desktop that asks (OWNSCREEN=1), or RDP with MODE=unattended."
  }
  foreach ($k in $keys) { if (-not (Test-PublicKeyLine $k)) { throw "Not a public key line OpenSSH takes as it is (options are not allowed): $($k.Substring(0, [Math]::Min(40, $k.Length)))..." } }
  if ($s.caKey -ne '' -and -not (Test-PublicKeyLine $s.caKey)) { throw 'The CA key is not a public key line.' }
  $s.adminKeys = @($keys | Select-Object -Unique)
  if ($s.adminKeys.Count -eq 0 -and $s.caKey -eq '') { throw 'Give at least one admin public key or the team CA: nobody could sign in otherwise.' }
  if ($s.caKey -ne '' -and $s.principals.Trim() -eq '') { throw 'With a CA, say which principals may sign in as which account (principal=account).' }
  return $s
}

function Install-Host {
  Assert-Elevated
  $settings = Get-Settings
  if ($settings.rdp) {
    $tsNow = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction SilentlyContinue).fDenyTSConnections
    Assert-FirewallHoldsRdp ($tsNow -ne 0)
  }
  # The Host's own screen server: refused before anything is changed (a refusal after would leave what was
  # done before it unrecorded: the state is written at the end).
  $ownExe = $null
  if ($settings.ownScreen) {
    $ownExe = (Resolve-Path $OwnScreenExe -ErrorAction SilentlyContinue)
    if (-not $ownExe) { throw "The Host's screen server is not at $OwnScreenExe." }
    # Its folder must be one only administrators change: the service runs it as SYSTEM.
    Assert-AdminOnlyWrites (Split-Path "$ownExe" -Parent)
  }
  Initialize-DataDir
  # Before anything is changed: this run's undo record (Rollback).
  Start-Undo
  $old = Read-State
  $state = [ordered]@{
    version = $HostVersion
    addedOpenSsh = [bool]($old -and $old.addedOpenSsh)
    startedSshd = [bool]($old -and $old.PSObject.Properties['startedSshd'] -and $old.startedSshd)
    sshdStartTypeBefore = $(if ($old -and $old.PSObject.Properties['sshdStartTypeBefore']) { $old.sshdStartTypeBefore } else { $null })
    addedKeys = @(if ($old) { @($old.addedKeys) } else { @() })
    rdpTurnedOn = [bool]($old -and $old.rdpTurnedOn)
    addedFirewallRule = [bool]($old -and $old.PSObject.Properties['addedFirewallRule'] -and $old.addedFirewallRule)
    tightVncService = $false
    ownScreenService = $false
    # The settings the Host was installed with last (the ones it keeps when installed again without any):
    # this run's once it has finished.
    settings = $(if ($old -and $old.PSObject.Properties['settings']) { $old.settings } else { $null })
  }
  Write-HostLog "Install $HostVersion$(if ($settings.kept) { ' (no keys, CA or CONFIG given: the settings it was installed with last)' }), mode $($settings.mode), $($settings.adminKeys.Count) admin keys, CA $([bool]($settings.caKey -ne '')), keys only $(if ($null -eq $settings.keysOnly) { 'auto' } else { $settings.keysOnly }), RDP $($settings.rdp)"

  # SSH: the one way in.
  Install-Sshd $state $settings.firewallProfiles
  Save-State $state
  $present = @()
  if (Test-Path $AdminKeysPath) { $present = @(Get-Content $AdminKeysPath | ForEach-Object { $_.Trim() }) }
  $toAdd = @($settings.adminKeys | Where-Object { $present -notcontains $_ })
  if ($toAdd.Count -gt 0) {
    $all = @($present | Where-Object { $_ -ne '' }) + $toAdd
    Write-Utf8NoBom $AdminKeysPath ((($all) -join "`r`n") + "`r`n")
    $state.addedKeys = @(@($state.addedKeys) + $toAdd | Select-Object -Unique)
  }
  # (With the CA alone there may be no such file: none is made.)
  if (Test-Path $AdminKeysPath) { Set-AdminOnly $AdminKeysPath }
  $block = @()
  # Keys only as asked; auto: where the Host brought OpenSSH Server or started it.
  $keysOnly = if ($null -ne $settings.keysOnly) { [bool]$settings.keysOnly } else { [bool]($state.addedOpenSsh -or $state.startedSshd) }
  if ($null -eq $settings.keysOnly) { Write-HostLog "Keys only (auto): $keysOnly" }
  if ($keysOnly) { $block += 'PasswordAuthentication no'; $block += 'KbdInteractiveAuthentication no' }
  if ($settings.caKey -ne '') {
    Write-Utf8NoBom $CaPath ($settings.caKey + "`r`n")
    Set-AdminOnly $CaPath
    if (Test-Path $PrincipalsDir) { Get-ChildItem $PrincipalsDir -File | Remove-Item -Force }
    else { New-Item -ItemType Directory -Path $PrincipalsDir -Force | Out-Null }
    Set-AdminOnlyFolder $PrincipalsDir
    $byAccount = @{}
    foreach ($pair in ($settings.principals -split ';')) {
      $p = $pair.Trim(); if ($p -eq '') { continue }
      $parts = $p -split '=', 2
      if ($parts.Count -ne 2 -or $parts[0].Trim() -notmatch '^[A-Za-z0-9._@-]{1,64}$' -or $parts[1].Trim() -notmatch '^[A-Za-z0-9._ -]{1,64}$') {
        throw "A principal pair is principal=account: '$p'."
      }
      $account = $parts[1].Trim().ToLowerInvariant()
      if (-not $byAccount.ContainsKey($account)) { $byAccount[$account] = @() }
      $byAccount[$account] += $parts[0].Trim()
    }
    foreach ($account in $byAccount.Keys) {
      $f = Join-Path $PrincipalsDir $account
      Write-Utf8NoBom $f ((($byAccount[$account]) -join "`r`n") + "`r`n")
      Set-AdminOnly $f
    }
    $block += 'TrustedUserCAKeys __PROGRAMDATA__/ssh/zestssh_host_ca.pub'
    $block += 'AuthorizedPrincipalsFile __PROGRAMDATA__/ssh/zestssh_host_principals/%u'
  }
  if (Test-Path -LiteralPath $SshdConfig) { Save-FileBefore $SshdConfig }
  Set-SshdBlock $block
  Restart-Service sshd
  Save-State $state

  # VNC: TightVNC Server, as a service, on 127.0.0.1 only.
  $tvn = Join-Path $TightVncDir 'tvnserver.exe'
  if (-not (Test-Path $tvn)) { throw "TightVNC Server is not at $tvn." }
  $password = New-VncPassword
  $control = New-VncPassword
  New-TvnKey
  $dword = @{
    RfbPort = $VncPort; LoopbackOnly = 1; AllowLoopback = 1; AcceptRfbConnections = 1; AcceptHttpConnections = 0
    UseVncAuthentication = 1; UseControlAuthentication = 1; EnableFileTransfers = 0; RemoveWallpaper = 0
    QueryTimeout = 30; QueryAcceptOnTimeout = 0
    BlockRemoteInput = 0; LocalInputPriority = 0; AlwaysShared = 0; NeverShared = 0; DisconnectClients = 1
  }
  foreach ($k in $dword.Keys) { New-ItemProperty -Path $TvnKey -Name $k -PropertyType DWord -Value ([int]$dword[$k]) -Force | Out-Null }
  # Attended: TightVNC asks the local user about every connection (an access rule whose action is
  # "Query local user", 2, for 127.0.0.1, which is all a loopback-only server sees); no answer is No.
  $rule = if ($settings.mode -eq 'attended') { '127.0.0.1-127.0.0.1:2' } else { '' }
  New-ItemProperty -Path $TvnKey -Name 'IpAccessControl' -PropertyType String -Value $rule -Force | Out-Null
  New-ItemProperty -Path $TvnKey -Name 'Password' -PropertyType Binary -Value (ConvertTo-VncPasswordBytes $password) -Force | Out-Null
  New-ItemProperty -Path $TvnKey -Name 'ControlPassword' -PropertyType Binary -Value (ConvertTo-VncPasswordBytes $control) -Force | Out-Null
  Write-AdminOnlyFile $VncSecretPath ([Text.Encoding]::ASCII.GetBytes($password))
  if (-not (Get-Service -Name tvnserver -ErrorAction SilentlyContinue)) {
    Add-Did 'installedTvnService'
    & $tvn -install -silent | Out-Null
  }
  Set-Service -Name tvnserver -StartupType Automatic
  Restart-Service tvnserver
  $state.tightVncService = $true
  Set-AttendLimitTask $settings $state
  Save-State $state

  # RDP: Windows' own, through SSH only.
  $rdpAvailable = $false
  if ($settings.rdp) {
    $ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
    if (Get-Service -Name TermService -ErrorAction SilentlyContinue) {
      $rdpAvailable = $true
      if ((Get-ItemProperty $ts).fDenyTSConnections -ne 0) {
        Set-ItemProperty -Path $ts -Name fDenyTSConnections -Value 0
        Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
        $state.rdpTurnedOn = $true
      }
    }
  } elseif ($state.rdpTurnedOn) {
    # Installed again without RDP (attended mode never has it): Remote Desktop the Host turned on before
    # is turned off again, as an uninstall does.
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 1
    $state.rdpTurnedOn = $false
    Write-HostLog 'RDP: turned off again (the Host had turned it on; this install leaves it out)'
  }
  Save-State $state

  # The Host's own screen server (version B), where IT asked for it: a service of its own as SYSTEM (what
  # may start its helper in the person's session), on 127.0.0.1 only. It makes its key, certificate and
  # secrets itself and writes them only where administrators and SYSTEM read; this script writes none.
  $ownAvailable = $false
  Remove-OwnScreen
  if ($settings.ownScreen) {
    $bin = "`"$ownExe`" winservice $OwnScreenPort `"$RdpConnectPath`""
    if ($settings.mode -eq 'attended') { $bin += " attended $($settings.ownScreenAsk)" }
    New-Service -Name $OwnScreenService -BinaryPathName $bin -DisplayName 'ZestSSH Host screen' `
      -Description 'The ZestSSH Host''s own screen server: RDP on 127.0.0.1 only, reached through SSH.' -StartupType Automatic | Out-Null
    Start-Service $OwnScreenService
    $state.ownScreenService = $true
    $ownAvailable = $true
    Write-HostLog "The Host's screen server runs on 127.0.0.1:$OwnScreenPort$(if ($settings.mode -eq 'attended') { ", asking the person ($($settings.ownScreenAsk) s)" })"
  }

  $screens = @(@{ kind = 'vnc'; host = '127.0.0.1'; port = $VncPort; secret = $VncSecretPath })
  if ($rdpAvailable) { $screens += @{ kind = 'rdp'; host = '127.0.0.1'; port = 3389 } }
  # (Its port only: what the app needs to reach it is read from its connect file at each connection.)
  if ($ownAvailable) { $screens += @{ kind = 'zestssh-rdp'; host = '127.0.0.1'; port = $OwnScreenPort } }
  $hostJson = [ordered]@{ zestsshHost = 1; version = $HostVersion; os = 'windows'; mode = $settings.mode; attendLimitMinutes = $settings.attendLimit; screens = $screens }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  Write-AdminOnlyFile $HostJsonPath $utf8.GetBytes(($hostJson | ConvertTo-Json -Depth 4))
  $state.settings = [ordered]@{
    adminKeys = @($settings.adminKeys); caKey = $settings.caKey; principals = $settings.principals; mode = $settings.mode
    attendLimit = $settings.attendLimit; keysOnly = $settings.keysOnly; rdp = $settings.rdp; ownScreen = $settings.ownScreen
    ownScreenAsk = $settings.ownScreenAsk; firewallProfiles = $settings.firewallProfiles
  }
  Save-State $state
  # Run by hand, the install is done here; run by the MSI, its undo record stays until the MSI's own install
  # has finished (Commit), as the MSI may still fail and roll this back.
  if ($FromMsi -ne '1' -and (Test-Path -LiteralPath $UndoPath)) { Remove-Item -LiteralPath $UndoPath -Force }
  Write-HostLog 'Install done'
}

# TightVNC's settings key, made new: Administrators' and SYSTEM's from the moment it is made, before anything
# is written in it (it holds the VNC password's VNC form). One that is there already is deleted first: Users
# may read a new key under HKLM\SOFTWARE until its rights change, and keep what they opened then; once the
# key is gone, a handle to it reads nothing.
function New-TvnKey {
  if (Test-Path $TvnKey) { Remove-Item -Path $TvnKey -Recurse -Force }
  $racl = New-Object System.Security.AccessControl.RegistrySecurity
  $racl.SetAccessRuleProtection($true, $false)
  foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
    $who = New-Object System.Security.Principal.SecurityIdentifier($sid)
    $racl.AddAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule($who, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
  }
  $racl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
  $made = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey('SOFTWARE\TightVNC\Server', [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, $racl)
  $made.Dispose()
}

# ── Rollback and Commit (the MSI's) ──

# The undo record of the run [RunId], where there is one and it is that run's (its folder and the file
# Administrators' and SYSTEM's alone).
function Read-Undo {
  if (-not (Test-AdminOnlyFolder $DataDir) -or -not (Test-AdminOnlyFile $UndoPath)) { return $null }
  $u = Get-Content -LiteralPath $UndoPath -Raw | ConvertFrom-Json
  if ("$($u.runId)" -ne $RunId) { return $null }
  return $u
}

# A step of the rollback: what fails is said in the log, and the next step is taken.
function Invoke-UndoStep([string]$What, [scriptblock]$Step) {
  try { & $Step } catch { Write-HostLog "Rollback: $What failed: $($_.Exception.Message)" }
}

# Undoes what one install run changed (its undo record) and nothing else. Where the computer had no Host
# before that run, that is everything the Host has on it (as an uninstall would leave it); where it had one,
# the Host is left as it was before the run.
function Invoke-Rollback {
  Assert-Elevated
  $u = Read-Undo
  if ($null -eq $u) {
    if (Test-Path -LiteralPath $DataDir) { Write-HostLog "Rollback: no undo record of this run ($RunId): the install changed nothing to undo" }
    return
  }
  $did = $u.did
  $has = { param($name) [bool]($did -and $did.PSObject.Properties[$name]) }
  Write-HostLog "Rollback of the install run $RunId ($(if ($u.hadState) { 'the Host was here before it: it is put back as it was' } else { 'the Host was not here before it: all it did is undone' }))"
  $before = $u.before

  Invoke-UndoStep "the Host's screen server" {
    Remove-OwnScreen
    if ($before.ownScreen) {
      $start = switch ("$($before.ownScreen.startMode)") { 'Auto' { 'Automatic' } 'Disabled' { 'Disabled' } default { 'Manual' } }
      New-Service -Name $OwnScreenService -BinaryPathName "$($before.ownScreen.path)" -DisplayName 'ZestSSH Host screen' `
        -Description 'The ZestSSH Host''s own screen server: RDP on 127.0.0.1 only, reached through SSH.' -StartupType $start | Out-Null
      # (Running before the run, or started with Windows: an upgrade stops it before the script runs.)
      if ($before.ownScreen.running -or $start -eq 'Automatic') { Start-Service $OwnScreenService }
    }
  }
  Invoke-UndoStep 'the time limit task' {
    Unregister-ScheduledTask -TaskName $LimitTaskName -Confirm:$false -ErrorAction SilentlyContinue
    if ($before.limitTask) { Register-LimitTask "$($before.limitTask.execute)" "$($before.limitTask.arguments)" }
  }
  Invoke-UndoStep 'TightVNC' {
    if (& $has 'installedTvnService') {
      if (Get-Service -Name tvnserver -ErrorAction SilentlyContinue) {
        Stop-Service tvnserver -Force -ErrorAction SilentlyContinue
        $tvn = Join-Path $TightVncDir 'tvnserver.exe'
        if (Test-Path $tvn) { & $tvn -remove -silent | Out-Null } else { & sc.exe delete tvnserver | Out-Null }
      }
    }
    if ($null -eq $before.tvnKey) {
      if (Test-Path $TvnKey) { Remove-Item -Path $TvnKey -Recurse -Force }
      $parent = 'HKLM:\SOFTWARE\TightVNC'
      if ((Test-Path $parent) -and @(Get-ChildItem $parent).Count -eq 0 -and @((Get-Item $parent).GetValueNames()).Count -eq 0) { Remove-Item $parent -Force }
    } else {
      New-TvnKey
      foreach ($v in @($before.tvnKey)) {
        $data = if ("$($v.kind)" -eq 'Binary') { [Convert]::FromBase64String("$($v.data)") } elseif ("$($v.kind)" -in 'DWord', 'QWord') { [int64]$v.data } else { $v.data }
        New-ItemProperty -Path $TvnKey -Name "$($v.name)" -PropertyType "$($v.kind)" -Value $data -Force | Out-Null
      }
    }
    if (-not (& $has 'installedTvnService') -and (Get-Service -Name tvnserver -ErrorAction SilentlyContinue)) { Restart-Service tvnserver -Force }
  }
  Invoke-UndoStep 'Remote Desktop' {
    $ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
    $now = (Get-ItemProperty $ts -ErrorAction SilentlyContinue).fDenyTSConnections
    if ($null -ne $before.fDenyTSConnections -and $now -ne $before.fDenyTSConnections) { Set-ItemProperty -Path $ts -Name fDenyTSConnections -Value ([int]$before.fDenyTSConnections) }
  }
  foreach ($f in @($u.files.PSObject.Properties)) {
    Invoke-UndoStep $f.Name {
      if ($null -eq $f.Value) {
        if (Test-Path -LiteralPath $f.Name) { Remove-Item -LiteralPath $f.Name -Force }
      } elseif (Test-Path -LiteralPath $f.Name) {
        # (Written into the file that is there: its rights are kept.)
        [IO.File]::WriteAllBytes($f.Name, [Convert]::FromBase64String("$($f.Value)"))
      } else {
        Write-AdminOnlyFile $f.Name ([Convert]::FromBase64String("$($f.Value)"))
      }
    }
  }
  foreach ($d in @($u.folders.PSObject.Properties)) {
    Invoke-UndoStep $d.Name {
      if (Test-Path -LiteralPath $d.Name) { Remove-Item -LiteralPath $d.Name -Recurse -Force }
      if ($null -ne $d.Value) {
        [void][IO.Directory]::CreateDirectory($d.Name, (New-AdminOnlyFolderSecurity))
        foreach ($f in @($d.Value.PSObject.Properties)) { Write-AdminOnlyFile (Join-Path $d.Name $f.Name) ([Convert]::FromBase64String("$($f.Value)")) }
      }
    }
  }
  Invoke-UndoStep 'sshd' {
    if (& $has 'addedOpenSsh') {
      Stop-Service sshd -Force -ErrorAction SilentlyContinue
      $cap = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' } | Select-Object -First 1
      if ($cap -and $cap.State -eq 'Installed') { Remove-WindowsCapability -Online -Name $cap.Name | Out-Null }
    } elseif (& $has 'startedSshd') {
      Stop-Service sshd -Force -ErrorAction SilentlyContinue
      $type = if ("$($did.startedSshd)" -in 'Manual', 'Disabled', 'Automatic') { "$($did.startedSshd)" } else { 'Manual' }
      Set-Service -Name sshd -StartupType $type
    } elseif ((Get-Service -Name sshd -ErrorAction SilentlyContinue) -and (Get-Service sshd).Status -eq 'Running') {
      Restart-Service sshd
    }
  }
  Invoke-UndoStep 'the firewall rule' {
    if (& $has 'addedFirewallRule') { Remove-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -ErrorAction SilentlyContinue }
  }
  Remove-Item -LiteralPath $UndoPath -Force -ErrorAction SilentlyContinue
  Write-HostLog 'Rollback done'
}

# The MSI's install finished: the run's undo record goes (a later rollback finds none of this run's).
function Invoke-Commit {
  Assert-Elevated
  if ($null -ne (Read-Undo)) { Remove-Item -LiteralPath $UndoPath -Force }
}

# ── Uninstall ──

# ── Attended: the time limit ──

# TightVNC has no limit of its own on how long a connection may last. In attended mode the Host's task
# runs EnforceLimit every minute as SYSTEM: a connection to the VNC server older than the limit is ended
# (TightVNC's service restarted; attended mode has one connection at a time), and that is logged. In
# unattended mode there is no task.
function Set-AttendLimitTask($Settings, $State) {
  Unregister-ScheduledTask -TaskName $LimitTaskName -Confirm:$false -ErrorAction SilentlyContinue
  $State.attendLimitTask = $false
  if ($Settings.mode -ne 'attended') {
    if (Test-Path $LimitScriptPath) { Remove-Item $LimitScriptPath -Force }
    return
  }
  Write-AdminOnlyFile $LimitScriptPath ([IO.File]::ReadAllBytes($PSCommandPath))
  $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Action EnforceLimit -AttendLimit {1} -VncPort {2} -DataDir "{3}"' -f `
    $LimitScriptPath, $Settings.attendLimit, $VncPort, $DataDir
  Register-LimitTask $ps $arguments
  $State.attendLimitTask = $true
  Write-HostLog "Attended: a connection may last $($Settings.attendLimit) minutes"
}

# The time limit's task: [Execute] with [Arguments] as SYSTEM, every minute.
function Register-LimitTask([string]$Execute, [string]$Arguments) {
  $action = New-ScheduledTaskAction -Execute $Execute -Argument $Arguments
  $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
  $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
  $options = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
  Register-ScheduledTask -TaskName $LimitTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $options | Out-Null
}

function Invoke-AttendLimit {
  Assert-Elevated
  $since = (Get-Date).AddMinutes(-$AttendLimit)
  $over = @(Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $VncPort -State Established -ErrorAction SilentlyContinue |
    Where-Object { $_.CreationTime -lt $since })
  if ($over.Count -eq 0) { return }
  Restart-Service tvnserver -Force
  Write-HostLog "Attended: a connection reached the $AttendLimit-minute limit and was ended"
}

function Uninstall-Host {
  Assert-Elevated
  $state = Read-State
  Write-HostLog 'Uninstall'
  Unregister-ScheduledTask -TaskName $LimitTaskName -Confirm:$false -ErrorAction SilentlyContinue
  if (Test-Path $LimitScriptPath) { Remove-Item $LimitScriptPath -Force }
  Remove-OwnScreen
  $tvn = Join-Path $TightVncDir 'tvnserver.exe'
  if (Get-Service -Name tvnserver -ErrorAction SilentlyContinue) {
    Stop-Service tvnserver -Force -ErrorAction SilentlyContinue
    if (Test-Path $tvn) { & $tvn -remove -silent | Out-Null } else { & sc.exe delete tvnserver | Out-Null }
  }
  # What TightVNC left running from its folder (a session's helper): stopped, so its files can go.
  $dir = (Resolve-Path $TightVncDir -ErrorAction SilentlyContinue)
  if ($dir) {
    Get-Process -Name tvnserver, hookldr -ErrorAction SilentlyContinue |
      Where-Object { $_.Path -and $_.Path.StartsWith("$dir", [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force
  }
  if (Test-Path $TvnKey) { Remove-Item -Path 'HKLM:\SOFTWARE\TightVNC' -Recurse -Force }
  if (Test-Path $SshdConfig) { Set-SshdBlock @() }
  foreach ($p in $CaPath, $PrincipalsDir) { if (Test-Path $p) { Remove-Item $p -Recurse -Force } }
  if ($state -and $state.addedKeys -and (Test-Path $AdminKeysPath)) {
    $kept = @(Get-Content $AdminKeysPath | Where-Object { $_.Trim() -ne '' -and @($state.addedKeys) -notcontains $_.Trim() })
    if ($kept.Count -gt 0) { Write-Utf8NoBom $AdminKeysPath (($kept -join "`r`n") + "`r`n"); Set-AdminOnly $AdminKeysPath }
    else { Remove-Item $AdminKeysPath -Force }
  }
  if ($state -and $state.PSObject.Properties['addedFirewallRule'] -and $state.addedFirewallRule) {
    Remove-NetFirewallRule -Name 'ZestSSH-Host-SSH-In' -ErrorAction SilentlyContinue
  }
  if ($state -and $state.rdpTurnedOn) {
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 1
  }
  if ($state -and $state.addedOpenSsh) {
    Stop-Service sshd -Force -ErrorAction SilentlyContinue
    $cap = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' } | Select-Object -First 1
    if ($cap -and $cap.State -eq 'Installed') { Remove-WindowsCapability -Online -Name $cap.Name | Out-Null }
  } elseif ($state -and $state.PSObject.Properties['startedSshd'] -and $state.startedSshd -and (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
    # The Host started it: stopped again, and started as it was before.
    Stop-Service sshd -Force -ErrorAction SilentlyContinue
    $before = if ($state.PSObject.Properties['sshdStartTypeBefore'] -and $state.sshdStartTypeBefore -in 'Manual', 'Disabled', 'Automatic') { $state.sshdStartTypeBefore } else { 'Manual' }
    Set-Service -Name sshd -StartupType $before
  } elseif (Get-Service -Name sshd -ErrorAction SilentlyContinue) {
    Restart-Service sshd
  }
  foreach ($p in $HostJsonPath, $VncSecretPath, $StatePath, $UndoPath) { if (Test-Path $p) { Remove-Item $p -Force } }
  Write-HostLog 'Uninstall done'
}

# ── Status ──

function Get-HostStatus {
  $listen = @()
  try { $listen = @(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object { $_.LocalPort -in 22, $VncPort, 5800, 3389, $OwnScreenPort } | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" }) } catch { }
  # (A service that is not there: an empty status, not an error of the strict mode.)
  $status = { param($name) $s = Get-Service -Name $name -ErrorAction SilentlyContinue; if ($s) { "$($s.Status)" } else { '' } }
  return [ordered]@{
    host = (Test-Path $HostJsonPath)
    sshd = & $status 'sshd'
    tvnserver = & $status 'tvnserver'
    ownScreen = & $status $OwnScreenService
    attendLimitTask = [bool](Get-ScheduledTask -TaskName $LimitTaskName -ErrorAction SilentlyContinue)
    listening = $listen
    state = Read-State
  } | ConvertTo-Json -Depth 4
}

switch ($Action) {
  'Install' { Install-Host }
  'Uninstall' { Uninstall-Host }
  'Status' { Get-HostStatus }
  'EnforceLimit' { Invoke-AttendLimit }
  'Rollback' { Invoke-Rollback }
  'Commit' { Invoke-Commit }
}
