# Nexora engine build: checks a Windows PC before the Chromium build.
# It only reads. Nothing is installed, changed or sent anywhere.
#
# Run in PowerShell, from this folder:
#   powershell -ExecutionPolicy Bypass -File .\check-pc.ps1 -BuildDrive D
#
# -BuildDrive  the drive that will hold the source and the build (default: C)
# -Version     the Chromium version that will be built
# The result is also written to nexora-pc-check.txt next to this script.

param(
  [string]$BuildDrive = 'C',
  [string]$Version = '148.0.7778.215'
)

$ErrorActionPreference = 'Continue'
$lines = New-Object System.Collections.Generic.List[string]
$script:fails = 0
$script:warns = 0

function Say([string]$level, [string]$text) {
  $line = '{0,-5} {1}' -f $level, $text
  $lines.Add($line)
  if ($level -eq 'FAIL') { $script:fails++; Write-Host $line -ForegroundColor Red }
  elseif ($level -eq 'WARN') { $script:warns++; Write-Host $line -ForegroundColor Yellow }
  elseif ($level -eq 'OK') { Write-Host $line -ForegroundColor Green }
  else { Write-Host $line }
}

function Find-Tool([string]$name, [string[]]$extra) {
  $found = Get-Command $name -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' } | Select-Object -First 1
  if ($found) { return $found.Source }
  foreach ($path in $extra) { if (Test-Path $path) { return $path } }
  return $null
}

Say 'INFO' ('Nexora engine build check, Chromium ' + $Version + ', build drive ' + $BuildDrive + ':')

# Windows
$os = Get-CimInstance Win32_OperatingSystem
if ([Environment]::Is64BitOperatingSystem) { Say 'OK' ('Windows: ' + $os.Caption + ', build ' + $os.BuildNumber + ', 64-bit') }
else { Say 'FAIL' 'Windows is not 64-bit' }
if ([int]$os.BuildNumber -lt 19041) { Say 'FAIL' 'Windows is older than Windows 10 version 2004' }

# Administrator
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($admin) { Say 'OK' 'Running as administrator' }
else { Say 'WARN' 'Not running as administrator (the build is run as administrator; this check can still go on)' }

# CPU and memory
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
Say 'INFO' ('CPU: ' + $cpu.Name.Trim() + ', ' + $cpu.NumberOfCores + ' cores, ' + $cpu.NumberOfLogicalProcessors + ' threads')
$ramGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
if ($ramGb -ge 24) { Say 'OK' ('Memory: ' + $ramGb + ' GB usable') }
elseif ($ramGb -ge 16) { Say 'WARN' ('Memory: ' + $ramGb + ' GB usable (16 GB links slowly; 24 GB or more is comfortable)') }
else { Say 'FAIL' ('Memory: ' + $ramGb + ' GB usable (an official build needs at least 16 GB)') }

# Disk
$drive = Get-PSDrive -Name $BuildDrive -PSProvider FileSystem -ErrorAction SilentlyContinue
if (-not $drive) { Say 'FAIL' ('Drive ' + $BuildDrive + ': does not exist') }
else {
  $freeGb = [math]::Round($drive.Free / 1GB, 0)
  $totalGb = [math]::Round(($drive.Used + $drive.Free) / 1GB, 0)
  if ($freeGb -ge 150) { Say 'OK' ('Drive ' + $BuildDrive + ': ' + $freeGb + ' GB free of ' + $totalGb + ' GB') }
  elseif ($freeGb -ge 100) { Say 'WARN' ('Drive ' + $BuildDrive + ': ' + $freeGb + ' GB free of ' + $totalGb + ' GB (Chromium asks for 100 GB; enough for one build, no room for a second copy)') }
  else { Say 'FAIL' ('Drive ' + $BuildDrive + ': ' + $freeGb + ' GB free of ' + $totalGb + ' GB (a build needs at least 100 GB)') }
}
try {
  Get-PhysicalDisk -ErrorAction Stop | ForEach-Object { Say 'INFO' ('Disk: ' + $_.FriendlyName + ', ' + $_.MediaType + ', ' + [math]::Round($_.Size / 1GB, 0) + ' GB') }
} catch { Say 'INFO' 'Disk type: could not be read' }

# Long paths
$long = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -ErrorAction SilentlyContinue).LongPathsEnabled
if ($long -eq 1) { Say 'OK' 'Long file paths are on' }
else { Say 'WARN' 'Long file paths are off (the build scripts need them on)' }

# Tools
$git = Find-Tool 'git' @('C:\Program Files\Git\cmd\git.exe')
if ($git) { Say 'OK' ('Git: ' + (& $git --version)) } else { Say 'FAIL' 'Git is not installed' }

