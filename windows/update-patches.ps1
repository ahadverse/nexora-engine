# Nexora engine build: puts patches that were added since the source was prepared into that source,
# so the compile goes on and only what they touch is built again. run.ps1 calls this.
#
# It works only when the versions are the same and the patches already in the source are unchanged, with the
# new ones after them in patches\series. Exit code 0: the source is up to date. 1: it cannot be done, the
# source has to be prepared again.

param([string]$Root = 'C:\nx')

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$pins = Read-Pins

$work = Join-Path $Root 'ucw'
$source = Join-Path $work 'build\src'
$ours = Join-Path $PSScriptRoot '..\patches'
$record = Join-Path $work 'NEXORA_SOURCE.txt' # written by get-source.ps1: what the source was prepared from

function Stop-Here([string]$why) {
  Say 'WARN' $why
  exit 1
}

if (-not (Test-Path $record)) { Stop-Here 'There is no record of the patches in the prepared source.' }
$lines = @(Get-Content $record | Where-Object { $_ })
$versions = @(
  ('chromium ' + $pins.chromium),
  ('windows repo ' + $pins.windowsRepo.tag + ' ' + $pins.windowsRepo.commit),
  ('ungoogled-chromium ' + $pins.ungoogledCommit)
)
for ($i = 0; $i -lt $versions.Count; $i++) {
  if ($lines[$i] -ne $versions[$i]) { Stop-Here 'The version changed since the source was prepared.' }
}

$old = @($lines | Select-Object -Skip 4) # "name  sha256", after the line with the number of patches
$names = @(Get-Content (Join-Path $ours 'series') | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
if ($names.Count -lt $old.Count) { Stop-Here 'A patch that is in the source is not in the list any more.' }
for ($i = 0; $i -lt $old.Count; $i++) {
  $now = $names[$i] + '  ' + (Get-FileHash (Join-Path $ours $names[$i]) -Algorithm SHA256).Hash.ToLower()
  if ($now -ne $old[$i]) { Stop-Here ('A patch that is already in the source changed: ' + $names[$i]) }
}
$new = @($names | Select-Object -Skip $old.Count)

# The same patch program the build itself uses; Git's own if the source has none. Git can be started from
# more than one folder inside its installation, so look upwards from wherever it was found.
$patch = Join-Path $source 'third_party\git\usr\bin\patch.exe'
$folder = Find-Git
while (-not (Test-Path $patch) -and $folder) {
  $folder = Split-Path $folder -Parent
  if ($folder) { $patch = Join-Path $folder 'usr\bin\patch.exe' }
}
# An error, not "start over": nothing is wrong with the source.
if ($new.Count -gt 0 -and -not (Test-Path $patch)) { throw 'The patch program (Git\usr\bin\patch.exe) was not found.' }

# Returns $true when patch.exe accepts the file with these options.
function Invoke-Patch([string]$file, [string[]]$options) {
  $ErrorActionPreference = 'Continue' # a refusal is an answer here, not an error
  $arguments = @('-d', $source, '-p1', '--no-backup-if-mismatch', '--reject-file=-') + $options + @('-i', $file)
  $said = (& $patch @arguments 2>&1) | Out-String
  if ($LASTEXITCODE -ne 0) { $script:refused = $said.Trim() }
  return $LASTEXITCODE -eq 0
}

foreach ($name in $new) {
  $file = (Resolve-Path (Join-Path $ours $name)).Path
  # A power cut can come after the patch went in and before that was written down.
  if (Invoke-Patch $file @('--reverse', '--force', '--fuzz=0', '--dry-run')) {
    Say 'OK' ('Already in the source: ' + $name)
    continue
  }
  if (-not (Invoke-Patch $file @('--forward', '--dry-run'))) { Stop-Here ($name + ' does not fit the prepared source: ' + $script:refused) }
  if (-not (Invoke-Patch $file @('--forward'))) { Stop-Here ($name + ' could not be applied: ' + $script:refused) }
  Say 'OK' ('Added to the prepared source: ' + $name)
}
exit 0
