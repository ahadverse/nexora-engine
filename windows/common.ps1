# Shared helpers of the engine build scripts. Used with:  . "$PSScriptRoot\common.ps1"

function Say([string]$level, [string]$text) {
  $line = '{0,-5} {1}' -f $level, $text
  if ($level -eq 'FAIL') { Write-Host $line -ForegroundColor Red }
  elseif ($level -eq 'WARN') { Write-Host $line -ForegroundColor Yellow }
  elseif ($level -eq 'OK') { Write-Host $line -ForegroundColor Green }
  elseif ($level -eq 'DO') { Write-Host $line -ForegroundColor Cyan }
  else { Write-Host $line }
}

function Read-Pins {
  $path = Join-Path $PSScriptRoot '..\pins.json'
  return (Get-Content -Path $path -Raw | ConvertFrom-Json)
}

function Test-Admin {
  return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# A program that was just installed is not on this window's PATH yet.
function Update-SessionPath {
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}

# Runs a program and stops the script when it fails.
function Invoke-Native([string]$exe, [string[]]$arguments) {
  & $exe @arguments
  if ($LASTEXITCODE -ne 0) { throw ('"' + $exe + '" failed with exit code ' + $LASTEXITCODE) }
}

function Find-Git {
  $found = Get-Command git -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' } | Select-Object -First 1
  if ($found) { return $found.Source }
  foreach ($path in @('C:\Program Files\Git\cmd\git.exe')) { if (Test-Path $path) { return $path } }
  return $null
}

# The Microsoft Store shortcut named python.exe does not count.
function Find-Python {
  $found = Get-Command python -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' -and $_.Source -notlike '*\WindowsApps\*' } | Select-Object -First 1
  if ($found) { return $found.Source }
  foreach ($minor in @('313', '312', '311')) {
    foreach ($base in @($env:ProgramFiles, (Join-Path $env:LOCALAPPDATA 'Programs\Python'))) {
      $path = Join-Path $base ('Python' + $minor + '\python.exe')
      if (Test-Path $path) { return $path }
    }
  }
  return $null
}

function Test-PythonVersion([string]$python, [string]$minimum) {
  if (-not $python) { return $false }
  $ErrorActionPreference = 'Continue'
  $text = (& $python --version 2>&1) | Out-String
  if ($text -notmatch 'Python (\d+)\.(\d+)') { return $false }
  $need = $minimum.Split('.')
  $major = [int]$Matches[1]; $minor = [int]$Matches[2]
  return ($major -gt [int]$need[0]) -or ($major -eq [int]$need[0] -and $minor -ge [int]$need[1])
}

function Test-PythonModule([string]$python, [string]$name, [string]$version) {
  # "pip show" of a missing module writes a warning to stderr. In Windows PowerShell 5.1 with the scripts'
  # 'Stop' setting that stops the whole script (even with 2>$null), so inside this function errors only continue.
  $ErrorActionPreference = 'Continue'
  $shown = (& $python -m pip show $name 2>$null) | Out-String
  return $shown -match ('Version:\s*' + [regex]::Escape($version) + '\s')
}

# Chromium's build tools (gn, and the build steps that gn starts) run the program named "python3". A normal
# Python install has only "python.exe"; the only "python3.exe" on a Windows PC is the Microsoft Store shortcut,
# which just prints "Python was not found". So: put a copy of python.exe named python3.exe next to it (it must
# stay in that folder, it finds its libraries there) and make that folder the first one on PATH of this window.
# Everything started from here (build.py, gn, ninja, the compilers) inherits it. Then check what the name
# "python3" really gives, the way gn looks for it, so a mistake shows now and not hours into a build.
function Initialize-BuildPython([string]$python) {
  $folder = Split-Path $python -Parent
  $copy = Join-Path $folder 'python3.exe'
  if (-not (Test-Path $copy) -or ((Get-Item $copy).Length -ne (Get-Item $python).Length)) {
    Copy-Item -Path $python -Destination $copy -Force
  }
  $env:Path = $folder + ';' + $env:Path
  $ErrorActionPreference = 'Continue' # where.exe writes to stderr when it finds nothing; the check below reports that
  $first = @(& where.exe python3 2>$null) | Select-Object -First 1
  if (-not $first -or ([string]$first).Trim() -ne $copy) {
    throw ('The name "python3" does not lead to ' + $copy + ' (it leads to "' + $first + '"). The build tools would not find Python.')
  }
  $said = (& $copy --version) | Out-String
  if ($said -notmatch 'Python 3\.\d+') { throw ('"python3 --version" did not answer as Python 3: ' + $said) }
  return $copy
}

function Find-SevenZip {
  foreach ($path in @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')) { if (Test-Path $path) { return $path } }
  $found = Get-Command 7z -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' } | Select-Object -First 1
  if ($found) { return $found.Source }
  return $null
}

function Find-Vswhere {
  $path = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path $path) { return $path }
  return $null
}

function Find-VisualStudio {
  $vswhere = Find-Vswhere
  if (-not $vswhere) { return $null }
  $path = & $vswhere -products '*' -prerelease -latest -property installationPath
  if ($path) { return $path.Trim() }
  return $null
}

function Test-VsComponent([string]$id) {
  $vswhere = Find-Vswhere
  if (-not $vswhere) { return $false }
  $hit = & $vswhere -products '*' -prerelease -latest -requires $id -property installationPath
  return [bool]$hit
}

function Find-VcVars {
  $vs = Find-VisualStudio
  if (-not $vs) { return $null }
  $path = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
  if (Test-Path $path) { return $path }
  return $null
}

# Deletes a folder the safe way (a junction inside is removed, not followed).
function Remove-Tree([string]$path) {
  if (Test-Path $path) { cmd /c rmdir /s /q ('"' + $path + '"') }
}

# The git settings Chromium's Windows build asks for, for this window and what it starts; the PC's own are not touched.
function Set-ChromiumGit {
  $env:GIT_CONFIG_COUNT = '2'
  $env:GIT_CONFIG_KEY_0 = 'core.autocrlf'
  $env:GIT_CONFIG_VALUE_0 = 'false'
  $env:GIT_CONFIG_KEY_1 = 'core.longpaths'
  $env:GIT_CONFIG_VALUE_1 = 'true'
}

# Takes the environment that Visual Studio's vcvars64.bat sets (compiler, SDK paths) into this window,
# so a program started from here sees it. This avoids a batch file, which asks "Terminate batch job?" on Ctrl+C.
function Import-VsEnv([string]$vcvars) {
  $lines = cmd /c ('"' + $vcvars + '" >nul && set')
  foreach ($line in $lines) {
    if ($line -match '^([^=]+)=(.*)$') { Set-Item -Path ('Env:' + $Matches[1]) -Value $Matches[2] }
  }
}

# One line of progress from the end of a build log.
function Show-Progress([string]$log, $watch) {
  if (-not (Test-Path $log)) { return }
  $tail = @(Get-Content $log -Tail 40 -ErrorAction SilentlyContinue)
  $time = $watch.Elapsed.ToString('hh\:mm\:ss')
  $step = $tail | Where-Object { $_ -match '^\[\d+/\d+\]' } | Select-Object -Last 1
  if ($step -and $step -match '^\[(\d+)/(\d+)\]') {
    $percent = [math]::Round(100 * [int]$Matches[1] / [int]$Matches[2], 1)
    Write-Host ($time + '  compiling: ' + $percent + '%  (' + $Matches[1] + ' of ' + $Matches[2] + ' steps)')
  } elseif ($tail.Count -gt 0) {
    $last = [string]$tail[$tail.Count - 1]
    if ($last.Length -gt 90) { $last = $last.Substring(0, 90) }
    # The same message for minutes is normal (unpacking says nothing while it works). Say what is running,
    # so a quiet log is not mistaken for a stopped build.
    if ($last -ne $script:lastShown) { $script:lastShown = $last; $script:lastShownAt = Get-Date }
    $quiet = ''
    if ($script:lastShownAt -and ((Get-Date) - $script:lastShownAt).TotalSeconds -ge 45) {
      $busy = @(Get-Process -Name 'git', 'git-remote-https', 'cipd', '7z', 'python', 'ninja', 'clang-cl', 'lld-link', 'cmd' -ErrorAction SilentlyContinue | Group-Object Name | ForEach-Object { $_.Name + ' x' + $_.Count })
      $minutes = [math]::Floor(((Get-Date) - $script:lastShownAt).TotalMinutes)
      $quiet = '   [no new message for ' + $minutes + ' min, still working: ' + ($busy -join ', ') + ']'
    }
    Write-Host ($time + '  ' + $last + $quiet)
  }
}

# Runs a command line with its output going to a log file. Returns the exit code.
# Ctrl+C (or closing the window) stops it; the work already done is kept.
function Invoke-Logged([string]$commandLine, [string]$workDir, [string]$log, [int]$everySeconds = 60) {
  # Below normal priority keeps the PC usable. A new process takes its parent's priority when it starts,
  # so this window goes first; the build and every compiler under it inherit it.
  try { (Get-Process -Id $PID).PriorityClass = [Diagnostics.ProcessPriorityClass]::BelowNormal } catch { }
  $process = Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c "' + $commandLine + ' >> "' + $log + '" 2>&1"') -WorkingDirectory $workDir -NoNewWindow -PassThru
  $null = $process.Handle
  $watch = [Diagnostics.Stopwatch]::StartNew()
  try {
    while (-not $process.HasExited) {
      Start-Sleep -Seconds $everySeconds
      Show-Progress $log $watch
    }
    $process.WaitForExit()
    return $process.ExitCode
  } finally {
    if (-not $process.HasExited) { & taskkill /T /F /PID $process.Id | Out-Null }
  }
}

# Windows asks for a restart after some installs.
function Test-RebootPending {
  if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { return $true }
  if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { return $true }
  return $false
}

# The PC stays awake while this script runs.
function Start-StayAwake {
  if (-not ('Nexora.Power' -as [type])) {
    Add-Type -Namespace Nexora -Name Power -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
  }
  # ES_CONTINUOUS (0x80000000) + ES_SYSTEM_REQUIRED (0x00000001); written as numbers because 0x80000000 is negative in PowerShell 5.1
  [void][Nexora.Power]::SetThreadExecutionState([uint32]2147483649)
}

function Stop-StayAwake {
  if ('Nexora.Power' -as [type]) { [void][Nexora.Power]::SetThreadExecutionState([uint32]2147483648) }
}
