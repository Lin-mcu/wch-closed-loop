# UART ISP. Keep boot entry independent of the application monitor.
. (Join-Path $PSScriptRoot 'isp_tool.ps1')

function Start-IspEntry {
    if ($ispPort -notmatch '^COM[1-9][0-9]*$') { throw 'Specify wchisp.port (COM number)' }
    Enter-LoopLock "serial:$ispPort"
    if ($ispMode -eq 'ready') { return }
    $seconds = if ($null -ne $profile.wchisp.timeout_s) { [int]$profile.wchisp.timeout_s } else { 30 }
    if ($seconds -lt 1 -or $seconds -gt 3600) { throw 'Expected wchisp.timeout_s 1..3600' }
    if (!$python) { throw 'UART ISP waiting needs Python and pyserial' }
    Log "Waiting on $ispPort for $seconds seconds. Power-cycle target now, keep USB UART connected."
    $r = Invoke-Exe $python.path @((Join-Path $PSScriptRoot '..\isp_wait.py'),$ispPort,"$seconds") ($seconds+10)
    if ($r.code -or $r.text.Trim() -notmatch '^[0-9a-f]{4}$') { throw "ISP handshake failed: $($r.text)" }
    return $r.text.Trim()
}

function Get-IspTarget {
    $r = Invoke-Exe $ispExe ($ispArgs + @('info')) 20
    if ($r.text -match 'access is denied|permission denied|os error 5\b|resource busy|port is busy|process cannot access the file|\u62d2\u7edd\u8bbf\u95ee|\u8bbf\u95ee\u88ab\u62d2\u7edd|\u62d2\u7edd\u5b58\u53d6|\u5b58\u53d6\u88ab\u62d2') {
        throw "Cannot open $ispPort. Close ISP Studio or serial monitors using this port and check permissions."
    }
    if ($r.code -or $r.text -notmatch 'Chip:\s+([A-Za-z0-9_-]+)\[0x([0-9a-f]{4})\]\s+\(Code Flash:\s*(\d+)KiB') {
        if ($r.text -match 'invalid serial header\s*\[\s*(?:0x)?([0-9a-f]{2})\s*,\s*(?:0x)?([0-9a-f]{2})\s*\]') {
            $a=[Convert]::ToInt32($Matches[1],16)
            $b=[Convert]::ToInt32($Matches[2],16)
            $hint='Unexpected UART data.'
            if ($a -ge 32 -and $a -le 126 -and $b -ge 32 -and $b -le 126) {
                $hint="Possible APP output '$([char]$a)$([char]$b)'."
            }
            throw "$hint Check $ispPort, BOOT/ISP settings and reset or power-cycle per board manual. $($r.text)"
        }
        throw "Cannot identify UART ISP target: $($r.text)"
    }
    $name=$Matches[1]; $id=$Matches[2]; $size=[int64]$Matches[3]*1024
    if ($ispId -and $ispId -ne $id) { throw 'ISP identity changed after handshake' }
    if (!$size -or $r.text -notmatch 'Chip UID:\s*([0-9a-f-]+)') { throw 'Missing ISP capacity or UID' }
    $uid=$Matches[1]
    if (($uid -replace '-','') -match '^(0+|f+|.{0,5})$') { throw 'Invalid ISP UID' }
    $protection = 'unknown'
    if ($r.text -match 'Code Flash protected:\s*(true|false)') {
        if ($Matches[1] -eq 'true') {
            $protection = 'protected'
        } else {
            $protection = 'unprotected'
            if ($r.text -match '(?m)^\s*WRP:\s*0x([0-9a-fA-F]{8})\s*$' -or
                $r.text -match 'WRP register:\s*([0-9a-fA-F]{8})') {
                if ($Matches[1] -notmatch '^[fF]{8}$') { $protection = 'write_protected' }
            }
        }
    }
    return @{chip_line=$name;chipid="0x$id";uid=$uid;capacity=$size;protection=$protection;
        identity="$name/$id/$uid/$size";log=$r.lines;port=$ispPort;entry=$ispMode}
}

function Assert-IspPlan {
    if ($plan.Count -ne 1 -or $plan[0].lo -ne $flashBase) { throw 'wchisp writes one image at Code Flash offset zero only' }
    if ($profile.flash.preserve -or $profile.flash.custom_cmd -or $profile.verify.custom_cmd) {
        throw 'wchisp cannot guarantee preserve ranges or custom commands'
    }
    if ($profile.verify.mode -and $profile.verify.mode -ne 'isp') { throw 'wchisp supports ISP verify only; omit verify.mode or select isp' }
    $padded = [Math]::Ceiling($plan[0].bytes / 1024.0) * 1024
    if ($flashBase + $padded -gt $flashLimit) { throw 'ISP padded image exceeds configured window' }
    if ($erase -and ($doFlash -or $preview)) {
        if ($configured -and $configured -lt $capacity) { throw 'Cannot guarantee partial erase with wchisp' }
        Log 'WARNING: wchisp erase may affect ALL Code Flash. Use only for whole application layouts.'
    }
}

function Invoke-IspImage([string]$operation) {
    $part=$plan[0]
    $target=Get-IspTarget
    if ($target.identity -ne $probeInfo.identity -or $target.protection -in 'protected','read_protected','write_protected') { throw 'ISP target changed or protected' }
    if ((Get-Sha256 $part.file) -ne $part.sha256) { throw 'ISP image changed' }
    $argv=$ispArgs + @($operation)
    if ($operation -eq 'flash') {
        if (!$erase) { $argv += '--no-erase' }
        if ($profile.reset.mode -eq 'none') { $argv += '--no-reset' }
    }
    $r=Invoke-Exe $ispExe ($argv + @($part.file)) 600
    Write-Utf8Lines (Join-Path $runDir "flash\$operation.log") $r.lines
    if ($operation -eq 'flash' -and $r.text -match 'Chip UID:\s*([0-9a-f-]+)' -and $Matches[1] -ne $probeInfo.uid) {
        throw 'UID in write log differs from probe. Inspect device before further use.'
    }
    if ($r.code -or $r.text -notmatch '\bVerify OK\b') { throw "ISP $operation failed or missing Verify OK; inspect flash\$operation.log" }
}