$python = $null
$py = Get-Command python -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' -and $_.Source -notlike '*\WindowsApps\*' } | Select-Object -First 1
if ($py) { $python = $py.Source }
if ($python) {
  $text = (& $python --version 2>&1) | Out-String
  if ($text -match 'Python (\d+)\.(\d+)') {
    if ([int]$Matches[1] -gt 3 -or ([int]$Matches[1] -eq 3 -and [int]$Matches[2] -ge 11)) { Say 'OK' ('Python: ' + $text.Trim()) }
    else { Say 'FAIL' ('Python: ' + $text.Trim() + ' (3.11 or newer is needed)') }
  } else { Say 'FAIL' 'Python did not answer (it may be only the Microsoft Store shortcut)' }
} else { Say 'FAIL' 'Python 3.11 or newer is not installed (the Microsoft Store shortcut does not count)' }

$sevenZip = Find-Tool '7z' @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')
if ($sevenZip) { Say 'OK' '7-Zip is installed' } else { Say 'FAIL' '7-Zip is not installed' }

# Visual Studio
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { Say 'FAIL' 'Visual Studio is not installed (vswhere not found)' }
else {
  $vsPath = & $vswhere -latest -products '*' -property installationPath
  $vsVersion = & $vswhere -latest -products '*' -property catalog_productDisplayVersion
  if (-not $vsPath) { Say 'FAIL' 'Visual Studio is not installed' }
  else {
    Say 'OK' ('Visual Studio: ' + $vsVersion + ' at ' + $vsPath)
    $components = @{
      'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' = 'C++ compiler tools'
      'Microsoft.VisualStudio.Component.VC.ATLMFC'        = 'MFC and ATL'
      'Microsoft.VisualStudio.Component.Windows11SDK.26100' = 'Windows 11 SDK 10.0.26100'
    }
    foreach ($id in $components.Keys) {
      $hit = & $vswhere -latest -products '*' -requires $id -property installationPath
      if ($hit) { Say 'OK' ('Visual Studio component: ' + $components[$id]) }
      else { Say 'FAIL' ('Visual Studio component missing: ' + $components[$id]) }
    }
  }
}
$sdkRoot = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include'
if (Test-Path $sdkRoot) { Say 'INFO' ('Windows SDKs: ' + ((Get-ChildItem $sdkRoot -Directory | Where-Object { $_.Name -like '10.*' } | ForEach-Object { $_.Name }) -join ', ')) }
if (Test-Path (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Debuggers\x64\dbghelp.dll')) { Say 'OK' 'Debugging Tools for Windows are installed' }
else { Say 'FAIL' 'Debugging Tools for Windows are missing (part of the Windows SDK)' }

# Sleep and Defender
$scheme = (powercfg /getactivescheme) | Out-String
$sleep = (powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE) | Out-String
if ($sleep -match 'Current AC Power Setting Index:\s*0x([0-9a-fA-F]+)') {
  $seconds = [Convert]::ToInt64($Matches[1], 16)
  if ($seconds -eq 0) { Say 'OK' 'The PC never sleeps while plugged in' }
  else { Say 'WARN' ('The PC sleeps after ' + [math]::Round($seconds / 60, 0) + ' minutes plugged in; turn this off for the build') }
} else { Say 'INFO' 'Sleep setting: could not be read' }
try {
  $excluded = (Get-MpPreference -ErrorAction Stop).ExclusionPath
  if ($excluded) { Say 'INFO' ('Defender exclusions: ' + ($excluded -join '; ')) }
  else { Say 'WARN' 'Defender watches every file of the build (adding the build folder as an exclusion makes the build much faster)' }
} catch { Say 'INFO' 'Defender exclusions: could not be read (run as administrator)' }

# Download speed: the first 40 MB of the source archive
try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $url = 'https://commondatastorage.googleapis.com/chromium-browser-official/chromium-' + $Version + '-lite.tar.xz'
  $request = [Net.HttpWebRequest]::Create($url)
  $request.AddRange(0, 41943039)
  $request.Timeout = 60000
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $response = $request.GetResponse()
  $stream = $response.GetResponseStream()
  $buffer = New-Object byte[] 1048576
  $total = 0
  while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) { $total += $read }
  $stream.Close(); $response.Close()
  $watch.Stop()
  $mbPerSecond = [math]::Round(($total / 1MB) / $watch.Elapsed.TotalSeconds, 1)
  $minutes = [math]::Round((1593195044 / 1MB) / $mbPerSecond / 60, 0)
  if ($mbPerSecond -ge 5) { Say 'OK' ('Download speed: ' + $mbPerSecond + ' MB/s (the 1.5 GB source takes about ' + $minutes + ' minutes)') }
  else { Say 'WARN' ('Download speed: ' + $mbPerSecond + ' MB/s (the 1.5 GB source takes about ' + $minutes + ' minutes)') }
} catch { Say 'FAIL' ('Could not download the source archive: ' + $_.Exception.Message) }

Say 'INFO' ('Result: ' + $script:fails + ' to fix, ' + $script:warns + ' warnings')
$out = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'nexora-pc-check.txt' } else { Join-Path (Get-Location) 'nexora-pc-check.txt' }
$lines | Set-Content -Path $out -Encoding UTF8
Write-Host ('Saved: ' + $out)
