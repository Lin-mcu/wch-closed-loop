# Internal stage, dot-sourced in closed_loop.ps1 run scope.
$stage = 'serial'
# -------------------------------------------------------------- 8. reset + serial verification
if ($missingTarget) { Set-Step 'serial' 'SKIPPED' 'No confirmed target' }
elseif ($Action -eq 'serial' -and !$doSerial) {
    Set-Step 'serial' 'UNAVAILABLE' 'Set serial configuration or -SerialPort' $true
} elseif ($SkipSerial) {
    Set-Step 'serial' 'SKIPPED' 'disabled (-SkipSerial)' $false @{ enabled = $false; reason = 'skip switch' }
} elseif (-not $profile.serial -or ("$($profile.serial.enabled)" -eq 'false')) {
    Set-Step 'serial' 'SKIPPED' 'not configured in profile (serial.enabled=false or missing)' $false @{ enabled = $false }
} else {
    Log '--- serial verification ---'
    if ($needReset -and !$doProbe -and $backend -eq 'wlink') { Assert-WlinkSelection }
    $serialOut = Join-Path $runDir 'serial'
    $verifierKind = if ($profile.serial.verifier) { "$($profile.serial.verifier)" } else { 'capture' }
    $baud = if ($profile.serial.baud) { [int]$profile.serial.baud } else { 115200 }
    $seconds = if ($profile.serial.seconds) { [double]$profile.serial.seconds } else { 6.5 }
    $resetMode = if ($profile.reset -and $profile.reset.mode) { "$($profile.reset.mode)" } elseif ($needReset) { 'wlink_reset_quit' } else { 'none' }
    $resetCustom = if ($profile.reset) { "$($profile.reset.custom_cmd)" } else { '' }
    if ($isIsp) {
        if ($resetMode -ne 'none') { Log "INFO: wchisp monitor/serial reset.mode=$resetMode is ignored; use external reset/boot control." }
        $resetMode = 'none'
    }
    if ($backend -eq 'openocd' -and $resetMode -ne 'custom') { $resetMode = 'none' }
    $resetNote = ''
    $triggerCmd = $null

    if ($verifierKind -eq 'none') {
        Set-Step 'serial' 'SKIPPED' 'disabled by profile (serial.verifier=none)' ($Action -eq 'serial') @{ enabled = $false; reason = 'verifier none' }
    } elseif (-not $python) {
        Set-Step 'serial' 'SKIPPED' 'Python 3 not found; run doctor.ps1 -Fix' $true @{ enabled = $true; reason = 'tool missing' }
    } else {
        $port = if ($SerialPort) { $SerialPort } elseif ($profile.serial.port) { "$($profile.serial.port)" } else { 'auto' }
        if ($port -eq 'auto') {
            $ports = Get-SerialPorts $python.path
            $candidates = @()
            if ($ports) { $candidates = @($ports) }
            if ($candidates.Count -eq 1) { $port = $candidates[0].device }
            else {
                $cand = if ($ports) { (@($ports) | ForEach-Object { $_.device + ':' + $_.description + $(if ($_.vid) { ' [' + $_.vid + ':' + $_.pid + ']' } else { '' }) }) -join ' ; ' } else { 'none' }
                Set-Step 'serial' 'FAIL' ("serial.port is 'auto' but no unique serial port was found; candidates: " + $cand + " ; set serial.port in the profile or pass -SerialPort") $false @{ enabled = $true; port = 'auto' }
                throw 'serial port'
            }
        }

        Enter-LoopLock "serial:$port"
        if ($verifierKind -eq 'capture') {
            $budget = $seconds
            foreach ($request in $profile.serial.steps) {
                $budget += if ($request.timeout_ms) { $request.timeout_ms / 1000.0 } else { $seconds }
            }
            $settings = $profile.serial | Select-Object * -ExcludeProperty trigger,check_ocd
            if ($isIsp -and $doFlash -and $port -eq $ispPort) {
                $settings | Add-Member NoteProperty isp_handoff $true -Force
                Log 'Reopening ISP UART for APP capture. Early output may precede capture.'
            }
            if ($deferOcd) {
                $guard = 'init; halt; if {[wch_loop_probe] ne {' + $probeInfo.identity + '}} {error {target changed}}; reset run; echo WCH_LOOP_DONE; shutdown'
                $settings | Add-Member NoteProperty trigger @($openocd.path,'-f',$boardConfig,'-c',$guard)
                $settings | Add-Member NoteProperty check_ocd $true
                $resetViaSerial=$true
            } elseif ($resetMode -eq 'wlink_reset_quit') {
                if (!$wlink) { throw 'wlink reset unavailable' }
                $settings | Add-Member NoteProperty trigger (@($wlink.path) + $deviceArgs + @('reset','quit'))
                $resetViaSerial = $true
            } elseif ($resetMode -eq 'custom') {
                if (!$resetCustom) { throw 'Missing reset.custom_cmd' }
                $settings | Add-Member NoteProperty trigger @('cmd.exe','/d','/c',$resetCustom)
                $resetViaSerial = $true
            }
            Write-JsonFile (Join-Path $serialOut 'settings.json') $settings
            $r = Invoke-Exe $python.path @((Join-Path $skillRoot 'scripts\serial_capture.py'),$serialOut,$port) ([int]($budget+90)) $projectDirFull
            Write-Utf8Lines (Join-Path $serialOut 'verifier.log') $r.lines
            if ($r.code) { throw "Serial capture failed: $($r.text)" }
            $acc = Read-JsonFile (Join-Path $serialOut 'acceptance.json')
            if ($acc.verdict -ne 'PASS') { throw 'Missing capture evidence' }
            $asserted = [bool](@($profile.serial.steps | Where-Object { $_.expect }).Count -gt 0 -or @($profile.serial.expect.PSObject.Properties | Where-Object {
                    $_.Name -in 'min_bytes','contains','hex','regex','reject_regex' -and $_.Value
                }).Count -gt 0)
            Set-Step 'serial' 'PASS' "$port $($acc.bytes) bytes (asserted=$asserted)" $false @{verifier='capture';bytes=$acc.bytes;asserted=$asserted;seconds=$seconds;port=$port;baud=$baud}
        } elseif ($verifierKind -eq 'builtin_serial') {
            $builtin = Join-Path $skillRoot 'scripts\serial_acceptance.py'
            $exp = if ($profile.serial.expect) { $profile.serial.expect } else { $null }
            $ledP = if ($exp -and $exp.led_period_ms) { [int]$exp.led_period_ms } else { 500 }
            $dataP = if ($exp -and $exp.data_period_ms) { [int]$exp.data_period_ms } else { 1000 }
            $minData = if ($exp -and $exp.min_data) { [int]$exp.min_data } else { 2 }
            if ($resetMode -eq 'wlink_reset_quit') {
                if ($wlink) {
                    $triggerCmd = '"' + $wlink.path + '" ' + ($deviceArgs -join ' ') + ' reset quit'
                    $resetNote = 'trigger: wlink reset quit (passed to verifier)'
                    $resetViaSerial = $true
                }
                else { Set-Step 'serial' 'FAIL' 'reset.mode=wlink_reset_quit but wlink.exe was not found' $false @{ enabled = $true }; throw 'wlink missing for reset' }
            } elseif ($resetMode -eq 'custom') {
                if (-not $resetCustom) { Set-Step 'serial' 'FAIL' 'reset.mode=custom but reset.custom_cmd is empty' $false @{ enabled = $true }; throw 'reset custom missing' }
                $rr = Invoke-CmdLine -cmdLine $resetCustom -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
                $resetNote = "custom reset exit $($rr.code)"
                if ($rr.code -ne 0) { Set-Step 'serial' 'FAIL' ("custom reset command failed (exit $($rr.code)): " + (($rr.lines | Select-Object -Last 2) -join ' | ')) $false @{ enabled = $true; port = $port }; throw 'reset failed' }
                $resetViaSerial = $true
            } else { $resetNote = 'reset.mode=none' }
            $argv = @($builtin, '--port', $port, '--baud', "$baud", '--seconds', "$seconds", '--out-dir', $serialOut,
                '--led-period-ms', "$ledP", '--data-period-ms', "$dataP", '--min-data', "$minData")
            if ($triggerCmd) { $argv += @('--trigger', $triggerCmd) }
            $sr = Invoke-Exe -Exe $python.path -Arguments $argv -TimeoutSec ([int]($seconds + 90))
            Write-Utf8Lines (Join-Path $runDir 'serial\verifier.log') (@(("verifier: " + $builtin + " (builtin_serial)"), ("port: $port baud: $baud seconds: $seconds"), ("reset: " + $resetNote), ("exit: " + $sr.code), '') + $sr.lines)
            $acc = Read-JsonFile (Join-Path $serialOut 'acceptance.json')
            if (-not $acc) {
                $tail2 = (($sr.lines | Select-Object -Last 3) -join ' | ')
                Set-Step 'serial' 'FAIL' ("verifier produced no acceptance.json (exit $($sr.code)): " + $tail2) $false @{ enabled = $true; port = $port; baud = $baud; log = 'serial\verifier.log' }
                throw 'serial capture failed'
            }
            $accProblems = @()
            if ($acc.problems) { $accProblems = @($acc.problems) }
            foreach ($p in $accProblems) { [void]$problems.Add('serial: ' + $p) }
            $counts = $acc.counts
            $deltas = @()
            if ($acc.host_data_deltas_s) { $deltas = @($acc.host_data_deltas_s) }
            $detail = ("lines=" + $counts.total_lines + " boot=" + $counts.boot + " ready=" + $counts.ready + " clk=" + $counts.clk + " led=" + $counts.led + " data=" + $counts.data +
                " ; host DATA deltas=" + ($deltas -join ',') + " s ; problems=" + $accProblems.Count)
            $sData = @{
                enabled = $true; verifier = 'builtin_serial'; port = $port; baud = $baud; seconds = $seconds; trigger = $triggerCmd; reset = $resetNote
                report = 'serial\acceptance.json'; capture = 'serial\capture.log'; counts = $counts; host_data_deltas_s = $deltas
                first_events = @($acc.first_events); last_events = @($acc.last_events); problems = $accProblems; clock = $acc.clock; boot = $acc.boot; ready = $acc.ready
            }
            if ("$($acc.verdict)" -eq 'PASS' -and $sr.code -eq 0) {
                Set-Step 'serial' 'PASS' $detail $false $sData
            } else {
                $pText = if ($accProblems.Count -gt 0) { ($accProblems | Select-Object -First 3) -join ' | ' } else { (($sr.lines | Select-Object -Last 2) -join ' | ') }
                Set-Step 'serial' 'FAIL' ($detail + " ; " + $pText) $false $sData
                throw 'serial verification failed'
            }
        } elseif ($verifierKind -eq 'custom') {
            $cvRel = "$($profile.serial.custom_verifier)"
            if (-not $cvRel) { Set-Step 'serial' 'FAIL' 'serial.verifier=custom but serial.custom_verifier is empty' $false @{ enabled = $true }; throw 'custom verifier missing' }
            $cv = if ([IO.Path]::IsPathRooted($cvRel)) { $cvRel } else { Join-Path $projectDirFull $cvRel }
            if (-not (Test-Path -LiteralPath $cv -PathType Leaf)) { Set-Step 'serial' 'FAIL' ("custom verifier script not found: " + $cv) $false @{ enabled = $true }; throw 'custom verifier missing' }
            # reset synchronously before starting the custom verifier
            if ($resetMode -eq 'wlink_reset_quit') {
                if (-not $wlink) { Set-Step 'serial' 'FAIL' 'reset.mode=wlink_reset_quit but wlink.exe was not found' $false @{ enabled = $true }; throw 'wlink missing for reset' }
                $rr = Invoke-Exe -Exe $wlink.path -Arguments ($deviceArgs + @('reset', 'quit')) -TimeoutSec 60
                $resetNote = "wlink reset quit exit $($rr.code)"
                if ($rr.code -ne 0) { Set-Step 'serial' 'FAIL' ("wlink reset quit failed (exit $($rr.code)): " + (($rr.lines | Select-Object -Last 2) -join ' | ')) $false @{ enabled = $true; port = $port }; throw 'reset failed' }
                $resetViaSerial = $true
            } elseif ($resetMode -eq 'custom') {
                if (-not $resetCustom) { Set-Step 'serial' 'FAIL' 'reset.mode=custom but reset.custom_cmd is empty' $false @{ enabled = $true }; throw 'reset custom missing' }
                $rr = Invoke-CmdLine -cmdLine $resetCustom -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
                $resetNote = "custom reset exit $($rr.code)"
                if ($rr.code -ne 0) { Set-Step 'serial' 'FAIL' ("custom reset command failed (exit $($rr.code)): " + (($rr.lines | Select-Object -Last 2) -join ' | ')) $false @{ enabled = $true; port = $port }; throw 'reset failed' }
                $resetViaSerial = $true
            } else { $resetNote = 'reset.mode=none' }
            $env:WCH_LOOP_RUN_DIR = $runDir
            $env:WCH_LOOP_PROJECT_DIR = $projectDirFull
            $env:WCH_LOOP_WLINK = if ($wlink) { $wlink.path } else { '' }
            $argv = @($cv, '--port', $port, '--baud', "$baud", '--seconds', "$seconds", '--out-dir', $serialOut)
            if ($profile.serial.custom_args) { foreach ($a in @($profile.serial.custom_args)) { if ($null -ne $a -and "$a" -ne '') { $argv += "$a" } } }
            $sr = Invoke-Exe -Exe $python.path -Arguments $argv -TimeoutSec ([int]($seconds + 180))
            Write-Utf8Lines (Join-Path $runDir 'serial\verifier.log') (@(("verifier: " + $cv + " (custom)"), ("port: $port baud: $baud seconds: $seconds"), ("reset: " + $resetNote), ("exit: " + $sr.code), '') + $sr.lines)
            $vj = Read-JsonFile (Join-Path $serialOut 'verify.json')
            if (-not $vj -or -not $vj.verdict) {
                $tail2 = (($sr.lines | Select-Object -Last 3) -join ' | ')
                Set-Step 'serial' 'FAIL' ("custom verifier produced no valid verify.json in $serialOut (exit $($sr.code)): " + $tail2) $false @{ enabled = $true; port = $port; baud = $baud; verifier = 'custom'; log = 'serial\verifier.log' }
                throw 'custom verifier output invalid'
            }
            $vProblems = @()
            if ($vj.problems) { $vProblems = @($vj.problems) }
            $verdict = "$($vj.verdict)".ToUpperInvariant()
            $sData = @{ enabled = $true; verifier = 'custom'; verifier_script = $cv; port = $port; baud = $baud; seconds = $seconds; reset = $resetNote; report = 'serial\verify.json'; problems = $vProblems; evidence = $vj.evidence }
            if ($verdict -eq 'PASS' -and $sr.code -eq 0) {
                Set-Step 'serial' 'PASS' ("custom verifier PASS (exit 0) ; " + $port + "@" + $baud) $false $sData
            } elseif ($verdict -eq 'MANUAL' -and $sr.code -eq 0) {
                Set-Step 'serial' 'MANUAL' ("custom verifier requests manual confirmation: " + (($vProblems | Select-Object -First 2) -join ' | ')) $false $sData
            } else {
                foreach ($p in $vProblems) { [void]$problems.Add('serial: ' + $p) }
                $msg = if ($vProblems.Count -gt 0) { ($vProblems | Select-Object -First 3) -join ' | ' } else { (($sr.lines | Select-Object -Last 2) -join ' | ') }
                Set-Step 'serial' 'FAIL' ("custom verifier " + $verdict + " (exit " + $sr.code + "): " + $msg) $false $sData
                throw 'custom verifier failed'
            }
        } else {
            Set-Step 'serial' 'FAIL' ("unknown serial.verifier: " + $verifierKind + " (expected capture, builtin_serial, custom or none)") $false @{ enabled = $true }
            throw 'unknown verifier'
        }
    }
}
