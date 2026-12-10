# Nexora engine: shows how the build is going. Safe to run any time, in another window; it changes nothing.
#
#   powershell -ExecutionPolicy Bypass -File .\status.ps1

param([string]$Root = 'C:\nx')

$logDir = Join-Path $Root 'logs'
$source = Join-Path $Root 'ucw\build\src'
$log = $null
if (Test-Path $logDir) { $log = Get-ChildItem $logDir -Filter 'build-*.log' | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }

$running = @(Get-Process -Name 'ninja', 'python', 'clang-cl', 'lld-link' -ErrorAction SilentlyContinue).Count -gt 0
if ($running) { Write-Host 'Build:    running' -ForegroundColor Green }
else { Write-Host 'Build:    not running (paused, finished or stopped)' -ForegroundColor Yellow }

if (Test-Path (Join-Path $source 'out\Default\chrome.exe')) { Write-Host 'chrome.exe is built.' -ForegroundColor Green }

if (-not $log) { Write-Host 'No build log yet.'; return }
Write-Host ('Log:      ' + $log.FullName + '  (last written ' + $log.LastWriteTime.ToString('yyyy-MM-dd HH:mm') + ')')
$tail = @(Get-Content $log.FullName -Tail 200 -ErrorAction SilentlyContinue)
$step = $tail | Where-Object { $_ -match '^\[\d+/\d+\]' } | Select-Object -Last 1
if ($step -and $step -match '^\[(\d+)/(\d+)\]') {
  $percent = [math]::Round(100 * [int]$Matches[1] / [int]$Matches[2], 1)
  Write-Host ('Compile:  ' + $percent + '%  (' + $Matches[1] + ' of ' + $Matches[2] + ' steps)')
} else { Write-Host 'Compile:  not started yet (downloading or preparing the source)' }
Write-Host 'Last lines:'
$tail | Select-Object -Last 6 | ForEach-Object { Write-Host ('  ' + $_) }
