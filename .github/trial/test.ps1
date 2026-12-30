# Temporary trial helper: runs one test project and repeats its outcome as a note on the run.
$project = $args[0]
$rest = @($args | Select-Object -Skip 1)
$log = "$([IO.Path]::GetFileNameWithoutExtension($project)).log"
dotnet test --project $project @rest 2>&1 | Tee-Object $log
$code = $LASTEXITCODE
$lines = Get-Content $log | ForEach-Object { $_ -replace '\x1b\[[0-9;]*m', '' }
$failed = $lines | Where-Object { $_ -match '^\s*failed ' } | Select-Object -Unique -First 40
$summary = $lines | Where-Object { $_ -match '^\s*(total|failed|succeeded|skipped|duration):|Test run summary| error ' } | Select-Object -Last 12
$level = if ($code) { 'error' } else { 'notice' }
Write-Host "::$level title=$project exit $code::$((@($summary) + @($failed) | ForEach-Object { $_.Trim() }) -join '%0A')"
exit $code
