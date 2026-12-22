# Internal stage, dot-sourced in closed_loop.ps1 run scope.
if ($doVerify -and !$preview) {
    $stage = 'verify'
    if ($isIsp) {
        if (!$doFlash) { Invoke-IspImage 'verify' }
        Set-Step 'verify' 'PASS' 'ISP protocol verification, no Flash dump' $false @{isp_verify=$true;sha256=$plan[0].sha256}
    } elseif ($profile.verify.custom_cmd) {
        $env:WCH_LOOP_BIN = $plan[0].file
        $vr = Invoke-CmdLine $profile.verify.custom_cmd $projectDirFull @($gccDir,$makeDir)
        Write-Utf8Lines (Join-Path $runDir 'flash\verify.log') $vr.lines
        if ($vr.code) { throw "Custom verify exit $($vr.code)" }
        Set-Step 'verify' 'PASS' 'Custom verification passed' $false @{custom=$true}
    } elseif ($profile.verify.mode -eq 'none' -and $Action -notin 'verify','restore') {
        Set-Step 'verify' 'SKIPPED' 'verify.mode=none'
    } else {
        $total = 0; $evidence = @()
        foreach ($part in $plan) {
            $addr = Convert-HexOrIntToInt64 $part.address
            $src = [IO.File]::ReadAllBytes($part.file)
            if ((Get-Sha256 $part.file) -ne $part.sha256) { throw 'Image changed before verification' }
            $file = Join-Path $runDir "flash\verify_$($part.address).bin"
            $stream = [IO.File]::Create($file)
            $diff = 0; $firstDiff = $null
            try {
                for ($off=0; $off -lt $src.Length; $off+=$len) {
                    $len = [Math]::Min($chunkBytes, ($src.Length-$off))
                    $temp = Join-Path $runDir "flash\chunk_$off.bin"
                    $dr = Read-FlashChunk ('0x{0:x8}' -f ($addr+$off)) $len $temp
                    if ($dr.code -or (Get-FileSize $temp) -ne $len) { throw "Readback failed: $($dr.text)" }
                    $dst = [IO.File]::ReadAllBytes($temp)
                    $stream.Write($dst,0,$len)
                    Remove-Item -LiteralPath $temp
                    for ($i=0; $i -lt $len; $i++) {
                        if ($src[$off+$i] -ne $dst[$i]) {
                            if (!$diff) { $firstDiff = '0x{0:x8} expected={1:x2} actual={2:x2}' -f ($addr+$off+$i),$src[$off+$i],$dst[$i] }
                            $diff++
                        }
                    }
                }
            } finally { $stream.Close() }
            $total += $src.Length
            $evidence += @{address=$part.address;bytes=$src.Length;sha256=(Get-Sha256 $file);diff_bytes=$diff;first=$firstDiff}
            Write-JsonFile (Join-Path $runDir 'flash\verify.log') $evidence
            if ($diff) { throw "Readback diffBytes=$diff first=$firstDiff" }
        }
        Set-Step 'verify' 'PASS' "Readback $total B diffBytes=0" $false @{bytes=$total;diff_bytes=0;segments=$evidence;dumped_sha256=($evidence.sha256 -join ', ')}
    }
}
