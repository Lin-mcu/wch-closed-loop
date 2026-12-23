# Internal stage, dot-sourced in closed_loop.ps1 run scope.
$sw.Stop()
$finishedLocal = Get-IsoLocal
$finishedUtc = Get-UtcStamp
foreach ($key in 'build','probe','backup','flash','verify','serial') {
    if (!$steps.Contains($key)) {
        $requested = switch ($key) { build {$doBuild} probe {$doProbe} backup {$doBackup} flash {$doFlash} verify {$doVerify} serial {$doSerial} }
        $status = if ($requested -or ($missingTarget -and $key -in 'backup','flash','verify')) { 'SKIPPED' } else { 'NOT_REQUIRED' }
        $steps[$key] = @{status=$status; detail='not executed'; degraded=$false}
    }
}
$statuses = @($steps.Keys | ForEach-Object { $steps[$_].status })
$hasFail = ($statuses -contains 'FAIL')
$hasManual = ($statuses -contains 'MANUAL')
$hasDegraded = (@($steps.Values | Where-Object { $_.degraded }).Count -gt 0)
if ($hasFail) { $verdict = 'FAIL'; $exitCode = 1 }
elseif ($fatalError) { $verdict = 'FAIL'; $exitCode = 1 }
elseif ($hasManual) { $verdict = 'MANUAL'; $exitCode = 4 }
elseif ($hasDegraded) { $verdict = 'PARTIAL'; $exitCode = 3 }
else { $verdict = 'PASS'; $exitCode = 0 }
if ($fatalError -and -not $hasFail -and $problems.Count -eq 0) { [void]$problems.Add('fatal: ' + $fatalError) }

$functional = @($steps.Keys | Where-Object {
    (($_ -eq 'monitor' -and $steps.monitor.data.asserted) -or ($_ -like 'test_*' -and $steps[$_].data.evidence -eq 'assertion') -or ($_ -eq 'serial' -and ($steps.serial.data.verifier -eq 'builtin_serial' -or $steps.serial.data.asserted))) -and $steps[$_].status -eq 'PASS'
}).Count -gt 0
# A byte count, negative filter, or unrelated project test cannot identify APP output.
$appOutput = ($steps.monitor.status -eq 'PASS' -and $steps.monitor.data.asserted) -or
    ($steps.serial.status -eq 'PASS' -and $steps.serial.data.asserted -and
        ($profile.serial.expect.contains -or $profile.serial.expect.regex -or $profile.serial.expect.hex -or
         @($profile.serial.steps | Where-Object { $_.expect }).Count))
if ($isIsp -and $appOutput -and $steps.flash.status -eq 'PASS' -and $steps.verify.status -eq 'PASS' -and
    $steps.reset.status -eq 'INFO' -and !$fatalError) { $deviceState='ISP reset requested, configured APP output matched' }
