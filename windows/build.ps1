# Nexora engine build: prepares the source, applies the patches and builds the browser.
# Normally run.ps1 calls this; it can also be run by hand, in PowerShell as administrator.
#
#   .\build.ps1 -Root C:\nx            first run: downloads the source, applies the patches, builds
#   .\build.ps1 -Root C:\nx -Resume    continues the compile where it stopped (the source stays as it is)
#   .\build.ps1 -Root C:\nx -Clean     throws the prepared source away (keeps the download)
#
# Pause: Ctrl+C or close the window. Continue: run it again (with -Resume once the compile has started).
# Everything is written to <Root>\logs\build-*.log.
#
# -Threads  how many compile jobs run at once (0 = ninja decides; fewer keeps the PC more usable)

param(
  [string]$Root = 'C:\nx',
  [switch]$Resume,
  [switch]$Clean,
  [int]$Threads = 0
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$pins = Read-Pins

$work = Join-Path $Root 'ucw'
$buildDir = Join-Path $work 'build'
$source = Join-Path $buildDir 'src'
$logDir = Join-Path $Root 'logs'
if (-not (Test-Path (Join-Path $work 'build.py'))) { throw 'The build scripts are not there. Run get-source.ps1 first.' }

if ($Clean) {
  if (Test-Path $buildDir) {
    foreach ($item in (Get-ChildItem $buildDir -Force | Where-Object { $_.Name -ne 'download_cache' })) {
      if ($item.PSIsContainer) { Remove-Tree $item.FullName } else { Remove-Item $item.FullName -Force }
    }
  }
  Say 'OK' 'The prepared source is gone. The downloaded archive was kept.'
  return
}

if (-not (Test-Admin)) { throw 'Run this in PowerShell as administrator.' }
$python = Find-Python
if (-not (Test-PythonVersion $python $pins.python.minimum)) { throw 'Python is missing. Run setup-tools.ps1 -Apply first.' }
$vcvars = Find-VcVars
if (-not $vcvars) { throw 'Visual Studio with the C++ tools was not found. Run setup-tools.ps1 -Apply first.' }

$drive = Get-PSDrive -Name ($Root.Substring(0, 1)) -PSProvider FileSystem
$freeGb = [math]::Round($drive.Free / 1GB, 0)
if ($freeGb -lt $pins.disk.minimumFreeGb) { throw ('Only ' + $freeGb + ' GB free on ' + $drive.Name + ': a build needs ' + $pins.disk.minimumFreeGb + ' GB.') }

New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ('build-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
$jobs = ''
if ($Threads -gt 0) { $jobs = ' -j ' + $Threads }

Import-VsEnv $vcvars
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = '0'

if ($Resume) {
  foreach ($need in @('out\Default\args.gn', 'out\Default\gn.exe', 'third_party\rust-toolchain\bin\bindgen.exe')) {
    if (-not (Test-Path (Join-Path $source $need))) { throw ('Cannot resume: ' + $need + ' is missing, so the first run did not get as far as the compile. Use -Clean and run again without -Resume.') }
  }
  $ninja = Join-Path $source 'third_party\ninja\ninja.exe'
  $command = '"' + $ninja + '" -C out\Default chrome chromedriver mini_installer' + $jobs
  $folder = $source
  Say 'INFO' 'Continuing the compile'
} else {
  if (Test-Path (Join-Path $source 'BUILD.gn')) { throw 'The source is already prepared. Use -Resume to continue the compile, or -Clean to start over.' }
  $command = '"' + $python + '" build.py --tarball' + $jobs
  $folder = $work
  Say 'INFO' 'First run: download, prepare, patch, build'
}

Say 'INFO' ('Log: ' + $log)
Say 'INFO' 'To pause: press Ctrl+C or close this window. To continue: run it again.'
Start-StayAwake
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
  $code = Invoke-Logged $command $folder $log
} finally {
  Stop-StayAwake
}
$watch.Stop()
$time = $watch.Elapsed.ToString('hh\:mm\:ss')
if ($code -ne 0) {
  Say 'FAIL' ('The build stopped with exit code ' + $code + ' after ' + $time + '. The last lines of the log:')
  Get-Content $log -Tail 40 | ForEach-Object { Write-Host $_ }
  exit $code
}
Say 'OK' ('The build finished in ' + $time + '.')
