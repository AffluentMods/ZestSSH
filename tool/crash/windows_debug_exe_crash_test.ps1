# Crash reports on Windows (windows/runner/crash_report.cpp): runs a Debug
# build's zestssh.exe with --zest-crash-test=<how> (compiled into Debug builds
# only), each time with LOCALAPPDATA pointed at a folder of the test's own (the
# real app data is never touched), and checks the report it leaves: the format,
# the right exception, a frame in zestssh.exe, nothing of the machine's paths,
# the minidump only when keep-dumps exists.
#   flutter build windows --debug, then
#   powershell -NoProfile -File tool\crash\windows_debug_exe_crash_test.ps1 [-Exe <path>] [-Sample <dir>]
param(
  [string]$Exe = (Join-Path $PSScriptRoot '..\..\build\windows\x64\runner\Debug\zestssh.exe'),
  [string]$Sample = ''
)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$work = Join-Path ([IO.Path]::GetTempPath()) ("zest-crash-test-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
$script:pass = 0; $script:fail = 0
function Ok($m) { $script:pass++; Write-Output "PASS $m" }
function Bad($m) { $script:fail++; Write-Output "FAIL $m" }

function Check-Crash($how, $kind, $code, [switch]$keepDumps) {
  $local = Join-Path $work $how
  $folder = Join-Path $local 'com.affluentlabs.zestssh\crash-reports'
  if ($keepDumps) { New-Item -ItemType Directory -Path $folder -Force | Out-Null; New-Item -ItemType File (Join-Path $folder 'keep-dumps') | Out-Null }
  $saved = $env:LOCALAPPDATA
  $env:LOCALAPPDATA = $local
  try {
    $p = Start-Process -FilePath $Exe -ArgumentList "--zest-crash-test=$how" -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit(60000)) { $p.Kill(); Bad "${how}: still running after 60 s"; return }
  } finally { $env:LOCALAPPDATA = $saved }
  $exit = '0x{0:x8}' -f $p.ExitCode
  if ($exit -eq $code) { Ok "${how}: ended with $code as before" } else { Bad "${how}: ended with $exit, not $code" }
  $reports = @(Get-ChildItem -Path $folder -Filter 'report-*.txt' -ErrorAction SilentlyContinue)
  if ($reports.Count -ne 1) { Bad "${how}: $($reports.Count) reports in $folder"; return }
  Ok "${how}: one report"
  $r = $reports[0]
  if ($r.Name -match '^report-\d{8}T\d{6}Z\.txt$') { Ok "${how}: file name $($r.Name)" } else { Bad "${how}: file name $($r.Name)" }
  if (Test-Path ($r.FullName -replace '\.txt$', '.new')) { Ok "${how}: .new marker" } else { Bad "${how}: no .new marker" }
  $text = [IO.File]::ReadAllText($r.FullName)
  $lines = $text -split "`n"
  if ($lines[0] -eq 'ZestSSH crash report 1') { Ok "${how}: first line" } else { Bad "${how}: first line '$($lines[0])'" }
  if ($text.EndsWith("end`n")) { Ok "${how}: complete" } else { Bad "${how}: no end line" }
  if ($text -notmatch "`r") { Ok "${how}: LF line ends" } else { Bad "${how}: CR in the report" }
  foreach ($want in @('source: windows-runner', 'arch: x86_64', "kind: $kind")) {
    if ($lines -contains $want) { Ok "${how}: $want" } else { Bad "${how}: no '$want'" }
  }
  if ($lines -match '^app: \d+\.\d+\.\d+\+\d+$') { Ok "${how}: app" } else { Bad "${how}: app" }
  if ($lines -match '^os: Windows 10\.0\.\d+$') { Ok "${how}: os" } else { Bad "${how}: os" }
  if (($lines -match '^uptime-ms: \d+$') -and ($lines -match '^thread: \d+$') -and ($lines -match '^time: \d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$')) { Ok "${how}: time, uptime, thread" } else { Bad "${how}: time, uptime or thread" }
  if ($lines -match '^  \d+ zestssh\.exe\+0x[0-9a-f]+$') { Ok "${how}: a frame in zestssh.exe" } else { Bad "${how}: no frame in zestssh.exe" }
  if ($lines -match '^  zestssh\.exe pdb=zestssh\.pdb:[0-9A-F]{32}:\d+ time=0x[0-9a-f]{8} size=0x[0-9a-f]+$') { Ok "${how}: module with its PDB id" } else { Bad "${how}: module line" }
  $exeDir = Split-Path $Exe
  $named = @($env:USERPROFILE, $env:LOCALAPPDATA, $local, $exeDir, 'Users\', 'C:\') | Where-Object { $_ -and $text.Contains($_) }
  if (-not $named) { Ok "${how}: no path" } else { Bad "${how}: names $($named -join ', ')" }
  if ($text.Contains('--zest-crash-test')) { Bad "${how}: the command line is in it" } else { Ok "${how}: no command line" }
  $dump = $r.FullName -replace '\.txt$', '.dmp'
  if ($keepDumps) {
    if ((Test-Path $dump) -and ($lines -contains "dump: $(Split-Path $dump -Leaf)")) { Ok "${how}: minidump written and named ($((Get-Item $dump).Length) bytes)" } else { Bad "${how}: no minidump" }
  } else {
    if (-not (Test-Path $dump) -and -not ($lines -match '^dump: ')) { Ok "${how}: no minidump without keep-dumps" } else { Bad "${how}: a minidump without keep-dumps" }
  }
  if ($Sample -and $how -eq 'access-violation') { New-Item -ItemType Directory -Path $Sample -Force | Out-Null; Copy-Item $r.FullName (Join-Path $Sample 'windows-access-violation.txt') }
  Write-Output ($text -split "`n" | Select-Object -First 14 | ForEach-Object { "    | $_" })
}

Check-Crash 'access-violation' 'EXCEPTION_ACCESS_VIOLATION' '0xc0000005'
Check-Crash 'thread-access-violation' 'EXCEPTION_ACCESS_VIOLATION' '0xc0000005'
Check-Crash 'stack-overflow' 'EXCEPTION_STACK_OVERFLOW' '0xc00000fd'
Check-Crash 'illegal-instruction' 'EXCEPTION_ILLEGAL_INSTRUCTION' '0xc000001d'
Check-Crash 'abort' 'SIGABRT' '0x00000003'
# Again with keep-dumps, in a folder of its own.
Remove-Item -Recurse -Force (Join-Path $work 'thread-access-violation')
Check-Crash 'thread-access-violation' 'EXCEPTION_ACCESS_VIOLATION' '0xc0000005' -keepDumps

Write-Output "passed $script:pass, failed $script:fail"
Remove-Item -Recurse -Force $work
if ($script:fail -ne 0) { exit 1 }
