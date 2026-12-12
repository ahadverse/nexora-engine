# Nexora Engine Builder: a window with Start / Pause / Continue, a progress bar and the live log.
# Open it with a double-click on "Nexora Engine Builder.cmd". It does the same as run.ps1.
#
# Pause = the work is stopped; nothing already done is lost. Continue = press Start again.
# Closing the window while a build runs pauses it (after asking).

param(
  [string]$Root = 'C:\nx',
  [string]$RunScript = '',     # for tests: another script in place of run.ps1
  [switch]$NoElevate,          # for tests
  [string]$SelfTest = ''       # for tests: a folder; the window runs by itself and saves two pictures there
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. (Join-Path $here 'windows\common.ps1')

# Administrator rights: ask for them and open the window again (without a console).
if (-not $NoElevate -and -not (Test-Admin)) {
  $again = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $PSCommandPath + '"'), '-Root', ('"' + $Root + '"'))
  Start-Process -FilePath 'powershell.exe' -ArgumentList $again -Verb RunAs
  return
}

Get-ChildItem $here -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$pins = Read-Pins
$run = if ($RunScript) { $RunScript } else { Join-Path $here 'run.ps1' }
$source = Join-Path $Root 'ucw\build\src'
$dist = Join-Path $here 'dist'
$logDir = Join-Path $Root 'logs'
$testing = [bool]$SelfTest

$script:child = $null          # the running run.ps1
$script:runLog = $null
$script:startedAt = $null
$script:paused = $false
$script:handled = $true
$script:finished = $false
$script:message = ''
$script:tone = 'normal'        # normal, good, warn, bad

function Ask([string]$text, [string]$title) {
  if ($testing) { return $true }
  return ([Windows.Forms.MessageBox]::Show($text, $title, 'YesNo', 'Question') -eq 'Yes')
}

function Tell([string]$text, [string]$title) {
  if (-not $testing) { [void][Windows.Forms.MessageBox]::Show($text, $title, 'OK', 'Information') }
}

# ---- the window ----
$form = New-Object Windows.Forms.Form
$form.Text = 'Nexora Engine Builder'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object Drawing.Size(780, 580)
$form.MinimumSize = New-Object Drawing.Size(660, 440)
$form.Font = New-Object Drawing.Font('Segoe UI', 9)
$form.BackColor = [Drawing.Color]::White

$title = New-Object Windows.Forms.Label
$title.Text = 'Nexora Engine Builder'
$title.Font = New-Object Drawing.Font('Segoe UI Semibold', 16)
$title.Location = New-Object Drawing.Point(20, 14)
$title.AutoSize = $true
$form.Controls.Add($title)

$sub = New-Object Windows.Forms.Label
$sub.Text = 'Builds the browser engine (Chromium ' + $pins.chromium + ') on this PC.'
$sub.ForeColor = [Drawing.Color]::FromArgb(100, 100, 110)
$sub.Location = New-Object Drawing.Point(22, 50)
$sub.AutoSize = $true
$form.Controls.Add($sub)

$status = New-Object Windows.Forms.Label
$status.Font = New-Object Drawing.Font('Segoe UI Semibold', 12)
$status.Location = New-Object Drawing.Point(20, 84)
$status.Size = New-Object Drawing.Size(740, 26)
$status.Anchor = 'Top, Left, Right'
$form.Controls.Add($status)

$detail = New-Object Windows.Forms.Label
$detail.ForeColor = [Drawing.Color]::FromArgb(100, 100, 110)
$detail.Location = New-Object Drawing.Point(22, 112)
$detail.Size = New-Object Drawing.Size(738, 20)
$detail.Anchor = 'Top, Left, Right'
$form.Controls.Add($detail)

$bar = New-Object Windows.Forms.ProgressBar
$bar.Location = New-Object Drawing.Point(22, 140)
$bar.Size = New-Object Drawing.Size(736, 22)
$bar.Anchor = 'Top, Left, Right'
$bar.Minimum = 0
$bar.Maximum = 1000
$form.Controls.Add($bar)

function New-Button([string]$text, [int]$x, [int]$width) {
  $button = New-Object Windows.Forms.Button
  $button.Text = $text
  $button.Location = New-Object Drawing.Point($x, 176)
  $button.Size = New-Object Drawing.Size($width, 34)
  $button.FlatStyle = 'System'
  $form.Controls.Add($button)
  return $button
}
$startButton = New-Button 'Start' 22 110
$pauseButton = New-Button 'Pause' 142 110
$resultButton = New-Button 'Open the result' 262 130
$logsButton = New-Button 'Open the logs' 402 120

$gentle = New-Object Windows.Forms.CheckBox
$gentle.Text = 'Keep the PC usable (slower)'
$gentle.Location = New-Object Drawing.Point(544, 184)
$gentle.AutoSize = $true
$form.Controls.Add($gentle)

