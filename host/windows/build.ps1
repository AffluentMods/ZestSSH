<#
  Builds ZestSSH-Host-<version>.msi (5.0, step 6.1).

  The Host's own screen server (version B, host/rdp) goes in too: built here first with
  `cargo build --release --locked` in host/rdp (the crates its Cargo.lock names, nothing newer; its
  .cargo/config.toml links the C runtime in, so it runs where there is no Visual C++ runtime), or give the
  path of one built already with -RdpExe.

  -TestRollback 1 builds a test MSI only (for tool/host/test_windows_host_msi_vm.ps1): with WiX's
  WixFailWhenDeferred, an install given WIXFAILWHENDEFERRED=1 fails at its end, after the script ran, so
  that its rollback can be seen. Never ship one.

  Needs WiX 5 (`dotnet tool install --global wix --version 5.0.2`, then
  `wix extension add --global WixToolset.Util.wixext/5.0.2`). TightVNC Server's MSI is downloaded from
  tightvnc.com, checked against its pinned SHA-256 and signer, and unpacked (an administrative install,
  which installs nothing); only the server's files go into the Host's MSI.

  Unsigned: code signing needs the owner's certificate (signtool, after this).
#>
param(
  [string]$Version = '0.1.0',
  [string]$OutDir = (Join-Path $PSScriptRoot 'out'),
  [string]$RdpExe = '',
  [ValidateSet('0', '1')]
  [string]$TestRollback = '0'
)
$ErrorActionPreference = 'Stop'

if ($RdpExe -eq '') {
  $rdpDir = Join-Path $PSScriptRoot '..\rdp'
  Push-Location $rdpDir
  # (cargo says what it does on its error stream: not an error unless its exit code says so.)
  $ErrorActionPreference = 'Continue'
  try {
    & cargo build --release --locked --bin zestssh-host-rdp
    if ($LASTEXITCODE -ne 0) { throw 'cargo build --release --locked failed in host/rdp.' }
  } finally { Pop-Location; $ErrorActionPreference = 'Stop' }
  $RdpExe = Join-Path $rdpDir 'target\release\zestssh-host-rdp.exe'
}

$TightVncVersion = '2.8.85'
$TightVncSha256 = 'D8FBED7B27EBAB86DF6F780F6E86F723668F3715CEE521CCAA4568812AEF5F3E'
$TightVncSigner = 'CN=GlavSoft OOO'

$work = Join-Path $OutDir 'work'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$msi = Join-Path $work "tightvnc-$TightVncVersion-gpl-setup-64bit.msi"
if (-not (Test-Path $msi)) {
  Invoke-WebRequest -UseBasicParsing -OutFile $msi -Uri "https://www.tightvnc.com/download/$TightVncVersion/tightvnc-$TightVncVersion-gpl-setup-64bit.msi"
}
if ((Get-FileHash $msi -Algorithm SHA256).Hash -ne $TightVncSha256) { throw "TightVNC's MSI is not the one pinned ($TightVncSha256)." }
$sig = Get-AuthenticodeSignature $msi
if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate.Subject.StartsWith($TightVncSigner)) { throw "TightVNC's MSI is not signed by $TightVncSigner." }

$unpacked = Join-Path $work 'tightvnc'
if (-not (Test-Path (Join-Path $unpacked 'PFiles\TightVNC\tvnserver.exe'))) {
  $p = Start-Process msiexec.exe -ArgumentList @('/a', "`"$msi`"", '/qn', "TARGETDIR=`"$unpacked`"") -Wait -PassThru
  if ($p.ExitCode -ne 0) { throw "Unpacking TightVNC's MSI failed ($($p.ExitCode))." }
}
$tvn = Join-Path $unpacked 'PFiles\TightVNC'

if (-not (Test-Path $RdpExe)) { throw "The Host's screen server is not at ${RdpExe}: run cargo build --release in host/rdp first." }
$rdp = Split-Path (Resolve-Path $RdpExe) -Parent

$out = Join-Path $OutDir $(if ($TestRollback -eq '1') { "ZestSSH-Host-$Version-TEST-ROLLBACK.msi" } else { "ZestSSH-Host-$Version.msi" })
& wix build (Join-Path $PSScriptRoot 'ZestSSHHost.wxs') -arch x64 -d "Version=$Version" -d "TestRollback=$TestRollback" `
  -ext WixToolset.Util.wixext -bindpath "host=$PSScriptRoot\" -bindpath "tvn=$tvn\" -bindpath "rdp=$rdp\" -o $out
if ($LASTEXITCODE -ne 0) { throw 'wix build failed.' }
Write-Host "Built $out ($((Get-FileHash $out -Algorithm SHA256).Hash))"
