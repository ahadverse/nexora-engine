# Nexora engine build: installs what the Chromium build needs on a Windows PC.
# Normally run.ps1 calls this.
#
# Without -Apply it only lists what it WOULD do (nothing is changed); its exit code is the number of steps.
# With -Apply (PowerShell as administrator) it does them. Steps that are already done are not listed.
#
#   powershell -ExecutionPolicy Bypass -File .\setup-tools.ps1                  (list only)
#   powershell -ExecutionPolicy Bypass -File .\setup-tools.ps1 -Apply           (do it)
#
# -Root                the short build folder (a long path breaks the build); default C:\nx
# -DefenderExclusion   also tell Windows Defender not to scan the build folder (much faster build)
# -KeepSleep           do not change the PC's sleep setting

param(
  [switch]$Apply,
  [string]$Root = 'C:\nx',
  [switch]$DefenderExclusion,
  [switch]$KeepSleep
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$pins = Read-Pins

if ($Apply -and -not (Test-Admin)) { throw 'Run this in PowerShell as administrator (right-click, Run as administrator).' }
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget is missing (update "App Installer" from the Microsoft Store), or install the tools by hand.' }

$script:todo = 0
$script:bigInstall = $false
function Plan([string]$text, [scriptblock]$action) {
  $script:todo++
  if ($Apply) { Say 'DO' $text; & $action } else { Say 'WOULD' $text }
}

function Winget-Install([string]$id, [string]$override) {
  $arguments = @('install', '--id', $id, '--exact', '--source', 'winget', '--silent', '--accept-package-agreements', '--accept-source-agreements')
  if ($override) { $arguments += @('--override', $override) }
  & winget @arguments
  # 0 = installed; -1978335189 = already installed, nothing newer
  if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) { throw ('winget failed for ' + $id + ' (exit code ' + $LASTEXITCODE + ')') }
  Update-SessionPath
}

Say 'INFO' ('Build folder: ' + $Root)

# Git
if (Find-Git) { Say 'OK' 'Git is installed' }
else { Plan 'Install Git' { Winget-Install 'Git.Git' $null } }

# Python
$python = Find-Python
$pythonOk = Test-PythonVersion $python $pins.python.minimum
if ($pythonOk) { Say 'OK' ('Python is installed: ' + $python) }
else { Plan ('Install Python ' + $pins.python.minimum + ' or newer (' + $pins.python.winget + ')') { Winget-Install $pins.python.winget $null } }

# 7-Zip
if (Find-SevenZip) { Say 'OK' '7-Zip is installed' }
else { Plan 'Install 7-Zip' { Winget-Install '7zip.7zip' $null } }

# Visual Studio
$vsArgs = '--passive --norestart --wait --add Microsoft.VisualStudio.Workload.NativeDesktop --add Microsoft.VisualStudio.Component.VC.ATLMFC --includeRecommended'
$vs = Find-VisualStudio
if (-not $vs) {
  Plan 'Install Visual Studio Community 2022 with C++ and MFC/ATL (large: 15 to 20 GB, takes a while)' {
    $script:bigInstall = $true
    Winget-Install $pins.visualStudio.winget $vsArgs
  }
} elseif (-not ((Test-VsComponent 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64') -and (Test-VsComponent 'Microsoft.VisualStudio.Component.VC.ATLMFC'))) {
  Plan ('Add the C++ and MFC/ATL parts to the Visual Studio at ' + $vs) {
    $script:bigInstall = $true
    $installer = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
    $process = Start-Process -FilePath $installer -ArgumentList ('modify --installPath "' + $vs + '" ' + $vsArgs) -Wait -PassThru
    if ($process.ExitCode -ne 0 -and $process.ExitCode -ne 3010) { throw ('Visual Studio installer exit code ' + $process.ExitCode) }
  }
} else { Say 'OK' ('Visual Studio with C++ and MFC/ATL is installed: ' + $vs) }

# Windows SDK with the debugging tools
$sdkInclude = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include'
$sdkOk = (Test-Path $sdkInclude) -and (Get-ChildItem $sdkInclude -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '10.0.26100.*' })
$debuggers = Test-Path (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Debuggers\x64\dbghelp.dll')
if ($sdkOk -and $debuggers) { Say 'OK' 'Windows SDK 10.0.26100 with Debugging Tools is installed' }
else {
  Plan ('Install the Windows SDK ' + $pins.windowsSdk.version + ' with all features, including Debugging Tools') {
    $script:bigInstall = $true
    Winget-Install $pins.windowsSdk.winget '/features + /quiet /norestart'
  }
}

# Python module that the build script imports
$httplibOk = $false
if ($pythonOk) {
  $shown = (& $python -m pip show httplib2 2>$null) | Out-String
  $httplibOk = $shown -match ('Version:\s*' + [regex]::Escape($pins.python.httplib2))
}
if ($httplibOk) { Say 'OK' ('Python module httplib2 ' + $pins.python.httplib2 + ' is installed') }
else {
  Plan ('Install the Python module httplib2 ' + $pins.python.httplib2) {
    $exe = Find-Python
    if (-not $exe) { throw 'Python was not found after the install; open a new PowerShell window and run this again.' }
    Invoke-Native $exe @('-m', 'pip', 'install', ('httplib2==' + $pins.python.httplib2))
  }
}

# Long paths
$long = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -ErrorAction SilentlyContinue).LongPathsEnabled
if ($long -eq 1) { Say 'OK' 'Long file paths are on' }
else { Plan 'Turn long file paths on (registry: LongPathsEnabled = 1)' { Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name 'LongPathsEnabled' -Value 1 -Type DWord } }

# Sleep
if (-not $KeepSleep) {
  $sleepNever = $false
  $sleepText = (powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE) | Out-String
  if ($sleepText -match 'Current AC Power Setting Index:\s*0x([0-9a-fA-F]+)') { $sleepNever = ([Convert]::ToInt64($Matches[1], 16) -eq 0) }
  if ($sleepNever) { Say 'OK' 'The PC does not sleep while plugged in' }
  else {
    Plan 'Stop the PC from sleeping or hibernating while it is plugged in' {
      Invoke-Native 'powercfg' @('/change', 'standby-timeout-ac', '0')
      Invoke-Native 'powercfg' @('/change', 'hibernate-timeout-ac', '0')
    }
  }
}

# Build folder and Defender
if (Test-Path $Root) { Say 'OK' ('Folder ' + $Root + ' exists') }
else { Plan ('Make the folder ' + $Root) { New-Item -ItemType Directory -Force -Path $Root | Out-Null } }
if ($DefenderExclusion) {
  $excluded = $false
  try { $excluded = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) -contains $Root } catch { }
  if ($excluded) { Say 'OK' ('Defender already skips ' + $Root) }
  else {
    Plan ('Exclude ' + $Root + ' from Windows Defender scans') {
      New-Item -ItemType Directory -Force -Path $Root | Out-Null
      Add-MpPreference -ExclusionPath $Root
    }
  }
}

if (-not $Apply) {
  if ($script:todo -eq 0) { Say 'OK' 'Everything is in place.' } else { Say 'INFO' ($script:todo.ToString() + ' step(s) to do.') }
  exit $script:todo
}
if ($script:bigInstall) {
  New-Item -ItemType Directory -Force -Path $Root | Out-Null
  Set-Content -Path (Join-Path $Root 'restart-advised.txt') -Value 'Visual Studio or the Windows SDK was installed; restart Windows once before the build.'
  Say 'OK' 'Done. Restart Windows once now, then run the build again.'
} else {
  Say 'OK' 'Done.'
}
exit 0
