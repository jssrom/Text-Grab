# Temporary trial of the text file associations setting. Not part of the change.
param([string]$Bin = 'Text-Grab\bin', [switch]$OnlyOpen)
$ErrorActionPreference = 'Stop'
# The app's own automation profile: logs every window and exception, and allows registration on a throwaway machine.
$tag = if ($OnlyOpen) { 'base' } else { 'change' }
$profileDir = Join-Path $env:RUNNER_TEMP "tg-profile-$tag"
New-Item -ItemType Directory -Force $profileDir | Out-Null
$env:TEXT_GRAB_AUTOMATION_PROFILE = $profileDir
$env:TEXT_GRAB_AUTOMATION_SYSTEM_INTEGRATION = '1'
$env:TEXT_GRAB_AUTOMATION_DISPOSABLE_REGISTRATION = '1'
$env:TEXT_GRAB_DISPOSABLE_VM = '1'
function Show-Events {
    Get-Content (Join-Path $profileDir 'diagnostics\events.jsonl') -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "EVENT $_" }
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
$shots = Join-Path $env:GITHUB_WORKSPACE 'trial-shots'
New-Item -ItemType Directory -Force $shots | Out-Null
$results = [System.Collections.Generic.List[string]]::new()
$script:failed = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if (-not $ok) { $script:failed++ }
    $line = "$(if ($ok) { 'PASS' } else { 'FAIL' }) $name $detail".Trim()
    $results.Add($line)
    Write-Host $line
}

function Shot([string]$name) {
    try {
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bmp = [System.Drawing.Bitmap]::new($b.Width, $b.Height)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
        $bmp.Save((Join-Path $shots "$name.png"))
        $small = [System.Drawing.Bitmap]::new($bmp, [int]($b.Width * 0.75), [int]($b.Height * 0.75))
        $ms = [System.IO.MemoryStream]::new()
        $small.Save($ms, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        $text = [Convert]::ToBase64String($ms.ToArray())
        for ($o = 0; $o -lt $text.Length; $o += 4000) { Write-Host "SHOT $name $($text.Substring($o, [Math]::Min(4000, $text.Length - $o)))" }
        $g.Dispose(); $bmp.Dispose(); $small.Dispose()
    } catch { Write-Host "Screenshot $name failed: $($_.Exception.Message)" }
}

$classes = 'HKCU:\Software\Classes'
$progIds = 'TextGrab.TextDocument', 'TextGrab.Markdown', 'TextGrab.FormattedDocument', 'TextGrab.Table', 'TextGrab.Markup', 'TextGrab.Code'
$icons = Join-Path $env:LOCALAPPDATA 'Text Grab\FileIcons'

function Get-TextEntries {
    $found = @()
    foreach ($p in $progIds) { if (Test-Path "$classes\$p") { $found += "progid:$p" } }
    foreach ($key in Get-ChildItem $classes -ErrorAction SilentlyContinue | Where-Object PSChildName -Like '.*') {
        $open = $key.OpenSubKey('OpenWithProgids')
        if ($open) {
            foreach ($v in $open.GetValueNames()) { if ($progIds -contains $v) { $found += "ext:$($key.PSChildName)" } }
            $open.Dispose()
        }
    }
    if (Test-Path 'HKCU:\Software\JoeFinApps\TextGrab\Capabilities') { $found += 'capabilities' }
    $reg = Get-Item 'HKCU:\Software\RegisteredApplications' -ErrorAction SilentlyContinue
    if ($reg -and $reg.GetValueNames() -contains 'Text Grab') { $found += 'registered-application' }
    if (Test-Path "$icons\*.ico") { $found += 'icons' }
    , $found
}

function Test-AppKey { Test-Path "$classes\Applications\Text-Grab.exe" }

$auto = [System.Windows.Automation.AutomationElement]
$scope = [System.Windows.Automation.TreeScope]
function Find-ById($root, [string]$id, [int]$seconds = 60) {
    $cond = [System.Windows.Automation.PropertyCondition]::new($auto::AutomationIdProperty, $id)
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        $hit = $root.FindFirst($scope::Descendants, $cond)
        if ($hit) { return $hit }
        Start-Sleep -Milliseconds 500
    }
    throw "Element $id not found"
}

$exe = Get-ChildItem $Bin -Recurse -Filter Text-Grab.exe | Sort-Object LastWriteTime -Descending | Select-Object -First 1
Write-Host "App: $($exe.FullName)"
$script:app = $null

function Start-App {
    $script:app = Start-Process $exe.FullName -ArgumentList 'Settings' -PassThru -WorkingDirectory $exe.DirectoryName
    $cond = [System.Windows.Automation.PropertyCondition]::new($auto::ProcessIdProperty, $script:app.Id)
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        if ($script:app.HasExited) { throw "App exited with code $($script:app.ExitCode)" }
        foreach ($w in $auto::RootElement.FindAll($scope::Children, $cond)) {
            if ($w.Current.AutomationId -eq 'SettingsWindow' -or $w.Current.Name -eq 'Text Grab Settings') { Start-Sleep 2; return $w }
        }
        Start-Sleep -Milliseconds 500
    }
    foreach ($w in $auto::RootElement.FindAll($scope::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
        Write-Host "WINDOW pid=$($w.Current.ProcessId) id=$($w.Current.AutomationId) name=$($w.Current.Name)"
    }
    throw 'Settings window did not open'
}