$complete = !$profile.flash.custom_cmd -and !$profile.verify.custom_cmd -and $verdict -eq 'PASS' -and $steps.build.status -eq 'PASS' -and $steps.flash.status -eq 'PASS' -and $steps.verify.status -eq 'PASS' -and $functional
$scope = if ($complete) { 'full' } elseif ($Action -eq 'run') { 'selected' } else { $Action }
$gitInfo = Get-ProjectGitInfo $projectDirFull
$result = [ordered]@{
    schema_version = 1
    kind           = 'closed_loop_run'
    protection     = $probeInfo.protection
    full_restore   = [bool]($restore -and $Full)
    channel_label  = $channelLabel
    assertions     = @{serial=$profile.serial.expect;monitor=$profile.monitor.expect_regex;tests=@($profile.tests | Where-Object { $_.expect_regex } | Select-Object name,expect_regex)}
    channel        = $channel
    action         = $Action
    device_state   = $deviceState
    evidence       = @{app_output_matched=[bool]$appOutput;isp_entry=$steps.isp_entry.data;isp_verify=[bool]$steps.verify.data.isp_verify;isp_unprotect=[bool]($steps.Contains('unprotect') -and $steps['unprotect'].status -eq 'PASS');native_readback=[bool]$steps.verify.data.bytes;function_asserted=$functional;custom_flash=[bool]$profile.flash.custom_cmd}
    scope          = $scope
    full_loop      = $complete
    linked_probe   = $linkedProbe
    staged_acceptance = $(if ($steps.link_flash.data) { @{flash=$steps.link_flash.data;assertions_passed=($functional -and $verdict -eq 'PASS');device_reprobed=$false} })
    backend        = $backend
    run_id         = $stamp + '_' + $runId
    verdict        = $verdict
    exit_code      = $exitCode
    started_local  = $startedLocal
    started_utc    = $startedUtc
    finished_local = $finishedLocal
    finished_utc   = $finishedUtc
    duration_s     = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    skill_version  = $skillVersion
    skill_root     = $skillRoot
    data_root      = $dataRoot
    host           = [ordered]@{ name = $env:COMPUTERNAME; user = $env:USERNAME; ps_version = $PSVersionTable.PSVersion.ToString() }
    profile        = [ordered]@{ name = "$($profile.name)"; path = $profileFile; sha256 = $(if ($profileFile) { Get-Sha256 $profileFile }); schema_version = 1; vendor = "$($profile.vendor)" }
    project_dir    = $projectDirFull
    project_git    = @{ available = $gitInfo.available; commit = $gitInfo.commit; dirty = $gitInfo.dirty; branch = $gitInfo.branch }
    reports_dir    = $reportsRoot
    run_dir        = $runDir
    tools          = [ordered]@{ wchisp=$ispTool; openocd=(Copy-ToolInfo $openocd); wlink = (Copy-ToolInfo $wlink); gcc = (Copy-ToolInfo $gcc); make = (Copy-ToolInfo $make); cppcheck = (Copy-ToolInfo $cppcheck); python = (Copy-ToolInfo $python) }
    options        = [ordered]@{ skip_flash = [bool]$SkipFlash; skip_serial = [bool]$SkipSerial; skip_static = [bool]$SkipStatic; serial_port_override = $SerialPort }
    backup         = $backupInfo
    fatal_error    = $fatalError
    problems       = @($problems)
    steps          = $steps
    artifacts      = [ordered]@{ run_json = 'run.json'; summary_md = 'summary.md'; run_log = 'run.log'; env_report = $(if ($envReportPath -and (Test-Path -LiteralPath $envReportPath)) { 'env_report.json' } else { $null }) }
}
Write-JsonFile (Join-Path $runDir 'run.json') $result

# latest.json pointer
try {
    $latest = [ordered]@{ scope=$scope; full_loop=$complete; schema_version = 1; run_id = $result.run_id; verdict = $verdict; exit_code = $exitCode; finished_local = $finishedLocal; duration_s = $result.duration_s; profile = "$($profile.name)"; project_dir = $projectDirFull; run_dir = $runDir; run_json = (Join-Path $runDir 'run.json'); summary_md = (Join-Path $runDir 'summary.md') }
    Write-JsonFile (Join-Path $reportsRoot 'latest.json') $latest
} catch { }

