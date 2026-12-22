# OpenOCD board config provides wch_loop_probe (live model, UID or -, capacity in bytes).
function Invoke-OpenOcd([string]$operation, [string]$expected = '') {
    $command = 'init; halt; set id [wch_loop_probe]; echo "WCH_LOOP_ID $id"; '
    if ($expected) { $command += 'if {$id ne {' + $expected + '}} {error {target changed}}; ' }
    if ($operation -match '^flash write_image ') {
        $command += 'if {[llength [info commands wch_loop_protection]]} {set state [wch_loop_protection]; if {$state ne {unknown} && $state ne {unprotected}} {error {protected target}}}; '
    }
    $command += $operation + '; echo WCH_LOOP_DONE; shutdown'
    $r = Invoke-Exe $openocd.path @('-f',$boardConfig,'-c',$command) 600 $projectDirFull
    $otherErrors = @($r.text -split "\r?\n" | Where-Object { $_ -match '^\s*Error\s*:' })
    if ($operation -match '^flash write_image ' -and $r.code -eq 0 -and $r.text -match '(?m)^WCH_LOOP_DONE\s*$' -and
        $otherErrors.Count -eq 1 -and $otherErrors[0] -match '^\s*Error\s*:\s*Unsupported register \(enum gdb_regno\)\(8\)\s*$') {
        $script:ocdWarning=$true
        Log "WARN: $($otherErrors[0]); pending independent readback"
        $otherErrors=@()
    }
    if ($r.code -ne 0 -or $r.text -notmatch '(?m)^WCH_LOOP_DONE\s*$' -or $otherErrors.Count -gt 0) {
        throw "OpenOCD operation failed: $($r.text)"
    }
    return $r
}

function Assert-WlinkSelection {
    $list = Get-WlinkProbeList $wlink.path
    if ($list.code) { throw 'wlink list failed' }
    if (!$list.probes.Count) { throw 'WCH-Link unavailable' }
    if (!$deviceArgs.Count -and $list.probes.Count -ne 1) { throw 'Multiple probes. Set wlink.device to VID:PID:SERIAL' }
}

function Get-TargetIdentity {
    if ($backend -eq 'openocd') {
        $r = Invoke-OpenOcd 'if {[llength [info commands wch_loop_protection]]} {echo "WCH_PROTECTION [wch_loop_protection]"}; resume'
        $protection = 'unknown'
        if ($r.text -match '(?m)^WCH_PROTECTION ([^\r\n]+)') {
            $protection=$Matches[1].Trim()
            if ($protection -notin 'unknown','unprotected','read_protected','write_protected','protected') { throw 'Invalid protection status' }
        }
        $pattern = '(?m)^WCH_LOOP_ID ([A-Za-z0-9_.-]+ ([A-Za-z0-9_-]+) ([0-9]+))[ \t]*$'
        if ($r.text -notmatch $pattern) { throw 'Expected wch_loop_probe result: MODEL UID_OR_DASH SIZE_BYTES' }
        $identity = $Matches[1]
        $model,$uid,$capacity = $identity.Split(' ')
        if ($uid -eq '-') { $uid = '' }
        if ([int64]$capacity -le 0) { throw 'Invalid OpenOCD capacity' }
        return @{protection=$protection;chip_line=$model; uid=$uid; capacity=[int64]$capacity; identity=$identity; log=$r.lines}
    }
    Assert-WlinkSelection
    $r = Invoke-Exe $wlink.path ($deviceArgs + @('status')) 60
    if ($r.code -ne 0 -or $r.text -notmatch '(?im)Attached chip:\s*([^\r\n]+)') { throw "Probe failed: $($r.text)" }
    $model = $Matches[1].Trim()
    if (($doFlash -or $preview) -and $model -match '^(CH[A-Za-z0-9]+X)\s+\[' -and $Matches[1] -ne $profile.chip.wlink_chip) {
        throw "Detected family conflicts with chip.wlink_chip: $model"
    }
    $uid = ''; $capacity = 0; $id = ''; $protected = ''
    if ($model -match 'ChipID:\s*(0x[0-9a-f]+)') { $id = $Matches[1] }
    if ($r.text -match 'FlashSize\((\d+)\s*KB\)') { $capacity = [int64]$Matches[1] * 1024 }
    if ($r.text -match 'UID\(([^)]+)\)') { $uid = $Matches[1].Trim() }
    if ($r.text -match 'Flash protected:\s*(\w+)') { $protected = $Matches[1] }
    return @{chip_line=$model; chip=$model; uid=$uid; chipid=$id; capacity=$capacity; flash_kb=$capacity/1024
        flash_protected=$protected; identity="$model $uid $capacity $protected"; log=$r.lines}
}

