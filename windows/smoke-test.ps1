# Nexora engine build: a short check of a browser folder (an extracted engine).
# It starts the browser without a window, with fingerprint switches, and reads what a page sees.
#
#   powershell -ExecutionPolicy Bypass -File .\smoke-test.ps1 -Folder C:\path\to\engine -Version 159.0.8154.58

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
$script = 'document.body.textContent=[navigator.hardwareConcurrency,navigator.platform,navigator.webdriver,navigator.userAgent.indexOf("Chrome/")>0,navigator.userAgentData?.brands.find(b=>b.brand==="Chromium")?.version].join("|")'
# A file, not a "data:" address: there a page is not a secure context and has no navigator.userAgentData.
$pageFile = Join-Path ([IO.Path]::GetTempPath()) ('nx-smoke-' + [guid]::NewGuid().ToString('N') + '.html')
Set-Content -Path $pageFile -Value ('<body><script>' + $script + '</script></body>') -Encoding ASCII
$page = ([uri]$pageFile).AbsoluteUri

# A text file as a string. An empty or missing file gives '' (Get-Content -Raw gives $null for an empty file).
function Read-Text([string]$path) {
  if (-not (Test-Path $path)) { return '' }
  $text = Get-Content $path -Raw
  if ($null -eq $text) { return '' }
  return [string]$text
}

# One start of the browser. Never throws. Gives: Page (what the page wrote), ExitCode, Errors (stderr), TimedOut.
function Start-Browser([string[]]$flags) {
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('nx-smoke-' + [guid]::NewGuid().ToString('N'))
  $profile = Join-Path $dir 'profile'
  $out = Join-Path $dir 'out.txt'
  $err = Join-Path $dir 'err.txt'
  New-Item -ItemType Directory -Force -Path $profile | Out-Null
  # --do-not-de-elevate: the builder runs as administrator, and Chromium started that way hands over to a new
  # copy of itself as the normal user and exits at once with code 0, so nothing it prints reaches this script.
  $arguments = @('--headless=new', '--no-first-run', '--disable-gpu', '--do-not-de-elevate', ('--user-data-dir="' + $profile + '"'), '--dump-dom') + $flags + @($page)
  $timedOut = $false
  $code = -1
  try {
    $process = Start-Process -FilePath $chrome -ArgumentList $arguments -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $process.Handle
    if (-not $process.WaitForExit(90000)) { $timedOut = $true; & taskkill /T /F /PID $process.Id | Out-Null }
    $process.WaitForExit()
    $code = $process.ExitCode
  } catch {
    Set-Content -Path $err -Value ('Could not start the browser: ' + $_.Exception.Message)
  }
  $text = Read-Text $out
  $errors = Read-Text $err
  cmd /c rmdir /s /q ('"' + $dir + '"')
  $answer = $text
  if ($text -match '(?s)<body>(.*?)</body>') { $answer = $Matches[1] }
  return [pscustomobject]@{ Page = $answer.Trim(); ExitCode = $code; Errors = $errors; TimedOut = $timedOut }
}

# What the page sees with these switches. When the browser says nothing, it tells why (so a failure is not a mystery):
# the exit code, its own error text, the same start without the fingerprint switches, and the same start with --no-sandbox.
function Read-Page([string[]]$flags) {
  $run = Start-Browser $flags
  if ($run.Page) { return $run.Page }

  $why = 'exit code ' + $run.ExitCode
  if ($run.TimedOut) { $why = 'no end after 90 seconds' }
  Write-Host ('INFO  The browser printed nothing (' + $why + '). Looking into it:')
  $logged = Start-Browser (@('--enable-logging=stderr') + $flags)
  $lines = @($logged.Errors -split "`r?`n" | Where-Object { $_ -ne '' } | Select-Object -Last 12)
  foreach ($line in $lines) { Write-Host ('INFO    browser: ' + $line) }
  if ($lines.Count -eq 0) { Write-Host 'INFO    browser: (it wrote no error text)' }

  $plain = Start-Browser @()
  if ($plain.Page) { Write-Host ('INFO    without the fingerprint switches it answers: ' + $plain.Page) }
  else { Write-Host 'INFO    without the fingerprint switches it says nothing either' }

  $loose = Start-Browser (@('--no-sandbox') + $flags)
  if ($loose.Page) {
    Write-Host 'WARN  It answers only with --no-sandbox. The sandbox does not start in this window (it runs as administrator).' -ForegroundColor Yellow
    Write-Host 'WARN  The app starts the engine as a normal user, so this check goes on with --no-sandbox.' -ForegroundColor Yellow
    return $loose.Page
  }
  Write-Host 'INFO    with --no-sandbox it says nothing either'
  return ''
}

$windows = Read-Page @('--fingerprint=1234', '--fingerprint-platform=windows', '--fingerprint-hardware-concurrency=12', '--disable-spoofing=canvas')
Write-Host ('INFO  Windows profile sees: ' + $windows)
$parts = $windows.Split('|')
Check ($parts.Count -ge 5) 'The page ran and answered'
if ($parts.Count -ge 5) {
  Check ($parts[0] -eq '12') 'CPU cores follow the switch (12)'
  Check ($parts[1] -eq 'Win32') 'Platform is Win32'
  Check ($parts[2] -ne 'true') 'navigator.webdriver is not true'
  # A site compares these two: userAgentData must name the engine's own major version.
  if ($Version) { Check ($parts[4] -eq $Version.Split('.')[0]) ('userAgentData names Chromium ' + $Version.Split('.')[0] + ' (it says ' + $parts[4] + ')') }
}

$mac = Read-Page @('--fingerprint=1234', '--fingerprint-platform=macos', '--fingerprint-platform-version=15.2.0', '--fingerprint-hardware-concurrency=8', '--disable-spoofing=canvas')
Write-Host ('INFO  macOS profile sees:   ' + $mac)
$parts = $mac.Split('|')
if ($parts.Count -ge 2) { Check ($parts[1] -eq 'MacIntel') 'A macOS profile says MacIntel' } else { Check $false 'The macOS page answered' }

Remove-Item $pageFile -Force -ErrorAction SilentlyContinue
if ($failed -gt 0) { Write-Host ($failed.ToString() + ' check(s) failed') -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed' -ForegroundColor Green
