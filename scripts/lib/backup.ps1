# Internal stage, dot-sourced in closed_loop.ps1 run scope.
$stage = 'backup'
if ($doBackup -and $backupMode -eq 'off') {
    Set-Step 'backup' 'SKIPPED' 'explicit backup.mode=off'
} elseif ($doBackup) {
    $uidRaw = "$($probeInfo.uid)"
    $validUid = $uidRaw -match '^[0-9a-fA-F_-]+$' -and ($uidRaw -replace '[-_]','') -notmatch '^(0+|f+|.{0,5})$'
    $uidSafe = if ($validUid) { $uidRaw } else { "unknown_${stamp}_$runId" }
    $backupRoot = Get-BackupRoot
    $uidDir = Get-ProjectOutput $backupRoot $uidSafe
    if (-not (Test-Path -LiteralPath $uidDir)) { New-Item -ItemType Directory -Force -Path $uidDir | Out-Null }
    $manifestPath = Join-Path $uidDir 'manifest.json'
    $backupSize = $capacity
    if (!$Full -and $Action -eq 'backup' -and $profile.backup.range) {
        $rangeStart = Convert-HexOrIntToInt64 $profile.backup.range.address
        $backupSize = [int64]$profile.backup.range.size
        if ($null -eq $profile.backup.range.address -or $rangeStart -lt $flashBase -or $backupSize -le 0 -or ($rangeStart+$backupSize) -gt ($flashBase+$capacity)) { throw 'Invalid standalone backup range' }
        $flashBase = $rangeStart
        $flashBaseHex = '0x{0:x8}' -f $flashBase
        $manifestPath = Join-Path $uidDir 'ranges.json'
        $partialBackup = $true
    }
    if ($profile.backup.size_bytes -and [int64]$profile.backup.size_bytes -ne $capacity) { throw 'Full backup size differs from capacity' }
    $existing = $null
    $entries = @()
    if (Test-Path -LiteralPath $manifestPath) {
        try {
            $mf = Read-JsonFile $manifestPath
            if ($mf -and $mf.entries) { $entries = @($mf.entries) }
            foreach ($e in $entries) {
                if ($e.file -notmatch '^[\w.-]+\.bin$') { continue }
                $ebase = 0
                try { $ebase = Convert-HexOrIntToInt64 $e.base } catch { continue }
                $savedModel = $e.chip
                if ($isIsp -and $e.backend -eq 'wlink') {
                    $savedModel = $savedModel -replace '\s+\(ChipID:\s*0x[0-9a-f]+\)$',''
                }
                if (!$validUid -or $backupMode -eq 'always' -or $e.uid -ne $uidRaw -or $savedModel -ne $model -or !$e.base) { continue }
                if ($ebase -ne $flashBase) { continue }
                if ([int64]$e.size -ne $backupSize) { continue }
                $fp = Join-Path $uidDir "$($e.file)"
                if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { continue }
                $actualSha = Get-Sha256 $fp
                if ((Get-FileSize $fp) -eq $backupSize -and $actualSha -eq "$($e.sha256)") { $existing = $e; break }
            }
        } catch { Log ("WARN: existing manifest is unreadable and will be rebuilt: " + $_.Exception.Message) }
    }
    if ($existing) { $fp = Join-Path $uidDir "$($existing.file)" }
    elseif (!$profile.backup.dir -and !$partialBackup -and $validUid -and $backupMode -ne 'always') {
        # Read legacy manifests only. All new backups stay with this project.
        $existing = Get-BackupEntries (Join-Path $dataRoot 'backups') | Where-Object {
            $oldModel = $_.chip
            if ($isIsp -and $_.backend -eq 'wlink') { $oldModel = $oldModel -replace '\s+\(ChipID:\s*0x[0-9a-f]+\)$','' }
            $_.valid -and $_.uid -eq $uidRaw -and $oldModel -eq $model -and $_.size -eq $backupSize -and
                $_.base -and (Convert-HexOrIntToInt64 $_.base) -eq $flashBase
        } | Select-Object -First 1
        if ($existing) {
            $fp = $existing.file
            $manifestPath = Join-Path (Split-Path -Parent $fp) 'manifest.json'
        }
    }
    if ($existing) {
        $restoreCmd = if ($backend -ne 'wlink' -or !$profile.chip.wlink_chip -or $deviceArgs.Count -or $partialBackup) { 'Restore manually after checking board identity and range' } else { "& '$($wlink.path)' flash -e -a $flashBaseHex --chip $($profile.chip.wlink_chip) '$fp'" }
        $backupInfo = @{ source = 'existing'; file = $fp; size = $backupSize; sha256 = "$($existing.sha256)"; uid = $uidRaw; manifest = $manifestPath; restore_cmd = $restoreCmd; base = $flashBaseHex }
        Set-Step 'backup' 'PASS' ("existing backup verified: " + $fp + " (UID " + $uidRaw + ", " + $backupSize + " B, sha256 ok)") $false $backupInfo
    } else {
        if ($isIsp) { throw 'No verified full backup for this UID, chip and range. Back up with a readback-capable probe first.' }
        if ($backupMode -eq 'manual') { throw 'Manual backup required. Run backup first.' }
        $fileName = $stamp + '_' + $runId + '_' + $backupSize + '_' + $flashBaseHex + '.bin'
        $finalPath = Join-Path $uidDir $fileName
        $backupLog = New-Object System.Collections.ArrayList
        [void]$backupLog.Add("backup: $finalPath")
        [void]$backupLog.Add("base: $flashBaseHex  size: $backupSize  chunk: $chunkBytes  uid: $uidRaw  chip: $($probeInfo.chip_line)")
        $fs = [IO.File]::Open($finalPath, [IO.FileMode]::Create, [IO.FileAccess]::Write)
        try {
            $off = [int64]0
            while ($off -lt $backupSize) {
                $len = [int64][Math]::Min([int64]$chunkBytes, ($backupSize - $off))
                $addr = $flashBase + $off
                $addrHex = ('0x{0:x8}' -f $addr)
                $chunkFile = Join-Path $runDir ("flash\backup_chunk_{0}.bin" -f $off)
                if (Test-Path -LiteralPath $chunkFile) { Remove-Item -LiteralPath $chunkFile -Force }
                $dr = Read-FlashChunk $addrHex $len $chunkFile
                [void]$backupLog.Add("dump $addrHex $len -> exit $($dr.code) : " + (($dr.lines | Select-Object -Last 1)))
                $got = Get-FileSize $chunkFile
                if ($dr.code -ne 0 -or $got -ne $len) {
                    throw ("backup dump failed at $addrHex (wanted $len B, got $got B, exit $($dr.code)): " + (($dr.lines | Select-Object -Last 2) -join ' | '))
                }
                $bytes = [IO.File]::ReadAllBytes($chunkFile)
                $fs.Write($bytes, 0, $bytes.Length)
                Remove-Item -LiteralPath $chunkFile -Force -ErrorAction SilentlyContinue
                $off += $len
            }
        } catch {
            $fs.Close()
            try { Remove-Item -LiteralPath $finalPath -Force -ErrorAction SilentlyContinue } catch { }
            Write-Utf8Lines (Join-Path $runDir 'flash\backup.log') @($backupLog)
            Set-Step 'backup' 'FAIL' ("backup failed; refusing to flash: " + $_.Exception.Message) $false @{ enabled = $true; log = 'flash\backup.log' }
            throw 'backup failed'
        }
        $fs.Close()
        $bSha = Get-Sha256 $finalPath
        $bSize = Get-FileSize $finalPath
        if ($bSize -ne $backupSize -or !$bSha) { throw 'Incomplete backup' }
        $restoreCmd = if ($backend -eq 'openocd' -or !$profile.chip.wlink_chip -or $deviceArgs.Count -or $partialBackup) { 'Restore manually after checking board identity and range' } else { "& '$($wlink.path)' flash -e -a $flashBaseHex --chip $($profile.chip.wlink_chip) '$finalPath'" }
        $entry = [ordered]@{
            file = $fileName; base = $flashBaseHex; size = $bSize; chunk_bytes = $chunkBytes; sha256 = $bSha
            backend=$backend; uid = $uidRaw; chip = $probeInfo.chip_line; chipid = $probeInfo.chipid
            created_local = (Get-IsoLocal); created_utc = (Get-UtcStamp)
            wlink_version = $(if ($backend -eq 'wlink' -and $wlink) { $wlink.version } else { $null })
            openocd_version = $(if ($backend -eq 'openocd' -and $openocd) { $openocd.version } else { $null })
            restore_cmd = $restoreCmd
        }
        $allEntries = @()
        foreach ($e in $entries) { if ($null -ne $e) { $allEntries += $e } }
        $allEntries += $entry
        Write-JsonFile $manifestPath ([ordered]@{ schema_version = 1; updated_local = (Get-IsoLocal); entries = $allEntries })
        [void]$backupLog.Add('sha256: ' + $bSha)
        [void]$backupLog.Add('manifest: ' + $manifestPath)
        [void]$backupLog.Add('restore_cmd: ' + $restoreCmd)
        Write-Utf8Lines (Join-Path $runDir 'flash\backup.log') @($backupLog)
        $backupInfo = @{ source = 'created'; file = $finalPath; size = $bSize; sha256 = $bSha; uid = $uidRaw; manifest = $manifestPath; restore_cmd = $restoreCmd; base = $flashBaseHex; log = 'flash\backup.log' }
        Set-Step 'backup' 'PASS' ("created backup " + $finalPath + " (" + $bSize + " B, sha256 " + $bSha.Substring(0, 16) + "..., UID " + $uidRaw + ", manifest saved)") $false $backupInfo
    }
}
