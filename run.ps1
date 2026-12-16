# Nexora engine: ONE command that builds the browser engine on a Windows PC.
#
#   powershell -ExecutionPolicy Bypass -File .\run.ps1
#
# It asks Windows for administrator rights, installs what is missing (after asking), fetches the
# pinned sources, builds, packs the zip and checks it. The result is in the "dist" folder.
#
# PAUSE:   press Ctrl+C or close the window. Nothing is lost.
# CONTINUE: run the same command again. It carries on where it stopped.
#           (If it stopped while the source was still being downloaded and prepared, that part is done again.)
# STATUS:  from another window, run .\status.ps1
#
# -Root      the short build folder (default C:\nx; it must stay between runs)
# -Threads   how many compile jobs at once (0 = all; 8 leaves the PC more usable)
# -Yes       do not ask before installing tools

# Exit codes (the window app reads them): 0 finished, 10 Windows must be restarted, 11 stopped by the user,
# 12 the version or patches changed and starting over needs a yes (-StartOver), anything else: failed.
#
# -Gui         called by the window app: never asks a question at the console
# -StartOver   agree to throw the prepared source away when the version or the patches changed

param(
  [string]$Root = 'C:\nx',
  [int]$Threads = 0,
  [switch]$Yes,
  [switch]$Gui,
  [switch]$StartOver
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
Get-ChildItem $here -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue
. (Join-Path $here 'windows\common.ps1')
$scripts = Join-Path $here 'windows'

# Administrator rights: ask for them and run again in a new window.
if (-not (Test-Admin)) {
  Say 'INFO' 'Asking Windows for administrator rights (a new window opens).'
  $again = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', ('"' + $PSCommandPath + '"'), '-Root', ('"' + $Root + '"'))
  if ($Threads -gt 0) { $again += @('-Threads', $Threads) }
  if ($Yes) { $again += '-Yes' }
  if ($StartOver) { $again += '-StartOver' }
  Start-Process -FilePath 'powershell.exe' -ArgumentList $again -Verb RunAs
  return
}

$pins = Read-Pins
$work = Join-Path $Root 'ucw'
$source = Join-Path $work 'build\src'
$dist = Join-Path $here 'dist'

Say 'INFO' ('Nexora engine: Chromium ' + $pins.chromium)
Say 'INFO' 'Pause: Ctrl+C or close the window. Continue: run the same command again.'

# The PC
$ramGb = [math]::Round((Get-CimInstance Win32_OperatingSystem).TotalVisibleMemorySize / 1MB, 1)
$driveLetter = $Root.Substring(0, 1)
$freeGb = [math]::Round((Get-PSDrive -Name $driveLetter -PSProvider FileSystem).Free / 1GB, 0)
Say 'INFO' ('Memory ' + $ramGb + ' GB, drive ' + $driveLetter + ': ' + $freeGb + ' GB free')
if ($ramGb -lt 16) { throw 'At least 16 GB of memory is needed.' }
$builtAlready = Test-Path (Join-Path $source 'out\Default\chrome.exe')
if ($freeGb -lt $pins.disk.minimumFreeGb -and -not (Test-Path $source)) { throw ('At least ' + $pins.disk.minimumFreeGb + ' GB free space is needed on ' + $driveLetter + ':.') }

# A restart that was asked for earlier
$marker = Join-Path $Root 'restart-advised.txt'
if (Test-Path $marker) {
  $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
  if ($boot -gt (Get-Item $marker).LastWriteTime) { Remove-Item $marker -Force }
  else { Say 'WARN' 'Restart Windows first (Visual Studio was installed), then run this command again.'; exit 10 }
}

# ---- Step 1 of 4: tools ----
Say 'INFO' 'Step 1 of 4: tools'
& (Join-Path $scripts 'setup-tools.ps1') -Root $Root -DefenderExclusion
$todo = $LASTEXITCODE
if ($todo -gt 0) {
  if (-not $Yes) {
    $answer = Read-Host 'These changes are made on this PC. Continue? (y/n)'
    if ($answer -notmatch '^[yY]') { Say 'INFO' 'Stopped. Nothing was changed.'; exit 11 }
  }
  & (Join-Path $scripts 'setup-tools.ps1') -Root $Root -DefenderExclusion -Apply
  if (Test-Path $marker) { Say 'WARN' 'Restart Windows now, then run this command again.'; exit 10 }
  & (Join-Path $scripts 'setup-tools.ps1') -Root $Root -DefenderExclusion
  if ($LASTEXITCODE -gt 0) { throw 'Some tools are still missing (see the list above).' }
}
if (Test-RebootPending) { Say 'WARN' 'Windows is waiting for a restart. Restart it, then run this command again.'; exit 10 }

# ---- Step 2 of 4: sources ----
Say 'INFO' 'Step 2 of 4: sources and patches'
$sha = [Security.Cryptography.SHA256]::Create()
$bytes = New-Object System.Collections.Generic.List[byte]
$inputs = @((Join-Path $here 'pins.json')) + @(Get-ChildItem (Join-Path $here 'patches') -File | Sort-Object Name | ForEach-Object { $_.FullName })
foreach ($file in $inputs) {
  $bytes.AddRange([IO.File]::ReadAllBytes($file))
  $bytes.AddRange([Text.Encoding]::UTF8.GetBytes((Split-Path $file -Leaf)))
}
$fingerprint = ([BitConverter]::ToString($sha.ComputeHash($bytes.ToArray()))).Replace('-', '').ToLower()
$stateFile = Join-Path $Root 'state.json'
$prepared = Test-Path (Join-Path $source 'BUILD.gn')
# The compile has started when these are there: the source was taken and every patch applied.
function Test-CompileStarted {
  foreach ($need in @('out\Default\args.gn', 'out\Default\gn.exe', 'third_party\rust-toolchain\bin\bindgen.exe', 'third_party\rust-toolchain\crubit\bin\cc_bindings_from_rs.exe')) {
    if (-not (Test-Path (Join-Path $source $need))) { return $false }
  }
  return $true
}
if ($prepared -and (Test-Path $stateFile)) {
  $state = Get-Content $stateFile -Raw | ConvertFrom-Json
  # Patches added since then go into the source as it is, and the compile goes on.
  $updated = $false
  if ($state.inputs -ne $fingerprint -and (Test-CompileStarted)) {
    & (Join-Path $scripts 'update-patches.ps1') -Root $Root
    if ($LASTEXITCODE -eq 0) {
      Set-Content -Path $stateFile -Value (@{ inputs = $fingerprint } | ConvertTo-Json) -Encoding UTF8
      $updated = $true
    }
  }
  if ($state.inputs -ne $fingerprint -and -not $updated) {
    Say 'WARN' 'The version or the patches changed since the source was prepared.'
    Say 'WARN' 'The source must be prepared again and everything compiled again (many hours).'
    if (-not $StartOver) {
      if ($Gui) { exit 12 }
      $answer = Read-Host 'Start over? (y/n)'
      if ($answer -notmatch '^[yY]') { Say 'INFO' 'Stopped. Nothing was changed.'; exit 11 }
    }
    & (Join-Path $scripts 'build.ps1') -Root $Root -Clean
    $prepared = $false
  }
}
& (Join-Path $scripts 'get-source.ps1') -Root $Root

# ---- Step 3 of 4: build ----
Say 'INFO' 'Step 3 of 4: build (the long part)'
if (Test-CompileStarted) {
  & (Join-Path $scripts 'build.ps1') -Root $Root -Resume -Threads $Threads
} else {
  # The first part (download, prepare, patch) did not finish before: do it again from a clean state.
  # A download that was cut can leave a folder that git cannot continue, so anything there goes.
  if (Test-Path $source) { & (Join-Path $scripts 'build.ps1') -Root $Root -Clean }
  Set-Content -Path $stateFile -Value (@{ inputs = $fingerprint } | ConvertTo-Json) -Encoding UTF8
  & (Join-Path $scripts 'build.ps1') -Root $Root -Threads $Threads
}
if ($LASTEXITCODE -ne 0) { throw 'The build did not finish.' }

# ---- Step 4 of 4: pack and check ----
Say 'INFO' 'Step 4 of 4: zip and check'
& (Join-Path $scripts 'finish.ps1') -Root $Root
New-Item -ItemType Directory -Force -Path $dist | Out-Null
Copy-Item (Join-Path $Root 'out\*') $dist -Force
Say 'OK' ('Done. The engine is in ' + $dist)
Say 'OK' 'Take the zip and engine-release.json from there (see RUN.txt for where to put them).'
exit 0
