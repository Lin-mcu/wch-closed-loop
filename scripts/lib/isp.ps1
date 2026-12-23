# UART ISP. Keep boot entry independent of the application monitor.
. (Join-Path $PSScriptRoot 'isp_tool.ps1')

function Start-IspEntry {
    if ($ispPort -notmatch '^COM[1-9][0-9]*$') { throw 'Specify wchisp.port (COM number)' }
    Enter-LoopLock "serial:$ispPort"
    if ($ispMode -eq 'ready') { return }
    $seconds = if ($null -ne $profile.wchisp.timeout_s) { [int]$profile.wchisp.timeout_s } else { 30 }
    if ($seconds -lt 1 -or $seconds -gt 3600) { throw 'Expected wchisp.timeout_s 1..3600' }
    if (!$python) { throw 'UART ISP waiting needs Python and pyserial' }
    $modes = @($ispMode)
    if ($ispMode -eq 'auto') {
        $modes = @('power_on','manual')
        if ($profile.wchisp.no_key -eq $false -or $lastEntry -eq 'manual') { $modes = @('manual') }
    }
    foreach ($mode in $modes) {
        $steps.isp_entry.data.attempts += $mode
        $signal = Join-Path $runDir "flash\$mode.ready"
        $instruction = if ($mode -eq 'manual') { 'Use BOOT/ISP per board manual and power-cycle now.' }
                       else { 'Power-cycle now without pressing BOOT. Keep USB UART connected.' }
        $r = Invoke-Exe $python.path @((Join-Path $PSScriptRoot '..\isp_wait.py'),$ispPort,"$seconds",$signal) ($seconds+10) $projectDirFull $signal "Waiting on $ispPort for $seconds seconds. $instruction" -PromptMeta @{mode=$mode;timeout_s=$seconds;attempt=$steps.isp_entry.data.attempts.Count}
        Publish-IspStatus 'checking'
        if (!$r.code -and $r.text.Trim() -match '^[0-9a-f]{4}$') {
            $steps.isp_entry.data.handshake = $true
            $steps.isp_entry.data.prompt_mode = $mode
            return $r.text.Trim()
        }
        if ($r.code -eq 2 -and $mode -ne $modes[-1] -and $r.text -match 'No ISP handshake|Possible APP output') {
            Log "No handshake. Check UART wiring and settings. Retrying with manual BOOT. $($r.text)"
            continue
        }
        throw "ISP handshake failed: $($r.text)"
    }
}

function Add-IspFlag($flags, $key, $value) {
    if ($flags[$key] -eq 'unknown') { $flags[$key]=$value }
    elseif ($flags[$key] -ne $value) { $flags[$key]='conflict' }
}

function Get-IspFlags([string]$text) {
    $flags = @{read_protection='unknown';write_protection='unknown';debug_access='unknown';no_key_download='unknown';code_protection='unknown';isp_access='identified';raw=@{}}
    $keys = @{'read protection'='read_protection';'write protection'='write_protection';'debug access'='debug_access';
        'code flash protected'='code_protection';CFG_ROM_READ='read_protection';CFG_DEBUG_EN='debug_access';NO_KEY_SERIAL_DOWNLOAD='no_key_download'}
    # Compact pairs and nightly bitfields can coexist. Never resolve disagreement by order.
    $pattern = '(?i)\b(CFG_[A-Z0-9_]+|NO_KEY_SERIAL_DOWNLOAD|DOWNLOAD_CFG|WPROTECT|USER_CFG|read protection|write protection|debug access|code flash protected)[ \t]*(?:[:=][ \t]*|[ \t]+)(0x[0-9a-f]+|\d+|true|false|enabled|disabled)\b'
    foreach ($m in [regex]::Matches($text,$pattern)) {
        $name = $m.Groups[1].Value.ToUpperInvariant()
        $v = $m.Groups[2].Value
        if ($name -notmatch ' ') { $flags.raw[$name]=$v }
        if (!$keys.ContainsKey($name)) { continue }
        if ($v -match '^(1|true|enabled|0x0*1)$') { $on=$true }
        elseif ($v -match '^(0|false|disabled|0x0+)$') { $on=$false }
        else { continue }
        if ($name -eq 'CFG_ROM_READ') { $on = !$on }
        $state = if ($on) { 'enabled' } else { 'disabled' }
        Add-IspFlag $flags $keys[$name] $state
    }
    foreach ($m in [regex]::Matches($text,'(?i)\bWRP(?: register)?:\s*(?:0x)?([0-9a-f]{8})\b')) {
        $bits=$m.Groups[1].Value
        if ($flags.raw.WRP -and $flags.raw.WRP -ne $bits) { $flags.write_protection='conflict' }
        $flags.raw.WRP=$bits
        if ($bits -notmatch '^f{8}$') { Add-IspFlag $flags 'write_protection' 'enabled' }
    }
    return $flags
}

