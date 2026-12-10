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

$work = Join-Path $Root 'ucw'          # the Windows packaging repo; the submodule folder inside holds the fingerprint repo
$engineDir = Join-Path $PSScriptRoot '..'
$ours = Join-Path $engineDir 'patches'
New-Item -ItemType Directory -Force -Path $Root | Out-Null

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

# 2. The fingerprint repo takes the place of the ungoogled-chromium submodule
$sub = Join-Path $work 'ungoogled-chromium'
if (-not (Test-Path (Join-Path $sub '.git'))) {
  if ((Test-Path $sub) -and (Get-ChildItem $sub -Force | Select-Object -First 1)) { throw ($sub + ' exists and is not a git folder; delete it and run again.') }
  Say 'DO' ('Clone ' + $pins.fingerprintRepo.url)
  Invoke-Native $git @('clone', '--no-recurse-submodules', $pins.fingerprintRepo.url, $sub)
}
Invoke-Native $git @('-C', $sub, 'fetch', '--tags', '--quiet')
# Our patches are added to the checked-out files below, so start from a clean tag every time.
Invoke-Native $git @('-C', $sub, 'checkout', '--quiet', '--force', $pins.fingerprintRepo.tag)
Invoke-Native $git @('-C', $sub, 'clean', '-fdq')
$head = Git-Head $sub
if ($head -ne $pins.fingerprintRepo.commit) { throw ('The fingerprint repo tag points to ' + $head + ' but pins.json says ' + $pins.fingerprintRepo.commit + '. Do not build; look at what changed.') }
Say 'OK' ('Fingerprint repo ' + $pins.fingerprintRepo.tag + ' at ' + $head.Substring(0, 10))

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
if ($names.Count -eq 0) { Say 'INFO' 'No patches of our own yet: this is the plain fingerprint-chromium build.' }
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
  ('fingerprint repo ' + $pins.fingerprintRepo.tag + ' ' + $pins.fingerprintRepo.commit),
  ('our patches ' + $names.Count)
) + $hashes
Set-Content -Path (Join-Path $work 'NEXORA_SOURCE.txt') -Value $record -Encoding UTF8
Say 'OK' ('Ready. Next: build.ps1 -Root ' + $Root)
