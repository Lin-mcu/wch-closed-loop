# Internal stage, dot-sourced in closed_loop.ps1 run scope.
# -------------------------------------------------------------- 2. static: cppcheck
$stage = 'check'
Log '--- static analysis ---'
$cppCfg = if ($profile.static) { $profile.static.cppcheck } else { $null }
$cppEnabled = ($null -ne $cppCfg) -and ("$($cppCfg.enabled)" -ne 'false')
if ($SkipStatic) {
    Set-Step 'static_cppcheck' 'SKIPPED' 'disabled (-SkipStatic)' $false @{ enabled = $false; reason = 'skip switch' }
} elseif (-not $cppEnabled) {
    Set-Step 'static_cppcheck' 'SKIPPED' 'not configured in profile (static.cppcheck.enabled=false or missing)' $false @{ enabled = $false }
} elseif (-not $cppcheck) {
    Set-Step 'static_cppcheck' 'SKIPPED' 'cppcheck.exe not found; run doctor.ps1 -Fix (winget Cppcheck.Cppcheck)' $true @{ enabled = $true; reason = 'tool missing' }
} else {
    $argv = New-Object System.Collections.ArrayList
    [void]$argv.Add('--enable=' + $(if ($cppCfg.enable) { "$($cppCfg.enable)" } else { 'warning,performance,portability' }))
    [void]$argv.Add('--std=' + $(if ($cppCfg.std) { "$($cppCfg.std)" } else { 'c99' }))
    [void]$argv.Add('--language=c')
    [void]$argv.Add('--inline-suppr')
    [void]$argv.Add('--template={file}:{line}:{column}: {severity}: {message} [{id}]')
    $suppress = if ($cppCfg.suppress) { @($cppCfg.suppress) } else { @('missingIncludeSystem', 'unusedFunction', 'constParameterPointer') }
    foreach ($s in $suppress) { if ("$s" -ne '') { [void]$argv.Add('--suppress=' + "$s") } }
    if ($cppCfg.defines) { foreach ($d in @($cppCfg.defines)) { if ("$d" -ne '') { [void]$argv.Add('-D' + "$d") } } }
    if ($cppCfg.includes) { foreach ($i in @($cppCfg.includes)) { if ("$i" -ne '') { [void]$argv.Add('-I' + "$i") } } }
    if (!$cppCfg.files) { throw 'Missing static.cppcheck.files' }
    $files = @($cppCfg.files)
    foreach ($f in $files) { [void]$argv.Add("$f") }
    $cr = Invoke-Exe -Exe $cppcheck.path -Arguments @($argv) -TimeoutSec 900 -WorkingDirectory $projectDirFull
    $findings = @($cr.lines | Where-Object { $_ -match ':\d+:\d+: (error|warning|style|performance|portability|information):' })
    $logLines = @(("tool: " + $cppcheck.version + " @ " + $cppcheck.path), ("args: " + ($argv -join ' ')), ("exit: " + $cr.code), '') + $cr.lines
    Write-Utf8Lines (Join-Path $runDir 'static\cppcheck.log') $logLines
    if ($cr.code -eq 0 -and $findings.Count -eq 0) {
        Set-Step 'static_cppcheck' 'PASS' ("0 findings (" + $files.Count + " file(s))") $false @{ tool = $cppcheck.version; exit = $cr.code; findings = 0; files = $files; log = 'static\cppcheck.log' }
    } else {
        $first = if ($findings.Count -gt 0) { ($findings | Select-Object -First 2) -join ' | ' } else { ($cr.lines | Select-Object -Last 3) -join ' | ' }
        Set-Step 'static_cppcheck' 'FAIL' ("exit " + $cr.code + " ; findings=" + $findings.Count + " ; " + $first) $false @{ tool = $cppcheck.version; exit = $cr.code; findings = $findings; log = 'static\cppcheck.log' }
        throw 'cppcheck findings'
    }
}

