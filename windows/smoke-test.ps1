# Nexora engine build: a short check of a browser folder (an extracted engine).
# It starts the browser without a window, with fingerprint switches, and reads what a page sees.
#
#   powershell -ExecutionPolicy Bypass -File .\smoke-test.ps1 -Folder C:\path\to\engine -Version 148.0.7778.215

param(
  [Parameter(Mandatory = $true)][string]$Folder,
  [string]$Version = ''
)

$ErrorActionPreference = 'Stop'
$chrome = Join-Path $Folder 'chrome.exe'
if (-not (Test-Path $chrome)) { throw ('chrome.exe is not in ' + $Folder) }
$failed = 0

function Check([bool]$ok, [string]$text) {
  if ($ok) { Write-Host ('OK    ' + $text) -ForegroundColor Green }
  else { Write-Host ('FAIL  ' + $text) -ForegroundColor Red; $script:failed++ }
}

$info = (Get-Item $chrome).VersionInfo.ProductVersion
Write-Host ('INFO  chrome.exe says ' + $info)
if ($Version) { Check ($info -eq $Version) ('Version is ' + $Version) }

# A page that writes what it sees into the page itself; --dump-dom prints it.
$script = 'document.body.textContent=[navigator.hardwareConcurrency,navigator.platform,navigator.webdriver,navigator.userAgent.indexOf("Chrome/")>0].join("|")'
$page = 'data:text/html,' + [uri]::EscapeDataString('<body><script>' + $script + '</script></body>')

function Read-Page([string[]]$flags) {
  $profile = Join-Path ([IO.Path]::GetTempPath()) ('nx-smoke-' + [guid]::NewGuid().ToString('N'))
  $out = Join-Path $profile 'out.txt'
  New-Item -ItemType Directory -Force -Path $profile | Out-Null
  $arguments = @('--headless=new', '--no-first-run', '--disable-gpu', ('--user-data-dir=' + $profile), '--dump-dom') + $flags + @($page)
  $process = Start-Process -FilePath $chrome -ArgumentList $arguments -Wait -PassThru -NoNewWindow -RedirectStandardOutput $out
  $text = if (Test-Path $out) { Get-Content $out -Raw } else { '' }
  cmd /c rmdir /s /q ('"' + $profile + '"')
  if ($process.ExitCode -ne 0 -and -not $text) { return '' }
  if ($text -match '<body>(.*?)</body>') { return $Matches[1] }
  return $text
}

$windows = Read-Page @('--fingerprint=1234', '--fingerprint-platform=windows', '--fingerprint-hardware-concurrency=12', '--disable-spoofing=canvas')
Write-Host ('INFO  Windows profile sees: ' + $windows)
$parts = $windows.Split('|')
Check ($parts.Count -ge 4) 'The page ran and answered'
if ($parts.Count -ge 4) {
  Check ($parts[0] -eq '12') 'CPU cores follow the switch (12)'
  Check ($parts[1] -eq 'Win32') 'Platform is Win32'
  Check ($parts[2] -ne 'true') 'navigator.webdriver is not true'
}

$mac = Read-Page @('--fingerprint=1234', '--fingerprint-platform=macos', '--fingerprint-platform-version=15.2.0', '--fingerprint-hardware-concurrency=8', '--disable-spoofing=canvas')
Write-Host ('INFO  macOS profile sees:   ' + $mac)
$parts = $mac.Split('|')
if ($parts.Count -ge 2) { Check ($parts[1] -eq 'MacIntel') 'A macOS profile says MacIntel' } else { Check $false 'The macOS page answered' }

if ($failed -gt 0) { Write-Host ($failed.ToString() + ' check(s) failed') -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed' -ForegroundColor Green
