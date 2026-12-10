# Nexora engine build: a rehearsal of the FIRST HOUR of the build, on any PC (also one that cannot compile).
# It fetches the pinned scripts, adds our patches, then runs upstream's build.py: download and hash check of
# the Chromium source, unpacking, removing binaries, applying every patch, domain substitution, writing
# args.gn. Then build.py needs Visual Studio; if this PC has none, it stops there. That is the expected end.
#
# Use it before a build day, and after every change of the patches: a patch that does not apply shows up here
# instead of on the build PC. The prepared source stays in <Root>\ucw\build\src for checking new patches.
#
#   powershell -ExecutionPolicy Bypass -File .\windows\rehearse.ps1 -Root E:\nx-rehearsal
#
# It asks for administrator rights (the source has symbolic links) and opens a window that shows the progress.

param([string]$Root = 'E:\nx-rehearsal')

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

if (-not (Test-Admin)) {
  Say 'INFO' 'Asking Windows for administrator rights (a new window opens and shows the progress).'
  $again = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', ('"' + $PSCommandPath + '"'), '-Root', ('"' + $Root + '"'))
  Start-Process -FilePath 'powershell.exe' -ArgumentList $again -Verb RunAs
  return
}

$pins = Read-Pins
$python = Find-Python
if (-not (Test-PythonVersion $python $pins.python.minimum)) { throw 'Python 3.11 or newer is needed.' }
if (-not (Find-SevenZip)) { throw '7-Zip is needed.' }
$shown = (& $python -m pip show httplib2 2>$null) | Out-String
if ($shown -notmatch ('Version:\s*' + [regex]::Escape($pins.python.httplib2))) { throw ('Run: python -m pip install httplib2==' + $pins.python.httplib2) }

$drive = Get-PSDrive -Name ($Root.Substring(0, 1)) -PSProvider FileSystem
$freeGb = [math]::Round($drive.Free / 1GB, 0)
Say 'INFO' ('Drive ' + $drive.Name + ': ' + $freeGb + ' GB free (the prepared source takes about 20 to 30 GB)')
if ($freeGb -lt 40) { throw 'At least 40 GB free space is needed for the rehearsal.' }

Say 'INFO' 'Step 1 of 2: scripts and patches'
& (Join-Path $PSScriptRoot 'get-source.ps1') -Root $Root

Say 'INFO' 'Step 2 of 2: download, unpack, patch (build.py). A progress line comes every 30 seconds.'
$work = Join-Path $Root 'ucw'
$source = Join-Path $work 'build\src'
if (Test-Path (Join-Path $source 'BUILD.gn')) {
  Say 'INFO' 'A prepared source is already there: it is thrown away first (the download is kept).'
  & (Join-Path $PSScriptRoot 'build.ps1') -Root $Root -Clean
}
$logDir = Join-Path $Root 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ('rehearsal-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
Say 'INFO' ('Log: ' + $log)
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = '0'
Start-StayAwake
$watch = [Diagnostics.Stopwatch]::StartNew()
try { $code = Invoke-Logged ('"' + $python + '" build.py --tarball') $work $log 30 } finally { Stop-StayAwake }
$time = $watch.Elapsed.ToString('hh\:mm\:ss')

$argsFile = Join-Path $source 'out\Default\args.gn'
Write-Host ''
if (Test-Path $argsFile) {
  Say 'OK' ('REHEARSAL PASSED in ' + $time + ': the source was downloaded, unpacked, patched, and args.gn was written.')
  if ($code -ne 0) { Say 'INFO' ('build.py then stopped with code ' + $code + ' where it needs Visual Studio. That is expected on a PC without it.') }
  Say 'INFO' 'args.gn:'
  Get-Content $argsFile | ForEach-Object { Write-Host ('  ' + $_) }
  exit 0
}
Say 'FAIL' ('REHEARSAL FAILED after ' + $time + ' (code ' + $code + '). The last lines of the log:')
Get-Content $log -Tail 60 | ForEach-Object { Write-Host $_ }
exit 1
