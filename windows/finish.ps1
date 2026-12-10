# Nexora engine build: packs the finished build into a zip, checks it and writes what to take away.
# Run it after build.ps1 finished without an error.
#
#   .\finish.ps1 -Root C:\nx
#
# Result, in <Root>\out:  the engine zip, engine-release.json (version, size, SHA-256, patches), the build log copy.
# Take the zip and the json to the other PC (USB stick or a cloud drive).

param([string]$Root = 'C:\nx')

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$pins = Read-Pins
$work = Join-Path $Root 'ucw'
$out = Join-Path $Root 'out'

$python = Find-Python
if (-not (Test-PythonVersion $python $pins.python.minimum)) { throw 'Python is missing.' }
if (-not (Test-Path (Join-Path $work 'build\src\out\Default\chrome.exe'))) { throw 'chrome.exe was not built. Run build.ps1 first.' }
if (-not (Test-Path (Join-Path $work 'build\src\out\Default\mini_installer.exe'))) { throw 'mini_installer.exe was not built (package.py needs it). Run build.ps1 -Resume.' }

Say 'DO' 'Packing the zip (package.py)'
Push-Location $work
try { Invoke-Native $python @('package.py') } finally { Pop-Location }

$zip = Get-ChildItem (Join-Path $work 'build') -Filter '*_windows_x64.zip' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $zip) { throw 'package.py did not make a zip.' }
New-Item -ItemType Directory -Force -Path $out | Out-Null
Copy-Item $zip.FullName (Join-Path $out $zip.Name) -Force
$zipPath = Join-Path $out $zip.Name

# Check the zip by unpacking it and starting the browser from it.
$check = Join-Path $Root 'check'
Remove-Tree $check
New-Item -ItemType Directory -Force -Path $check | Out-Null
Say 'DO' 'Unpacking the zip to check it'
Invoke-Native 'tar' @('-xf', $zipPath, '-C', $check)
# The archive holds one folder with chrome.exe inside (the app expects that); find it either way.
$exe = Get-ChildItem $check -Recurse -Filter 'chrome.exe' | Select-Object -First 1
if (-not $exe) { throw 'There is no chrome.exe in the zip.' }
$inner = $exe.Directory.FullName
$folder = ''
if ($inner -ne $check) { $folder = $exe.Directory.Name }
& (Join-Path $PSScriptRoot 'smoke-test.ps1') -Folder $inner -Version $pins.chromium
$smoke = $LASTEXITCODE
Remove-Tree $check
if ($smoke -ne 0) { throw 'The smoke test failed. Do not use this build.' }

$hash = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower()
$patches = @()
$record = Join-Path $work 'NEXORA_SOURCE.txt'
if (Test-Path $record) { $patches = @(Get-Content $record) }
$release = [ordered]@{
  chromium = $pins.chromium
  file     = $zip.Name
  folder   = $folder
  bytes    = (Get-Item $zipPath).Length
  sha256   = $hash
  builtAt  = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  source   = $patches
}
$release | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $out 'engine-release.json') -Encoding UTF8
$latest = Get-ChildItem (Join-Path $Root 'logs') -Filter 'build-*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($latest) { Copy-Item $latest.FullName (Join-Path $out 'last-build.log') -Force }

Say 'OK' ('Done: ' + $zipPath)
Say 'OK' ('SHA-256: ' + $hash)
Say 'INFO' ('Take the files in ' + $out + ' to the other PC.')
