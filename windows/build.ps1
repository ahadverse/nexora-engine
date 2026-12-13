# Nexora engine build: prepares the source, applies the patches and builds the browser.
# Normally run.ps1 calls this; it can also be run by hand, in PowerShell as administrator.
#
#   .\build.ps1 -Root C:\nx            first run: downloads the source, applies the patches, builds
#   .\build.ps1 -Root C:\nx -Resume    continues the compile where it stopped (the source stays as it is)
#   .\build.ps1 -Root C:\nx -Clean     throws the prepared source away (keeps the downloaded tools)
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
  Say 'OK' 'The prepared source is gone. The downloaded tools were kept.'
  return
}

if (-not (Test-Admin)) { throw 'Run this in PowerShell as administrator.' }
$python = Find-Python
if (-not (Test-PythonVersion $python $pins.python.minimum)) { throw 'Python is missing. Run setup-tools.ps1 -Apply first.' }
$vcvars = Find-VcVars
if (-not $vcvars) { throw 'Visual Studio with the C++ tools was not found. Run setup-tools.ps1 -Apply first.' }

$drive = Get-PSDrive -Name ($Root.Substring(0, 1)) -PSProvider FileSystem
$freeGb = [math]::Round($drive.Free / 1GB, 0)
# Only before the first run: a resumed build has its own files on the drive already.
if (-not $Resume -and $freeGb -lt $pins.disk.minimumFreeGb) { throw ('Only ' + $freeGb + ' GB free on ' + $drive.Name + ': a build needs ' + $pins.disk.minimumFreeGb + ' GB.') }

New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ('build-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
$jobs = ''
if ($Threads -gt 0) { $jobs = ' -j ' + $Threads }

Import-VsEnv $vcvars
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = '0'
Set-ChromiumGit
# Must come after Import-VsEnv, which replaces PATH. gn looks for "python3" and finds only the Store shortcut otherwise.
$python3 = Initialize-BuildPython $python
Say 'OK' ('"python3" is ' + $python3)

# Set when a resumed run still has to generate the build files (the first run stopped at "gn gen").
$generate = $null
if ($Resume) {
  foreach ($need in @('out\Default\args.gn', 'out\Default\gn.exe', 'third_party\rust-toolchain\bin\bindgen.exe', 'third_party\rust-toolchain\crubit\bin\cc_bindings_from_rs.exe')) {
    if (-not (Test-Path (Join-Path $source $need))) { throw ('Cannot resume: ' + $need + ' is missing, so the first run did not get as far as the compile. Use -Clean and run again without -Resume.') }
  }
  $ninja = Join-Path $source 'third_party\ninja\ninja.exe'
  $command = '"' + $ninja + '" -C out\Default chrome chromedriver mini_installer' + $jobs
  $folder = $source
  # build.py runs "gn gen" after it has built gn.exe and before ninja. If it stopped in between there is no
  # build.ninja yet, and ninja alone would say so. Do that one step here (about a minute or two).
  if (-not (Test-Path (Join-Path $source 'out\Default\build.ninja'))) {
    $generate = '"' + (Join-Path $source 'out\Default\gn.exe') + '" gen out\Default --fail-on-unused-args'
    Say 'INFO' 'The build files are not generated yet: running gn gen first'
  }
  Say 'INFO' 'Continuing the compile'
} else {
  if (Test-Path (Join-Path $source 'BUILD.gn')) { throw 'The source is already prepared. Use -Resume to continue the compile, or -Clean to start over.' }
  # Chromium's source is taken with git, as the official build of the Windows packaging repo does it.
  # (build.py --tarball, the other way, is not what that repo builds and checks.)
  $command = '"' + $python + '" build.py' + $jobs
  $folder = $work
  Say 'INFO' 'First run: download, prepare, patch, build'
}

Say 'INFO' ('Log: ' + $log)
Say 'INFO' 'To pause: press Ctrl+C or close this window. To continue: run it again.'
Start-StayAwake
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
  $code = 0
  if ($generate) { $code = Invoke-Logged $generate $source $log 20 }
  if ($code -eq 0) {
    $code = Invoke-Logged $command $folder $log
    # A cut connection during the large download is the likeliest way a first run fails. build.py can be started
    # again there: ungoogled-chromium's clone.py resets the source it has and goes on. Once files have been pruned
    # and patched that is not safe any more, so only a failure before "Unpacking downloads" is tried again.
    for ($retry = 1; $retry -le 2 -and $code -ne 0 -and -not $Resume; $retry++) {
      if (Select-String -Path $log -SimpleMatch 'Unpacking downloads' -Quiet) { break }
      Say 'WARN' ('The download stopped (exit code ' + $code + '). Trying again in 2 minutes (' + $retry + ' of 2).')
      Start-Sleep -Seconds 120
      $code = Invoke-Logged $command $folder $log
    }
  }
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