function Read-FlashChunk($address,$length,$file) {
    if ($backend -eq 'openocd') {
        $path = $file.Replace('\','/')
        if (($path -replace '\{[^{}]*\}', '') -match '[{}]') { throw 'Braces in OpenOCD paths are unsupported' }
        return Invoke-OpenOcd "dump_image {$path} $address $length" $probeInfo.identity
    }
    return Invoke-Exe $wlink.path ($deviceArgs + @('dump',$address,"$length",'-o',$file)) 180
}

function Get-ImageParts {
    $parts = @()
    $n = 0
    foreach ($image in $artifacts) {
        $n++
        if ((Get-Sha256 $image.file) -ne $image.sha256) { throw 'Artifact changed after build' }
        if ($image.file -match '\.(hex|elf)$') {
            if (!$python) { throw 'Python 3 required for ELF/HEX extraction' }
            $dest = New-Item -ItemType Directory -Path (Join-Path $runDir "flash\image$n") -ErrorAction Stop
            $r = Invoke-Exe $python.path @((Join-Path $skillRoot 'scripts\image_segments.py'),$image.file,$dest.FullName) 60
            if ($r.code) { throw $r.text }
            $decoded = $r.text | ConvertFrom-Json
            if ($null -ne $image.address) {
                if ((Convert-HexOrIntToInt64 $image.address) -ne (Convert-HexOrIntToInt64 @($decoded)[0].address)) {
                    throw 'Conflicting address: ELF/HEX addresses come from the image'
                }
                Log 'Ignoring redundant address matching the first ELF/HEX segment.'
            }
            foreach ($segment in $decoded) { $parts += $segment }
        } elseif ($image.file -match '\.bin$') { $parts += $image }
        else { throw 'Expected BIN, HEX or ELF' }
    }
    return $parts
}

function Get-WritePlan {
    foreach ($image in $artifacts) {
        if ((Get-Sha256 $image.file) -ne $image.sha256) { throw 'Artifact changed after build' }
    }
    $page = [int64]$profile.flash.erase_block_bytes
    $regions = @($profile.flash.preserve | Where-Object { $_ })
    if (($doFlash -or $preview) -and $regions.Count -and ($profile.flash.custom_cmd -or $backend -eq 'wlink')) {
        throw 'Cannot guarantee preserve ranges with wlink or opaque commands. Use sector-aware OpenOCD.'
    }
    if (($doFlash -or $preview) -and $profile.flash.custom_cmd -and ($deviceArgs.Count -or $parts.Count -ne 1 -or $artifacts[0].file -notmatch '\.bin$')) { throw 'Custom flash accepts one BIN' }
    if (($doFlash -or $preview) -and $backend -eq 'openocd' -and $erase -and $page -le 0) { throw 'Set flash.erase_block_bytes for OpenOCD erase' }
    $ranges = @()
    foreach ($part in $parts) {
        $addr = Convert-HexOrIntToInt64 $part.address
        $size = Get-FileSize $part.file
        $end = $addr + $size
        if ("$($part.address)" -eq '' -or $size -le 0 -or $addr -lt $flashBase -or $end -gt $flashLimit) { throw 'Image outside flash or missing address' }
        $lo = $addr; $hi = $end
        if ($backend -eq 'openocd' -and $erase -and ($doFlash -or $preview)) {
            $lo -= ($addr - $flashBase) % $page
            $hi += ($page - (($end - $flashBase) % $page)) % $page
            if ($hi -gt $flashLimit) { throw 'Sector exceeds flash' }
        }
        foreach ($other in $ranges) {
            if ($lo -lt $other.hi -and $hi -gt $other.lo) { throw 'Overlapping images or erase sectors' }
        }
        foreach ($region in $regions) {
            $start = Convert-HexOrIntToInt64 $region.address
            $stop = $start + [int64]$region.size
            if ($null -eq $region.address -or $start -lt $flashBase -or $stop -le $start -or $stop -gt $flashLimit) { throw 'Invalid preserve region' }
            if (($doFlash -or $preview) -and $lo -lt $stop -and $hi -gt $start) { throw 'Protected region intersects write/erase' }
        }
        $ranges += @{lo=$lo;hi=$hi;address=('0x{0:x8}' -f $addr);file=$part.file;bytes=$size;sha256=(Get-Sha256 $part.file)}
    }
    if (!$ranges.Count) { throw 'Empty image plan' }
    return $ranges
}

function Write-PlannedImages {
    $first = $true
    foreach ($part in $plan) {
        if (!$first -and $backend -eq 'wlink' -and $erase) { Log 'Next segment without chip erase' }
        if ((Get-Sha256 $part.file) -ne $part.sha256) { throw 'Artifact changed before write' }
        if ($backend -eq 'openocd') {
            $path = $part.file.Replace('\','/')
            if (($path -replace '\{[^{}]*\}', '') -match '[{}]') { throw 'Unsupported OpenOCD path' }
            $option = if ($erase) { 'erase' } else { '' }
            $r = Invoke-OpenOcd "flash write_image $option {$path} $($part.address) bin" $probeInfo.identity
        } else {
            $current = Get-TargetIdentity
            if ($current.identity -ne $probeInfo.identity) { throw 'Target changed before flash' }
            if ($profile.flash.custom_cmd) {
                $env:WCH_LOOP_BIN = $part.file
                $env:WCH_LOOP_ADDRESS = $part.address
                $r = Invoke-CmdLine $profile.flash.custom_cmd $projectDirFull @($gccDir,$makeDir)
            } else {
                $a = @('flash')
                if ($plan.Count -gt 1) { $a += '-R' }
                if ($erase -and $first) { $a += '-e' }
                $a += @('-a',$part.address,'--chip',$profile.chip.wlink_chip,$part.file)
                $r = Invoke-Exe $wlink.path ($deviceArgs + $a) 600
            }
        }
        $first = $false
        [IO.File]::AppendAllText((Join-Path $runDir 'flash\flash.log'), "$($part.address) $($r.text)" + [Environment]::NewLine, $script:Utf8NoBom)
        if ($r.code) { throw "Flash failed: $($r.text)" }
    }
}

function Get-PreserveHashes([string]$phase) {
    $hashes = @()
    foreach ($region in $profile.flash.preserve) {
        $addr = Convert-HexOrIntToInt64 $region.address
        $remaining = [int64]$region.size
        while ($remaining -gt 0) {
            $len = [Math]::Min([int64]$chunkBytes,$remaining)
            $file = Join-Path $runDir "flash\preserve_$phase.bin"
            try {
                $r = Read-FlashChunk ('0x{0:x8}' -f $addr) $len $file
                if ($r.code -or (Get-FileSize $file) -ne $len) { throw "Cannot read preserved bytes at $addr" }
                $hashes += Get-Sha256 $file
            } finally {
                if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
            }
            $addr += $len
            $remaining -= $len
        }
    }
    return $hashes
}