function Stop-App {
    if ($script:app -and -not $script:app.HasExited) {
        Stop-Process -Id $script:app.Id -Force
        $script:app.WaitForExit(10000) | Out-Null
    }
}

function Get-Toggle($window, [string]$id) {
    $el = Find-ById $window $id
    $scroll = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scroll)) { $scroll.ScrollIntoView() }
    $el
}
function Test-On($el) { $el.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -eq 'On' }
function Switch-Toggle($el) {
    try { $el.SetFocus() } catch { Write-Host "Focus: $($_.Exception.Message)" }
    $el.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    Start-Sleep 3
}

$textId = 'Settings.General.TextOpenWithToggle'
$imageId = 'Settings.General.OpenWithToggle'
if ($OnlyOpen) {
    try { $null = Start-App; Check 'unchanged code: settings window opens' $true } catch { Check 'unchanged code: settings window opens' $false $_.Exception.Message }
    Shot 'base'; Show-Events; Stop-App
    Write-Host "::notice title=Unchanged code::$($results -join '%0A')"
    exit 0
}

try {
    Check 'clean machine has no text entries' ((Get-TextEntries).Count -eq 0)

    $w = Start-App
    $t = Get-Toggle $w $textId
    $n = (Get-TextEntries).Count
    Check 'first start: setting is on' (Test-On $t)
    Check 'first start: text entries registered' ($n -gt 50) "count=$n"
    try { $t.SetFocus() } catch { }
    Start-Sleep 1; Shot '1-on'

    Switch-Toggle $t
    $left = Get-TextEntries
    Check 'turned off: text entries removed' ($left.Count -eq 0) ($left -join ',')
    Check 'turned off: app key removed' (-not (Test-AppKey))
    Check 'turned off: .tggf association kept' (Test-Path "$classes\TextGrab.GrabFrame")
    Shot '2-off'
    Stop-App

    $w = Start-App
    $t = Get-Toggle $w $textId
    $left = Get-TextEntries
    Check 'restart: setting is still off' (-not (Test-On $t))
    Check 'restart: nothing registered again' ($left.Count -eq 0) ($left -join ',')

    $i = Get-Toggle $w $imageId
    if (Test-On $i) { Switch-Toggle $i }
    Switch-Toggle $i
    $types = Get-Item "$classes\Applications\Text-Grab.exe\SupportedTypes" -ErrorAction SilentlyContinue
    Check 'images on, text off: images registered, no text entries' ($types -and $types.ValueCount -gt 0 -and (Get-TextEntries).Count -eq 0) "types=$($types.ValueCount)"

    Switch-Toggle $t
    $n2 = (Get-TextEntries).Count
    Check 'turned on again: entries back' ((Test-On $t) -and $n2 -eq $n) "count=$n2"
    Switch-Toggle $t
    $types = Get-Item "$classes\Applications\Text-Grab.exe\SupportedTypes" -ErrorAction SilentlyContinue
    Check 'text off again: images entries kept' ($types -and $types.ValueCount -gt 0 -and (Get-TextEntries).Count -eq 0)

    Switch-Toggle $i
    Check 'both off: app key removed' (-not (Test-AppKey))
    Shot '3-both-off'
} catch {
    Check 'script finished' $false $_.Exception.Message
    Shot 'error'
    # Without the window, still check what startup registers with the setting on and off.
    $n = (Get-TextEntries).Count
    Check 'no window: startup registers when on' ($n -gt 50) "count=$n"
    Stop-App
    foreach ($p in $progIds) { Remove-Item "$classes\$p" -Recurse -ErrorAction SilentlyContinue }
    $before = (Get-TextEntries).Count
    $env:TEXT_GRAB_AUTOMATION_PROFILE = $profileDir = Join-Path $env:RUNNER_TEMP 'tg-profile-off'
    New-Item -ItemType Directory -Force $profileDir | Out-Null
    '{"RegisterTextFileAssociations": false}' | Set-Content (Join-Path $profileDir 'seed.json')
    $script:app = Start-Process $exe.FullName -ArgumentList 'Settings' -PassThru -WorkingDirectory $exe.DirectoryName
    Start-Sleep 20
    Check 'no window: startup registers nothing when off' ((Get-TextEntries).Count -eq $before) "before=$before"
} finally {
    Show-Events
    Stop-App
}

$level = if ($script:failed) { 'error' } else { 'notice' }
Write-Host "::$level title=App check::$($results -join '%0A')"
exit $(if ($script:failed) { 1 } else { 0 })