# -------------------------------------------------------------- 3. static: GCC -fanalyzer
$anaCfg = if ($profile.static) { $profile.static.analyzer } else { $null }
$anaEnabled = ($null -ne $anaCfg) -and ("$($anaCfg.enabled)" -ne 'false')
if ($SkipStatic) {
    Set-Step 'static_analyzer' 'SKIPPED' 'disabled (-SkipStatic)' $false @{ enabled = $false; reason = 'skip switch' }
} elseif (-not $anaEnabled) {
    Set-Step 'static_analyzer' 'SKIPPED' 'not configured in profile (static.analyzer.enabled=false or missing)' $false @{ enabled = $false }
} elseif (-not $gcc) {
    Set-Step 'static_analyzer' 'SKIPPED' 'WCH RISC-V GCC not found; run doctor.ps1 -Fix' $true @{ enabled = $true; reason = 'tool missing' }
} else {
    $anaLines = New-Object System.Collections.ArrayList
    [void]$anaLines.Add("tool: $($gcc.version) @ $($gcc.path)")
    if (!$anaCfg.files) { throw 'Missing static.analyzer.files' }
    $anaFiles = @($anaCfg.files)
    $allOk = $true
    $idx = 0
    foreach ($f in $anaFiles) {
        $idx++
        $aArgs = New-Object System.Collections.ArrayList
        if ($anaCfg.flags) { foreach ($fl in @($anaCfg.flags)) { if ("$fl" -ne '') { [void]$aArgs.Add("$fl") } } }
        [void]$aArgs.Add('-std=' + $(if ($anaCfg.std) { "$($anaCfg.std)" } else { 'gnu99' }))
        if ($anaCfg.defines) { foreach ($d in @($anaCfg.defines)) { if ("$d" -ne '') { [void]$aArgs.Add('-D' + "$d") } } }
        if ($anaCfg.includes) { foreach ($i in @($anaCfg.includes)) { if ("$i" -ne '') { [void]$aArgs.Add('-I' + "$i") } } }
        $objFile = Join-Path $runDir ("static\analyzer_" + $idx + ".o")
        if ($anaCfg.werror -eq $true) { [void]$aArgs.Add('-Werror') }
        foreach ($extra in @('-Wall', '-Wextra', '-fanalyzer', '-c', "$f", '-o', $objFile)) { [void]$aArgs.Add($extra) }
        $ar = Invoke-Exe -Exe $gcc.path -Arguments @($aArgs) -TimeoutSec 600 -WorkingDirectory $projectDirFull
        [void]$anaLines.Add("--- file: $f (exit $($ar.code)) ---")
        foreach ($l in $ar.lines) { [void]$anaLines.Add($l) }
        if (Test-Path -LiteralPath $objFile) { Remove-Item -LiteralPath $objFile -Force -ErrorAction SilentlyContinue }
        if ($ar.code -ne 0) { $allOk = $false }
    }
    Write-Utf8Lines (Join-Path $runDir 'static\analyzer.log') @($anaLines)
    if ($allOk) {
        Set-Step 'static_analyzer' 'PASS' ("compilation succeeded (" + $anaFiles.Count + " file(s), -Wall -Wextra -fanalyzer)") $false @{ tool = $gcc.version; files = $anaFiles; log = 'static\analyzer.log' }
    } else {
        $tail = (($anaLines | Select-Object -Last 4) -join ' | ')
        Set-Step 'static_analyzer' 'FAIL' ('gcc -fanalyzer reported errors: ' + $tail) $false @{ tool = $gcc.version; files = $anaFiles; log = 'static\analyzer.log' }
        throw 'static analyzer errors'
    }
}

if (!$SkipStatic -and $profile.static.cmd) {
    $checkResult = Invoke-CmdLine $profile.static.cmd $projectDirFull @($gccDir,$makeDir)
    Write-Utf8Lines (Join-Path $runDir 'static\custom.log') $checkResult.lines
    if ($checkResult.code) { throw "Custom check exit $($checkResult.code)" }
    Set-Step 'static_custom' 'PASS' 'See static/custom.log'
}
if ($Action -eq 'check' -and !$cppEnabled -and !$anaEnabled -and !$profile.static.cmd) { Set-Step 'check' 'UNAVAILABLE' 'No checks configured' $true }