$logBox = New-Object Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Vertical'
$logBox.Font = New-Object Drawing.Font('Consolas', 9)
$logBox.BackColor = [Drawing.Color]::FromArgb(248, 248, 250)
$logBox.Location = New-Object Drawing.Point(22, 226)
$logBox.Size = New-Object Drawing.Size(736, 332)
$logBox.Anchor = 'Top, Bottom, Left, Right'
$form.Controls.Add($logBox)

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1500

# ---- state ----
function Test-Running { return ($null -ne $script:child) -and (-not $script:child.HasExited) }

function Get-LogLines {
  if (-not $script:runLog -or -not (Test-Path $script:runLog)) { return @() }
  try {
    $stream = [IO.File]::Open($script:runLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $reader = New-Object IO.StreamReader($stream)
    $text = $reader.ReadToEnd()
    $reader.Close()
    $lines = @($text -split "`r?`n" | Where-Object { $_ -ne '' } | Select-Object -Last 300)
    # The error text of a failed run goes to a second file; the real reason is often only there.
    if ($script:child -and $script:child.HasExited -and $script:child.ExitCode -ne 0 -and -not $script:paused -and (Test-Path ($script:runLog + '.err'))) {
      $errorLines = @(Get-Content ($script:runLog + '.err') -Tail 6 -ErrorAction SilentlyContinue | Where-Object { $_ -ne '' })
      if ($errorLines.Count -gt 0) { $lines += @('ERROR (the error text of the run):') + $errorLines }
    }
    return $lines
  } catch { return @() }
}

function Set-Message([string]$text, [string]$tone) {
  $script:message = $text
  $script:tone = $tone
}

function Update-View {
  $lines = Get-LogLines
  $running = Test-Running

  # exit of the child
  if ($script:child -and $script:child.HasExited -and -not $script:handled) {
    $script:handled = $true
    $code = $script:child.ExitCode
    if ($script:paused) { Set-Message 'Paused. Press Continue to carry on where it stopped.' 'warn' }
    elseif ($code -eq 0) { $script:finished = $true; Set-Message 'Finished. The engine is in the "dist" folder.' 'good' }
    elseif ($code -eq 10) { Set-Message 'Restart Windows, then open this window again and press Continue.' 'warn' }
    elseif ($code -eq 11) { Set-Message 'Stopped. Nothing was changed.' 'warn' }
    elseif ($code -eq 12) {
      Set-Message 'The version or the patches changed. Starting over takes many hours.' 'warn'
      if (Ask ('The version or the patches changed since the source was prepared.' + "`n`n" + 'It must be prepared again and everything compiled again (many hours). Start over?') 'Start over?') {
        Start-Build -startOver
        return
      }
    }
    else { Set-Message ('Something went wrong (code ' + $code + '). The last lines of the log are below.') 'bad' }
  }

  # step and progress from the log
  $step = ''
  $percent = $null
  foreach ($line in $lines) {
    if ($line -match 'Step (\d) of 4:\s*(.*)$') { $step = 'Step ' + $Matches[1] + ' of 4: ' + $Matches[2] }
    if ($line -match 'compiling:\s*([\d.]+)%') { $percent = [double]$Matches[1] }
  }

  if ($running) {
    $elapsed = ((Get-Date) - $script:startedAt).ToString('hh\:mm\:ss')
    $status.Text = 'Running'
    $status.ForeColor = [Drawing.Color]::FromArgb(30, 100, 200)
    $detail.Text = ($step + '   |   this session: ' + $elapsed).Trim(' ', '|')
    if ($null -ne $percent) {
      $bar.Style = 'Continuous'
      $bar.Value = [math]::Min(1000, [int]($percent * 10))
      $detail.Text = $detail.Text + '   |   compiling ' + $percent + '%'
    } else {
      $bar.Style = 'Marquee'
      $bar.MarqueeAnimationSpeed = 30
    }
  } else {
    $bar.Style = 'Continuous'
    $bar.Value = $(if ($script:finished) { 1000 } elseif ($null -ne $percent) { [math]::Min(1000, [int]($percent * 10)) } else { 0 })
    if (-not $script:message) {
      if (Test-Path $source) { Set-Message 'Ready to continue. Press Continue.' 'normal' }
      else { Set-Message 'Ready. Press Start.' 'normal' }
    }
    $status.Text = $script:message
    $status.ForeColor = switch ($script:tone) {
      'good' { [Drawing.Color]::FromArgb(20, 130, 60) }
      'warn' { [Drawing.Color]::FromArgb(180, 110, 0) }
      'bad' { [Drawing.Color]::FromArgb(190, 40, 40) }
      default { [Drawing.Color]::FromArgb(40, 40, 50) }
    }
    $detail.Text = $step
  }

  $startButton.Text = $(if ((Test-Path $source) -or $script:paused) { 'Continue' } else { 'Start' })
  $startButton.Enabled = -not $running
  $pauseButton.Enabled = $running
  $resultButton.Enabled = (Test-Path $dist) -and ((Get-ChildItem $dist -Filter '*.zip' -ErrorAction SilentlyContinue | Measure-Object).Count -gt 0)
  $logsButton.Enabled = Test-Path $logDir
  $gentle.Enabled = -not $running

  $text = ($lines | Select-Object -Last 200) -join "`r`n"
  if ($logBox.Text -ne $text) {
    $logBox.Text = $text
    $logBox.SelectionStart = $logBox.Text.Length
    $logBox.ScrollToCaret()
  }
}

function Start-Build([switch]$startOver) {
  if (Test-Running) { return }

  # What will be installed: the user agrees first.
  if (-not $testing -and -not $RunScript) {
    $list = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'windows\setup-tools.ps1') -Root $Root -DefenderExclusion | Out-String)
    if ($LASTEXITCODE -gt 0) {
      $wanted = ($list -split "`r?`n" | Where-Object { $_ -like 'WOULD*' } | ForEach-Object { '- ' + $_.Substring(6).Trim() }) -join "`n"
      if (-not (Ask ('These changes will be made on this PC:' + "`n`n" + $wanted + "`n`n" + 'Continue?') 'Install the tools?')) { return }
    }
  }

  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
  $script:runLog = Join-Path $logDir ('run-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
  $errorLog = $script:runLog + '.err'
  $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $run + '"'), '-Root', ('"' + $Root + '"'), '-Yes', '-Gui')
  if ($startOver) { $arguments += '-StartOver' }
  if ($gentle.Checked) { $arguments += @('-Threads', [math]::Max(2, [Environment]::ProcessorCount - 4)) }
  $script:child = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput $script:runLog -RedirectStandardError $errorLog
  $null = $script:child.Handle
  $script:startedAt = Get-Date
  $script:paused = $false
  $script:handled = $false
  $script:finished = $false
  Set-Message '' 'normal'
  Update-View
}

