# Nexora engine build: fetches the exact build scripts and patches, checks them against engine\pins.json,
# and adds our own patches (engine\patches). It downloads about 100 MB, not the Chromium source:
# build.ps1 downloads that (1.6 GB) and applies the patches.
#
#   powershell -ExecutionPolicy Bypass -File .\get-source.ps1 -Root C:\nx

param([string]$Root = 'C:\nx')

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$pins = Read-Pins
$git = Find-Git
if (-not $git) { throw 'Git is not installed. Run setup-tools.ps1 first.' }

$work = Join-Path $Root 'ucw'          # the Windows packaging repo; its submodule folder holds ungoogled-chromium
$engineDir = Join-Path $PSScriptRoot '..'
$ours = Join-Path $engineDir 'patches'
New-Item -ItemType Directory -Force -Path $Root | Out-Null

# The build folder of another Chromium version holds nothing that can be used again, and the new one needs its space.
$oldRecord = Join-Path $work 'NEXORA_SOURCE.txt'
$oldBuild = Join-Path $work 'build'
if ((Test-Path $oldRecord) -and (Test-Path $oldBuild) -and ((Get-Content $oldRecord -TotalCount 1) -ne ('chromium ' + $pins.chromium))) {
  Say 'DO' 'Removing the build folder of the other Chromium version'
  Remove-Tree $oldBuild
}

function Git-Head([string]$folder) { return ((& $git -C $folder rev-parse HEAD) | Out-String).Trim() }

# 1. The Windows packaging repo at its tag
if (-not (Test-Path (Join-Path $work '.git'))) {
  Say 'DO' ('Clone ' + $pins.windowsRepo.url)
  Invoke-Native $git @('clone', '--no-recurse-submodules', $pins.windowsRepo.url, $work)
}
Invoke-Native $git @('-C', $work, 'fetch', '--tags', '--quiet')
Invoke-Native $git @('-C', $work, 'checkout', '--quiet', $pins.windowsRepo.tag)
$head = Git-Head $work
if ($head -ne $pins.windowsRepo.commit) { throw ('The Windows repo tag points to ' + $head + ' but pins.json says ' + $pins.windowsRepo.commit + '. Do not build; look at what changed.') }
Say 'OK' ('Windows repo ' + $pins.windowsRepo.tag + ' at ' + $head.Substring(0, 10))

# 2. ungoogled-chromium, at the commit the Windows repo itself names
$sub = Join-Path $work 'ungoogled-chromium'
if (Test-Path (Join-Path $sub '.git')) {
  $origin = ((& $git -C $sub remote get-url origin) | Out-String).Trim()
  # The 148 build line kept another repository in this folder.
  if ($origin -notmatch 'ungoogled-chromium(\.git)?$') { Remove-Tree $sub }
}
Invoke-Native $git @('-C', $work, 'submodule', 'update', '--init', '--force', '--quiet', 'ungoogled-chromium')
# Our patches are added to the checked-out files below, so start from a clean commit every time.
Invoke-Native $git @('-C', $sub, 'clean', '-fdq')
$head = Git-Head $sub
if ($head -ne $pins.ungoogledCommit) { throw ('ungoogled-chromium is at ' + $head + ' but pins.json says ' + $pins.ungoogledCommit + '. Do not build; look at what changed.') }
Say 'OK' ('ungoogled-chromium at ' + $head.Substring(0, 10))

$version = (Get-Content (Join-Path $sub 'chromium_version.txt') -Raw).Trim()
if ($version -ne $pins.chromium) { throw ('chromium_version.txt says ' + $version + ' but pins.json says ' + $pins.chromium) }
if (-not $pins.windowsRepo.tag.StartsWith($version)) { throw 'The Windows repo tag and the Chromium version do not belong together.' }
Say 'OK' ('Chromium version ' + $version)

# 3. Our patches, in the order of engine\patches\series
$seriesFile = Join-Path $ours 'series'
$names = @()
if (Test-Path $seriesFile) {
  $names = @(Get-Content $seriesFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
}
$target = Join-Path $sub 'patches\extra\nexora'
$series = Join-Path $sub 'patches\series'
$hashes = New-Object System.Collections.Generic.List[string]
if ($names.Count -eq 0) { Say 'WARN' 'patches\series is empty: this would be a plain ungoogled-chromium build, without fingerprint switches.' }
else {
  New-Item -ItemType Directory -Force -Path $target | Out-Null
  $text = [IO.File]::ReadAllText($series)
  if (-not $text.EndsWith("`n")) { $text += "`n" }
  foreach ($name in $names) {
    $file = Join-Path $ours $name
    if (-not (Test-Path $file)) { throw ('engine\patches\series lists ' + $name + ' but the file is missing') }
    Copy-Item $file (Join-Path $target $name) -Force
    $text += ('extra/nexora/' + $name + "`n")
    $hashes.Add($name + '  ' + (Get-FileHash $file -Algorithm SHA256).Hash.ToLower())
  }
  [IO.File]::WriteAllText($series, $text)
  Say 'OK' ($names.Count.ToString() + ' patch(es) of our own added to the series')
}

# 4. A record of what exactly is going to be built
$record = @(
  ('chromium ' + $version),
  ('windows repo ' + $pins.windowsRepo.tag + ' ' + $pins.windowsRepo.commit),
  ('ungoogled-chromium ' + $pins.ungoogledCommit),
  ('our patches ' + $names.Count)
) + $hashes
Set-Content -Path (Join-Path $work 'NEXORA_SOURCE.txt') -Value $record -Encoding UTF8
Say 'OK' ('Ready. Next: build.ps1 -Root ' + $Root)
