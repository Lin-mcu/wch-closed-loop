# Local-only settings cannot override firmware, board layout or execution commands.
function Import-LocalSettings {
    $file = Join-Path $projectDirFull 'wch-loop.local.json'
    if (!(Test-Path -LiteralPath $file)) { return }
    $localSettings = Read-JsonFile $file
    $allowed = @{serial=@('port');wlink=@('device');openocd=@('path');wchisp=@('port','path');monitor=@('host','port','bind')}
    foreach ($section in $localSettings.PSObject.Properties) {
        $key = $section.Name
        if (!$allowed.ContainsKey($key)) { throw "Unsupported local section $key" }
        if (!$profile.$key) { continue }
        foreach ($field in $section.Value.PSObject.Properties) {
            if ($field.Name -notin $allowed[$key]) { throw "Unsupported local field $key.$($field.Name)" }
            $profile.$key | Add-Member NoteProperty $field.Name $field.Value -Force
        }
    }
}

function Enter-LoopLock([string]$resource) {
    $algo = [Security.Cryptography.SHA256]::Create()
    try { $name = [BitConverter]::ToString($algo.ComputeHash([Text.Encoding]::UTF8.GetBytes($resource.ToUpperInvariant()))) }
    finally { $algo.Dispose() }
    $lock = [Threading.Mutex]::new($false,"Local\WchLoop-$name")
    try { $acquired = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired=$true }
    if (!$acquired) { $lock.Dispose(); throw "Resource busy: $resource" }
    [void]$locks.Add($lock)
}

function Invoke-Monitor {
    $cfg = $profile.monitor
    if ($channel -eq 'command') {
        if (!$cfg.cmd) { throw 'Set monitor.cmd' }
        $timeoutSec = 30
        if ($null -ne $cfg.timeout_s -and "$($cfg.timeout_s)" -ne '') { $timeoutSec = [int]$cfg.timeout_s }
        if ($timeoutSec -le 0) { throw 'monitor.timeout_s must be positive' }
        $result = Invoke-CmdLine $cfg.cmd $projectDirFull @() $timeoutSec
        if (!$result.text.Trim() -and !$result.code) { throw 'Log command produced no output' }
        $assertion = [bool]$cfg.expect_regex
        if ($assertion -and $result.text -notmatch $cfg.expect_regex) { $result.code=1 }
        Write-Utf8Lines (Join-Path $runDir 'monitor.log') $result.lines
    } else {
        if (!$python) { throw 'Python 3 required for TCP/UDP monitoring' }
        $configFile = Join-Path $runDir 'monitor.json'
        Write-JsonFile $configFile $cfg
        $result = Invoke-Exe $python.path @((Join-Path $skillRoot 'scripts\network_capture.py'),$configFile) ([int]$cfg.seconds+30) $projectDirFull
        $assertion = [bool]$cfg.expect_regex
        $monitorLog = Join-Path $runDir 'monitor.log'
        if (Test-Path -LiteralPath $monitorLog) {
            if ($result.lines.Count -gt 0) { Write-Utf8Lines (Join-Path $runDir 'monitor.stdout.log') $result.lines }
        } else {
            Write-Utf8Lines $monitorLog $result.lines
        }
    }
    if ($result.code) { throw "$channel monitor failed: $($result.text)" }
    Set-Step 'monitor' 'PASS' "$channelLabel capture" $false @{asserted=$assertion;pattern=$cfg.expect_regex;log='monitor.log';bin='monitor.bin'}
}

function Get-RestoreParts {
    # Cut around preserved ranges. The normal sector check rejects any shared block.
    $cursor = $flashBase
    $data = [IO.File]::ReadAllBytes($saved.file)
    if ((Get-Sha256 $saved.file) -ne $saved.sha256) { throw 'Backup changed' }
    $regions = @($profile.flash.preserve | Sort-Object { Convert-HexOrIntToInt64 $_.address })
    foreach ($region in ($regions + @(@{address=$flashLimit;size=0}))) {
        $start = Convert-HexOrIntToInt64 $region.address
        if ($start -lt $cursor -or $start -gt $flashLimit -or [int64]$region.size -lt 0) { throw 'Invalid restore ranges' }
        if ($start -gt $cursor) {
            $file=Join-Path (Split-Path -Parent $saved.file) "restore_$($runId)_$cursor.bin"
            [void]$restoreTemps.Add($file)
            [IO.File]::WriteAllBytes($file,$data[($cursor-$flashBase)..($start-$flashBase-1)])
            @{file=$file;address=$cursor;sha256=(Get-Sha256 $file)}
        }
        $cursor=$start+[int64]$region.size
    }
}