function Stop-Build {
  if (-not (Test-Running)) { return }
  $script:paused = $true
  & taskkill /T /F /PID $script:child.Id | Out-Null
  [void]$script:child.WaitForExit(5000)
  Update-View
}

$startButton.Add_Click({ Start-Build })
$pauseButton.Add_Click({ Stop-Build })
$resultButton.Add_Click({ Start-Process explorer.exe -ArgumentList ('"' + $dist + '"') })
$logsButton.Add_Click({ Start-Process explorer.exe -ArgumentList ('"' + $logDir + '"') })
$timer.Add_Tick({ Update-View })
$form.Add_FormClosing({
    param($sender, $event)
    if (Test-Running) {
      if (Ask 'A build is running. Pause it and close the window? You can continue later.' 'Pause and close?') { Stop-Build }
      else { $event.Cancel = $true }
    }
  })

Start-StayAwake
$timer.Start()
Update-View

if (-not $testing) {
  [void][Windows.Forms.Application]::Run($form)
  Stop-StayAwake
  return
}

# ---- self test: the window runs by itself and saves two pictures ----
function Wait-Events([int]$tenths) {
  for ($i = 0; $i -lt $tenths; $i++) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
}
function Save-Picture([string]$name) {
  $bitmap = New-Object Drawing.Bitmap($form.Width, $form.Height)
  $form.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
  $bitmap.Save((Join-Path $SelfTest $name), [Drawing.Imaging.ImageFormat]::Png)
  $bitmap.Dispose()
}
New-Item -ItemType Directory -Force -Path $SelfTest | Out-Null
$form.Show()
Wait-Events 5
Save-Picture '1-ready.png'
$startButton.PerformClick()
Wait-Events 80
Save-Picture '2-running.png'
Write-Host ('running before pause: ' + (Test-Running) + ' | pause enabled: ' + $pauseButton.Enabled + ' | start enabled: ' + $startButton.Enabled)
$pid1 = $script:child.Id
$pauseButton.PerformClick()
Wait-Events 20
Save-Picture '3-paused.png'
$alive = [bool](Get-Process -Id $pid1 -ErrorAction SilentlyContinue)
Write-Host ('after pause: running=' + (Test-Running) + ' | child alive=' + $alive + ' | start button says "' + $startButton.Text + '" | status: ' + $status.Text)
$startButton.PerformClick()
Wait-Events 60
Write-Host ('after continue: running=' + (Test-Running) + ' | status: ' + $status.Text + ' | detail: ' + $detail.Text)
Wait-Events 150
Write-Host ('at the end: running=' + (Test-Running) + ' | status: ' + $status.Text)
Save-Picture '4-finished.png'
$timer.Stop()
Stop-StayAwake
$form.Close()