# summary.md (UTF-8 without BOM)
$md = New-Object System.Collections.ArrayList
[void]$md.Add('# ' + $scope + ' report: ' + $verdict + ' | full_loop=' + $complete)
[void]$md.Add('')
[void]$md.Add('- Run ID: `' + $result.run_id + '`')
[void]$md.Add('- Time: ' + $startedLocal + ' -> ' + $finishedLocal + ' (' + $result.duration_s + ' s)')
[void]$md.Add('- Skill: wch-closed-loop ' + $skillVersion + '; profile: `' + $profile.name + '` (sha256 `' + $result.profile.sha256 + '`)')
[void]$md.Add('- Project: `' + $projectDirFull + '`' + $(if ($gitInfo.available -and $gitInfo.commit) { ' (git ' + $gitInfo.commit.Substring(0, [Math]::Min(10, $gitInfo.commit.Length)) + $(if ($gitInfo.dirty) { ', dirty' } else { '' }) + ')' } else { '' }))
[void]$md.Add('- Verdict: **' + $verdict + '** (exit ' + $exitCode + ')')
if ($fatalError) { [void]$md.Add('- Stop reason: ' + $fatalError) }
[void]$md.Add('')
[void]$md.Add('## Tools')
[void]$md.Add('')
[void]$md.Add('| Tool | Version | Path |')
[void]$md.Add('|---|---:|---|---|')
if ($ispTool) { [void]$md.Add("| wchisp SHA256 | $($ispTool.sha256) | $($ispTool.source) |") }
foreach ($tn in @('gcc', 'make', 'cppcheck', 'python', 'wlink', 'openocd', 'wchisp')) {
    $ti = $result.tools[$tn]
    if ($ti) { [void]$md.Add('| ' + $tn + ' | ' + ($ti.version -replace '\|', '/') + ' | `' + $ti.path + '` |') } else { [void]$md.Add('| ' + $tn + ' | (not detected or not used) | |') }
}
[void]$md.Add('')
[void]$md.Add('## Steps')
[void]$md.Add('')
[void]$md.Add('| Step | ms | Status | Details |')
[void]$md.Add('|---|---:|---|---|')
foreach ($k in $steps.Keys) {
    $st = $steps[$k]
    $tag = $st.status
    if ($st.degraded) { $tag += ' (degraded)' }
    [void]$md.Add('| ' + $k + ' | ' + $st.elapsed_ms + ' | ' + $tag + ' | ' + (("$($st.detail)") -replace '\|', '/') + ' |')
}
[void]$md.Add('')
[void]$md.Add('## Key evidence')
if ($steps.isp_entry) {
    $entry = $steps.isp_entry.data
    [void]$md.Add("- ISP mode: $($entry.mode), prompts: $($entry.attempts -join ', '), handshake: $($entry.handshake), physical BOOT action: $($entry.physical_boot)")
    if ($entry.layout) { [void]$md.Add("- ISP layout: " + ($entry.layout | ConvertTo-Json -Compress)) }
}
if ($linkedProbe) {
    [void]$md.Add("- Linked probe $IspProbeRunId, prior protection: $($linkedProbe.protection), device re-probed: $($linkedProbe.device_reprobed)")
}
if ($result.staged_acceptance) {
    [void]$md.Add("- Linked ISP flash $FlashRunId, prior UID $priorUid, SHA256 $priorHash")
    [void]$md.Add("- Current assertions passed: $($result.staged_acceptance.assertions_passed). Device identity not re-probed.")
}
if ($probeInfo -and $probeInfo.protection) {
    [void]$md.Add("- Protection: $($probeInfo.protection), APP output matched: $appOutput")
} elseif ($appOutput) {
    [void]$md.Add("- APP output matched: $appOutput")
}
[void]$md.Add("- Device state: $deviceState")
[void]$md.Add("- ISP verify: $($result.evidence.isp_verify), ISP unprotect: $($result.evidence.isp_unprotect), native readback: $($result.evidence.native_readback), functional assertion: $functional")
if ($Action -eq 'isp-unprotect') { [void]$md.Add('- WARNING: isp-unprotect is destructive; original firmware may be erased and no backup was possible while protected.') }
[void]$md.Add('')
if ($steps.build.status -eq 'PASS') { [void]$md.Add('- Firmware: `' + $steps['build'].data.bin + '` (' + $steps['build'].data.bin_bytes + ' B, sha256 `' + $steps['build'].data.bin_sha256 + '`)') }
if ($steps.build.data.resources) { [void]$md.Add('- GNU size (bytes): ' + ($steps.build.data.resources | ConvertTo-Json -Compress)) }
if ($steps.probe.status -eq 'PASS') { [void]$md.Add('- Chip: ' + $steps['probe'].data.chip_line + $(if ($steps['probe'].data.uid) { ', UID `' + $steps['probe'].data.uid + '`' } else { '' })) }
if ($steps.Contains('unprotect') -and $steps['unprotect'].status -eq 'PASS' -and $steps['unprotect'].data) {
    $ud = $steps['unprotect'].data
    [void]$md.Add('- ISP unprotect: ' + $ud.before + ' -> ' + $ud.after + '; no flash performed (see `unprotect/unprotect.log`, `unprotect/after.log`)')
}
if ($backupInfo) {
    [void]$md.Add('- Backup: `' + $backupInfo.file + '` (' + $backupInfo.source + ', ' + $backupInfo.size + ' B, sha256 `' + $backupInfo.sha256 + '`)')
    [void]$md.Add('- Restore command: `' + $backupInfo.restore_cmd + '`')
    [void]$md.Add('- Backup manifest: `' + $backupInfo.manifest + '`')
}
if ($steps.Contains('verify') -and $steps['verify'].status -eq 'PASS' -and $steps['verify'].data -and $steps['verify'].data.bytes) {
    [void]$md.Add('- Readback verification: ' + $steps['verify'].data.bytes + ' B, diffBytes=' + $steps['verify'].data.diff_bytes + ', dump sha256 `' + $steps['verify'].data.dumped_sha256 + '`')
}
if ($steps.Contains('serial')) {
    $ss = $steps['serial']
    if ($ss.data -and $ss.data.counts) {
        $c = $ss.data.counts
        [void]$md.Add('- Serial: ' + $ss.data.port + '@' + $ss.data.baud + ', lines=' + $c.total_lines + ', boot=' + $c.boot + ', ready=' + $c.ready + ', clk=' + $c.clk + ', led=' + $c.led + ', data=' + $c.data)
        if ($ss.data.clock) { [void]$md.Add('- Clock snapshot: `' + $ss.data.clock + '`') }
        if ($ss.data.host_data_deltas_s) { [void]$md.Add('- Host-side [DATA] intervals (s): ' + (@($ss.data.host_data_deltas_s) -join ', ')) }
        if ($ss.data.first_events) { [void]$md.Add('- First event: `' + (@($ss.data.first_events)[0]) + '`') }
        if ($ss.data.last_events) { [void]$md.Add('- Last event: `' + (@($ss.data.last_events)[-1]) + '`') }
    } elseif ($ss.data -and $ss.data.verifier -eq 'capture') {
        [void]$md.Add('- Serial capture: ' + $ss.data.port + '@' + $ss.data.baud + ', bytes=' + $ss.data.bytes + ', asserted=' + $ss.data.asserted + ', status=' + $ss.status)
    } elseif ($ss.data -and $ss.data.verifier -eq 'custom') {
        [void]$md.Add('- Serial (custom verifier): ' + $ss.data.port + '@' + $ss.data.baud + ', ' + $ss.status)
    }
}
if ($steps.Contains('debug') -and $steps['debug'].status -eq 'PASS' -and $steps['debug'].data) {
    $ds = $steps['debug'].data
    $debugFinish = if ($ds.reset_after) { 'reset run requested' } else { 'resume requested' }
    [void]$md.Add('- Debug snapshot: PC `' + $ds.pc + '`, SP `' + $ds.sp + '`; ' + $debugFinish + ' (see `debug.log`)')
    if ($ds.snapshot -and @($ds.snapshot).Count -gt 0) { [void]$md.Add('- Board snapshot lines: ' + @($ds.snapshot).Count + ' (see `debug.log`)') }
}
[void]$md.Add('')
[void]$md.Add('## Problems')
[void]$md.Add('')
if ($problems.Count -gt 0) { foreach ($p in $problems) { [void]$md.Add('- ' + $p) } } else { [void]$md.Add('- None') }
[void]$md.Add('')
[void]$md.Add('## Artifacts')
[void]$md.Add('')
[void]$md.Add('- `run.json`, `run.log`, `summary.md`, `env_report.json`')
[void]$md.Add('- `build\build.log`, `static\cppcheck.log`, `static\analyzer.log`, `flash\probe.log`, `flash\flash.log`, `flash\verify.log`, `flash\backup.log`, `unprotect\unprotect.log`, `unprotect\after.log`, `serial\verifier.log`, `serial\capture.log`, `serial\acceptance.json` (files depend on enabled steps)')
[void]$md.Add('')
[void]$md.Add('## Next steps')
[void]$md.Add('')
if ($verdict -eq 'PASS') {
    [void]$md.Add('- Only the listed successful checks passed. See scope and full_loop above.')
    if ($Action -eq 'isp-unprotect') { [void]$md.Add('- Unprotect completed without flashing. Probe again and obtain separate authorization before flash or run.') }
} elseif ($verdict -eq 'PARTIAL') {
    [void]$md.Add('- Review unavailable or degraded steps before retrying.')
} elseif ($verdict -eq 'MANUAL') {
    [void]$md.Add('- The verifier requests manual confirmation. Confirm the result and update `docs\wch-loop\acceptance\`; this is not an automatic PASS.')
} else {
    [void]$md.Add('- Resolve the problems and failed steps above. See `references\troubleshooting.md` for common causes such as serial output, chip mismatch, or backup failures.')
}
Write-Utf8Lines (Join-Path $runDir 'summary.md') @($md)

Log ("=== RESULT: " + $verdict + " scope=$scope full_loop=$complete" + " (exit " + $exitCode + ")  run_dir=" + $runDir + " ===")
Log ("summary: " + (Join-Path $runDir 'summary.md'))