function Get-IspTarget([switch]$AfterHandshake) {
    $r = Invoke-Exe $ispExe ($ispArgs + @('info')) 20
    if ($AfterHandshake -and $r.code -and ($r.code -eq 124 -or $r.text -match 'operation timed out|os error 121\b') -and
        $r.text -notmatch 'Chip:|Chip UID:|invalid serial header|denied|busy|os error 5\b') {
        Write-Utf8Lines (Join-Path $runDir 'flash\info-1.log') $r.lines
        Log 'Initial ISP info timed out after handshake. Retrying info once.'
        Start-Sleep -Milliseconds 250
        $r = Invoke-Exe $ispExe ($ispArgs + @('info')) 20
        Write-Utf8Lines (Join-Path $runDir 'flash\info-2.log') $r.lines
        $steps.isp_entry.data.info_retried = $true
    }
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
    $flags = Get-IspFlags $r.text
    $protection = switch ($flags.code_protection) {
        'enabled' { 'protected' }
        'disabled' { 'unprotected' }
        default { 'unknown' }
    }
    if ($flags.write_protection -eq 'enabled' -and $protection -ne 'protected') { $protection='write_protected' }
    if ($flags.read_protection -eq 'enabled' -and $protection -in 'unknown','unprotected') { $protection='read_protected' }
    if ('conflict' -in @($flags.read_protection,$flags.write_protection,$flags.code_protection)) { $protection='conflict' }
    if ($flags.code_protection -in 'enabled','disabled' -and $flags.read_protection -in 'enabled','disabled' -and
        (($flags.code_protection -eq 'enabled') -xor ($flags.read_protection -eq 'enabled'))) { $protection='conflict' }
    $bootVersion = if ($r.text -match 'BTVER[^:]*:\s*([\d.]+)') { $Matches[1] }
    return @{bootloader=$bootVersion;flags=$flags;chip_line=$name;chipid="0x$id";uid=$uid;capacity=$size;protection=$protection;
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
    $steps.isp_entry.data.layout = @{base=$flashBaseHex;image_bytes=$plan[0].bytes;padded_bytes=$padded;erase_requested=[bool]($erase -and ($doFlash -or $preview));erase_range='unknown'}
    Log "ISP image at $flashBaseHex, $($plan[0].bytes) bytes, padded plan $padded bytes. Padding does not bound erase."
    if ($erase -and ($doFlash -or $preview)) {
        if ($configured -and $configured -lt $capacity) { throw 'Cannot guarantee partial erase with wchisp' }
        Log 'WARNING: wchisp erase may affect ALL Code Flash. Use only for whole application layouts.'
    }
}

function Invoke-IspImage([string]$operation) {
    $part=$plan[0]
    $target=Get-IspTarget
    if ($target.identity -ne $probeInfo.identity -or $target.protection -in 'protected','read_protected','write_protected','conflict') { throw 'ISP target changed or protected' }
    if ((Get-Sha256 $part.file) -ne $part.sha256) { throw 'ISP image changed' }
    $argv=$ispArgs + @($operation)
    if ($operation -eq 'flash') {
        if (!$erase) { $argv += '--no-erase' }
        if ($profile.reset.mode -eq 'none') { $argv += '--no-reset' }
    }
    $r=Invoke-Exe $ispExe ($argv + @($part.file)) 600
    Write-Utf8Lines (Join-Path $runDir "flash\$operation.log") $r.lines
    if ($operation -eq 'flash') {
        $layout = $steps.isp_entry.data.layout
        if ($r.text -match 'min number of erased sectors to (\d+)') { $layout.minimum_sectors=[int]$Matches[1] }
        if ($r.text -match 'Erased\s+(\d+)\s+code flash sectors') {
            $layout.erased_sectors=[int]$Matches[1]
            Log "ISP erased $($layout.erased_sectors) sectors. Confirm actual range against board layout."
        }
    }
    if ($operation -eq 'flash' -and $r.text -match 'Chip UID:\s*([0-9a-f-]+)' -and $Matches[1] -ne $probeInfo.uid) {
        throw 'UID in write log differs from probe. Inspect device before further use.'
    }
    if ($r.code -or $r.text -notmatch '\bVerify OK\b') { throw "ISP $operation failed or missing Verify OK; inspect flash\$operation.log" }
}
