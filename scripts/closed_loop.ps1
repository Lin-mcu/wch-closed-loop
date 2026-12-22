#requires -Version 5.1
# Project runner. See references/profiles.md for action and backend contracts.
param(
    [ValidateSet('plan','backups','restore','run','inspect','build','check','probe','backup','flash','verify','reset','serial','test')]
    [string]$Action = 'run',
    [switch]$Hardware,
    [switch]$Full,
    [string]$BackupId,
    [string]$BuildCommand,
    [string]$Image,
    [string]$ProfilePath = '',
    [string]$ProjectDir = '',
    [string]$ReportsDir = '',
    [string]$SerialPort = '',
    [switch]$SkipFlash,
    [switch]$SkipSerial,
    [switch]$SkipStatic
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
. (Join-Path $PSScriptRoot 'lib\project.ps1')
. (Join-Path $PSScriptRoot 'lib\programmer.ps1')
$ErrorActionPreference = 'Stop'
Initialize-Utf8Console

$skillRoot = Get-SkillRoot
$skillVersion = Get-SkillVersion
$dataRoot = Get-DataRoot

function Stop-Usage([string]$msg, [int]$code = 2) {
    Write-Host ("ERROR: " + $msg)
    exit $code
}

function Convert-HexOrIntToInt64($value) {
    if ($null -eq $value) { return 0 }
    $s = "$value".Trim()
    if ($s -notmatch '^(0x[0-9a-f]+|[0-9]+)$') { throw "Invalid address $value" }
    if ($s -match '^0[xX]') { return [Convert]::ToInt64($s.Substring(2), 16) }
    return [Convert]::ToInt64($s)
}

function Find-ProfileFile {
    $searchDirs = New-Object System.Collections.ArrayList
    if ($ProfilePath) {
        if (Test-Path -LiteralPath $ProfilePath -PathType Leaf) { return (Resolve-Path -LiteralPath $ProfilePath).Path }
        return $null
    }
    if ($ProjectDir) { [void]$searchDirs.Add($ProjectDir) } else { [void]$searchDirs.Add((Get-Location).Path) }
    foreach ($d in $searchDirs) {
        foreach ($rel in @('wch-loop.profile.json', 'profile.json', 'docs\wch-loop\wch-loop.profile.json', 'docs\wch-loop\profile.json')) {
            $p = Join-Path $d $rel
            if (Test-Path -LiteralPath $p -PathType Leaf) { return (Resolve-Path -LiteralPath $p).Path }
        }
    }
    return $null
}

# ------------------------------------------------------------------ locate profile and basic validation
$profileFile = Find-ProfileFile
if ($ProfilePath -and !$profileFile) { Stop-Usage "Missing profile $ProfilePath" }
$profileDir = if ($profileFile) { Split-Path -Parent $profileFile } else { (Get-Location).Path }
try {
    $profile = if ($profileFile) { Read-JsonFile $profileFile } else { [pscustomobject]@{} }
    if ($profile -isnot [pscustomobject]) { Stop-Usage 'Expected a profile object' }
    foreach ($field in 'vendor','schema_version','name','build') {
        if (!$profile.PSObject.Properties[$field]) {
            $default = switch ($field) { vendor {'wch'} schema_version {1} name {'project'} build {[pscustomobject]@{}} }
            $profile | Add-Member NoteProperty $field $default
        }
    }
} catch { Stop-Usage $_.Exception.Message }
if ($profile.vendor -ne 'wch' -or $profile.schema_version -ne 1) { Stop-Usage 'Expected WCH profile schema 1' }
if ($ProjectDir) {
    if (-not (Test-Path -LiteralPath $ProjectDir -PathType Container)) { Stop-Usage ("project dir not found: " + $ProjectDir) }
    $projectDirFull = (Resolve-Path -LiteralPath $ProjectDir).Path
} elseif ($profile.project -and $profile.project.dir) {
    $cand = "$($profile.project.dir)"
    if (-not [IO.Path]::IsPathRooted($cand)) { $cand = Join-Path $profileDir $cand }
    if (-not (Test-Path -LiteralPath $cand -PathType Container)) { Stop-Usage ("profile.project.dir not found: " + $cand) }
    $projectDirFull = (Resolve-Path -LiteralPath $cand).Path
} else {
    $projectDirFull = $profileDir
}

if ($Action -eq 'inspect') { Get-ProjectHints $projectDirFull | ConvertTo-Json -Depth 6; exit 0 }
if ($Action -ne 'run' -and ($SkipFlash -or $SkipStatic -or $SkipSerial)) { Stop-Usage 'Skip switches apply to run only' }
$preview = $Action -eq 'plan'
$restore = $Action -eq 'restore'
if ($Hardware -and !$preview) { Stop-Usage '-Hardware applies to plan only' }
if ($Full -and $Action -ne 'backup') { Stop-Usage '-Full applies to backup only' }
if ($restore -and (!$BackupId -or $profile.flash.custom_cmd -or $profile.verify.custom_cmd -or $Image)) { Stop-Usage 'restore requires -BackupId and native flash/verify' }
if ($Action -eq 'backups' -or $restore) {
    $catalog = @(Get-BackupCatalog)
    if (!$restore) { ConvertTo-Json -InputObject $catalog -Depth 5; exit 0 }
    $selected = @($catalog | Where-Object { $_.id -eq $BackupId -and $_.valid })
    if ($selected.Count -ne 1) { Stop-Usage 'Expected one intact full backup' }
    $saved = $selected[0]
}
$doBuild = $Action -in 'run','build'
$doFlash = $restore -or $Action -eq 'flash' -or ($Action -eq 'run' -and !$SkipFlash)
$doVerify = $preview -or $doFlash -or $Action -eq 'verify'
$doBackup = $doFlash -or $Action -eq 'backup'
$doProbe = $doBackup -or ($doVerify -and (!$preview -or $Hardware)) -or $Action -in 'probe','reset'
$SkipStatic = $SkipStatic -or $Action -notin 'run','check'
$SkipSerial = $SkipSerial -or $Action -notin 'run','serial'
if ($SerialPort -and !$profile.serial) { $profile | Add-Member NoteProperty serial ([pscustomobject]@{port=$SerialPort}) -Force }
$doSerial = !$SkipSerial -and $profile.serial -and "$($profile.serial.enabled)" -ne 'false'
$backend = if ($profile.flash.tool) { $profile.flash.tool } else { 'wlink' }
if ($doProbe -and $backend -notin 'wlink','openocd') { Stop-Usage 'Expected flash.tool wlink or openocd' }
if ($BuildCommand) { $profile.build | Add-Member NoteProperty cmd $BuildCommand -Force }
if ($Image) {
    if ($profile.flash.images) { Stop-Usage 'Cannot override multiple images with -Image' }
    $profile.build | Add-Member NoteProperty bin $Image -Force
}
if ($doBuild -and !$profile.build.cmd) {
    $hints = Get-ProjectHints $projectDirFull
    if ($hints.commands.Count -ne 1) { Stop-Usage 'Use inspect then specify -BuildCommand for ambiguous or missing build' }
    $profile.build | Add-Member NoteProperty cmd $hints.commands[0] -Force
}
if ($profile.chip.model -and !$profile.chip.probe_match) {
    $profile.chip | Add-Member NoteProperty probe_match ('(?<![A-Za-z0-9])' + [regex]::Escape($profile.chip.model) + '(?![A-Za-z0-9])') -Force
}
if ($doFlash -and (!$profile.chip.probe_match -or ($backend -eq 'wlink' -and !$profile.chip.wlink_chip))) {
    if ($Action -in 'flash','restore') { Stop-Usage 'Set chip.probe_match and (wlink only) chip.wlink_chip before writing' }
    $missingTarget = $true
    $doFlash=$doVerify=$doBackup=$doProbe=$false
}
if ($backend -eq 'openocd' -and $doProbe) {
    if (!$profile.openocd.config) {
        $candidate = @(Get-ChildItem -LiteralPath $projectDirFull -File -Filter '*.cfg' | Where-Object {
            Select-String -LiteralPath $_.FullName -Pattern 'proc\s+wch_loop_probe|source.*wch_probe\.tcl' -Quiet
        })
        if ($candidate.Count -eq 1) {
            if (!$profile.openocd) { $profile | Add-Member NoteProperty openocd ([pscustomobject]@{}) -Force }
            $profile.openocd | Add-Member NoteProperty config $candidate[0].FullName -Force
        }
    }
    if (!$profile.openocd.config -or $profile.flash.custom_cmd) { Stop-Usage 'OpenOCD needs openocd.config and native flash commands' }
    $boardConfig = Resolve-ProjectFile $profile.openocd.config
}
$chunkBytes = if ($null -ne $profile.backup.chunk_bytes) { [int]$profile.backup.chunk_bytes } else { 32768 }
if (($doVerify -or $doBackup) -and $chunkBytes -le 0) { Stop-Usage 'chunk_bytes must be positive' }
$erase = "$($profile.flash.erase)" -ne 'false'
$backupMode = if ($profile.backup.mode) { $profile.backup.mode } else { 'first' }
if ($doBackup -and $backupMode -notin 'first','always','off','manual') { Stop-Usage 'Unknown backup mode' }
if ($restore) { $erase = $true }
if ($Action -eq 'backup' -or $restore) { $backupMode = 'always' }

# outputs
if ($ReportsDir) {
    if (-not [IO.Path]::IsPathRooted($ReportsDir)) { $ReportsDir = Join-Path (Get-Location).Path $ReportsDir }
    $reportsRoot = $ReportsDir
} elseif ($profile.output -and $profile.output.reports_dir) {
    $cand = "$($profile.output.reports_dir)"
    if (-not [IO.Path]::IsPathRooted($cand)) { $cand = Join-Path $projectDirFull $cand }
    $reportsRoot = $cand
} else {
    $reportsRoot = Join-Path $projectDirFull 'reports'
}
$stamp = Get-LocalStamp
$runId = -join (1..6 | ForEach-Object { '{0:x}' -f (Get-Random -Minimum 0 -Maximum 16) })
$runDir = Join-Path $reportsRoot ("runs\" + $stamp + "_" + $runId)
foreach ($sub in @('', 'build', 'flash', 'serial', 'static')) {
    $d = if ($sub) { Join-Path $runDir $sub } else { $runDir }
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}
$script:RunLogPath = Join-Path $runDir 'run.log'
Write-Utf8Text $script:RunLogPath ''

# ------------------------------------------------------------------ run state and helpers
$steps = [ordered]@{}
$problems = New-Object System.Collections.ArrayList
$fatalError = $null
$startedLocal = Get-IsoLocal
$startedUtc = Get-UtcStamp
$sw = [System.Diagnostics.Stopwatch]::StartNew()

function Log([string]$text) {
    Write-Host $text
    if ($script:RunLogPath) { [IO.File]::AppendAllText($script:RunLogPath, $text + "`r`n", $script:Utf8NoBom) }
}

function Set-Step([string]$name, [string]$status, [string]$detail, [bool]$degraded = $false, $data = $null) {
    $s = @{ status = $status; degraded = $degraded; detail = $detail }
    if ($null -ne $data) { $s['data'] = $data }
    $steps[$name] = $s
    $tag = $status
    if ($degraded) { $tag = $status + ' (degraded)' }
    Log ("[" + $name + "] " + $tag + "  " + $detail)
    if ($status -eq 'FAIL') { [void]$problems.Add($name + ': ' + $detail) }
}

function Invoke-CmdLine([string]$cmdLine, [string]$cwd, [string[]]$pathDirs, [int]$timeout=0) {
    $ErrorActionPreference = 'Continue'
    $prevPath = $env:PATH
    if ($pathDirs) { [void](Add-EnvPathPrefix $pathDirs) }
    Push-Location -LiteralPath $cwd
    try {
        if ($timeout -gt 0) {
            $psi = New-Object Diagnostics.ProcessStartInfo
            $psi.FileName=$env:ComSpec
            $psi.Arguments='/d /s /c "' + $cmdLine + '"'
            $psi.WorkingDirectory=$cwd
            $psi.UseShellExecute=$false
            $psi.CreateNoWindow=$true
            $psi.RedirectStandardOutput=$true
            $psi.RedirectStandardError=$true
            $proc=[Diagnostics.Process]::Start($psi)
            $stdout=$proc.StandardOutput.ReadToEndAsync()
            $stderr=$proc.StandardError.ReadToEndAsync()
            if (!$proc.WaitForExit($timeout*1000)) {
                & taskkill.exe /PID $proc.Id /T /F | Out-Null
                $code=124
            } else { $code=$proc.ExitCode }
            $text = if ($stdout.Wait(1500) -and $stderr.Wait(1500)) { $stdout.Result+$stderr.Result } else { 'Output stream still open' }
            $proc.Dispose()
            return @{code=$code;text=$text;lines=@($text -split "\r?\n")}
        }
        $out = & cmd.exe /d /s /c $cmdLine 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        $env:PATH = $prevPath
    }
    $text = Convert-StripAnsi (($out | ForEach-Object { "$_" }) -join "`r`n")
    return @{ code = $code; lines = @($text -split "`r?`n"); text = $text }
}

function Copy-ToolInfo($t) {
    if (-not $t) { return $null }
    return @{ version = $t.version; path = $t.path; dir = $t.dir; source = $t.source }
}

$deviceArgs = @()
if ($backend -eq 'wlink' -and $profile.wlink.device) {
    if ($profile.wlink.device -notmatch '^[0-9a-f]{4}:[0-9a-f]{4}:[a-z0-9_-]+$') { Stop-Usage 'Expected stable wlink.device VID:PID:SERIAL' }
    $deviceArgs = @('-d',"$($profile.wlink.device)")
}
$needReset = $doSerial -and $profile.serial.verifier -ne 'none' -and ($profile.reset.mode -eq 'wlink_reset_quit' -or (!$profile.reset.mode -and $Action -eq 'run' -and $doFlash))
if ($doFlash -and $null -ne $profile.flash.erase -and "$($profile.flash.erase)" -notin 'true','false') { Stop-Usage 'flash.erase must be true or false' }
if ($backend -eq 'wlink' -and ($doProbe -or $needReset)) { $wlink = Find-Wlink }
if ($backend -eq 'openocd' -and ($doProbe -or $needReset)) { $openocd = Find-OpenOcd $profile.openocd.path }
if (($doBuild -and "$($profile.build.detect_tools)" -ne "false") -or (!$SkipStatic -and $profile.static.analyzer)) { $gcc = Find-Gcc }
if ($doBuild -and "$($profile.build.detect_tools)" -ne "false") { $make = Find-Make }
if (!$SkipStatic -and $profile.static.cppcheck) { $cppcheck = Find-Cppcheck }
if ($doSerial) { $python = Find-Python }
Log ("=== wch-closed-loop " + $skillVersion + " | profile=" + $profile.name + " | run=" + $stamp + "_" + $runId + " ===")
Log ("project=" + $projectDirFull)
Log ("profile=" + $profileFile)
Log ("reports=" + $reportsRoot)

$backupInfo = $null
$envReportPath = $null
$resetViaSerial = $false

try {
    $envReportPath = Join-Path $runDir 'env_report.json'
    Write-JsonFile $envReportPath @{kind='task_tools';action=$Action;gcc=$gcc;make=$make;wlink=$wlink;openocd=$openocd;python=$python;cppcheck=$cppcheck}
    . (Join-Path $PSScriptRoot 'lib\build.ps1')
    if ($profile.static.policy -eq 'off') { $SkipStatic = $true }
    try { . (Join-Path $PSScriptRoot 'lib\static.ps1') }
    catch {
        if ($profile.static.policy -ne 'warn') { throw }
        foreach ($k in @($steps.Keys)) { if ($k -like 'static_*' -and $steps[$k].status -eq 'FAIL') { $steps[$k].status='WARN' } }
        Set-Step 'check' 'WARN' $_.Exception.Message
    }
    if ($missingTarget) { Set-Step 'probe' 'UNAVAILABLE' 'No confirmed target profile; no hardware writes' $true }
    if ($doProbe -or $preview) {
        if ($doProbe) {
        $stage = 'probe'
        if (($doFlash -or $preview) -and $profile.chip.probe_match -and ('' -match $profile.chip.probe_match)) { throw 'Target pattern must identify a chip' }
        if (($backend -eq 'openocd' -and !$openocd) -or ($backend -eq 'wlink' -and !$wlink)) { throw "$backend unavailable $script:LastToolError" }
        $probeInfo = Get-TargetIdentity
        Write-Utf8Lines (Join-Path $runDir 'flash\probe.log') $probeInfo.log
        $model = $probeInfo.chip_line
        if ($profile.chip.model -and $model -notmatch ('(?<![A-Za-z0-9])' + [regex]::Escape($profile.chip.model) + '(?![A-Za-z0-9])')) { throw "Target model mismatch: $model" }
        if (($profile.chip.probe_match -and $model -notmatch $profile.chip.probe_match) -or
            ($profile.chip.uid -and $probeInfo.uid -ne $profile.chip.uid) -or
            ($profile.chip.chipid -and $profile.chip.chipid -ne $probeInfo.chipid)) { throw "Target mismatch: $model" }
        Set-Step 'probe' 'PASS' "$backend $model UID $($probeInfo.uid)" $false $probeInfo
        } else { $probeInfo = @{capacity=0} }
        $stage = 'plan'
        if ($doBackup -or $doVerify) {
            if ("$($profile.chip.flash_base)".Trim() -eq '') { throw 'Set chip.flash_base (zero allowed)' }
            $flashBase = Convert-HexOrIntToInt64 $profile.chip.flash_base
            $capacity = [int64]$probeInfo.capacity
            $configured = [int64]$profile.chip.flash_size_bytes
            $declared = [int64]$profile.chip.physical_size
            if ($declared -and $capacity -and $capacity -ne $declared) { throw 'Physical capacity mismatch' }
            if (!$capacity) { $capacity = $declared }
            if (!$capacity) { $capacity = [int64]$profile.backup.size_bytes }
            if (!$capacity -and $doBackup -and $backupMode -ne 'off') { throw 'Unknown physical capacity. Set chip.physical_size for full backup' }
            if ($configured -lt 0 -or ($capacity -and $configured -gt $capacity)) { throw 'Configured range exceeds detected flash' }
            if (!$capacity) { $capacity = $configured }
            $flashLimit = $flashBase + $capacity
            if ($capacity -le 0 -or $flashBase -lt 0 -or $flashLimit -gt 4294967296) { throw 'Invalid Flash range' }
            if ($restore) {
                if (($saved.backend -and $saved.backend -ne $backend) -or !$probeInfo.uid -or $saved.uid -ne $probeInfo.uid -or $saved.chip -ne $model -or $saved.size -ne $capacity -or (Convert-HexOrIntToInt64 $saved.base) -ne $flashBase) { throw 'Backup target or range mismatch' }
                $artifacts = @(@{file=$saved.file;address=$flashBase;sha256=$saved.sha256})
            }
            if ($configured -and !$restore) { $flashLimit = $flashBase + $configured }
            $flashBaseHex = '0x{0:x8}' -f $flashBase
            if ($doVerify) {
                if ($doFlash -and $probeInfo.flash_protected -match '^(true|yes|on|1)$') { throw 'Flash protected' }
                if (!$python -and ($artifacts.file -match '\.(hex|elf)$')) { $python = Find-Python }
                $plan = @(Get-WritePlan)
                if ($plan.Count -gt 1 -and $profile.verify.custom_cmd) { throw 'Custom verification requires one image' }
                if ($preview -and (!$profile.chip.probe_match -or ($backend -eq 'wlink' -and !$profile.chip.wlink_chip))) {
                    Set-Step 'target_config' 'UNAVAILABLE' 'Target match or wlink family missing' $true
                }
                if ($preview) {
                    Log (@{segments=$plan;tool=$backend;hardware=[bool]$Hardware;backup=$backupMode;erase=$erase;preserve=$profile.flash.preserve;target=$profile.chip;tests=@($profile.tests.name)} | ConvertTo-Json -Depth 6)
                }
                Set-Step 'plan' 'PASS' "$($plan.Count) image segment(s)" $false @{segments=$plan;backend=$backend;erase=$erase}
            }
        }
    }

    . (Join-Path $PSScriptRoot 'lib\backup.ps1')
    if ($doFlash) {
        $stage = 'flash'
        $protectedBefore = @(Get-PreserveHashes 'before')
        $writeStarted = $true
        Write-PlannedImages
        if ($protectedBefore.Count) {
            $stage = 'preserve'
            $after = @(Get-PreserveHashes 'after')
            if (($protectedBefore -join ',') -ne ($after -join ',')) { throw 'Preserved bytes changed' }
            Set-Step 'preserve' 'PASS' 'Protected ranges unchanged' $false @{sha256=$after}
        }
        Set-Step 'flash' 'PASS' "$backend wrote $($plan.Count) segment(s)" $false @{log='flash\flash.log'}
    }
    . (Join-Path $PSScriptRoot 'lib\verify.ps1')
    $stage = 'reset'
    if (!$preview -and $doProbe -and !$doSerial -and $Action -ne 'reset' -and $profile.reset.mode -eq 'custom') {
        if (!$profile.reset.custom_cmd) { throw 'Missing reset.custom_cmd' }
        $rr = Invoke-CmdLine $profile.reset.custom_cmd $projectDirFull
        if ($rr.code) { throw "Custom reset exit $($rr.code)" }
        Set-Step 'reset' 'PASS' 'custom'
    } elseif ($Action -eq 'reset' -or (!$preview -and $doProbe -and (!$needReset -or $backend -eq 'openocd') -and $profile.reset.mode -notin 'none','custom')) {
        if ($backend -eq 'openocd') { $rr = Invoke-OpenOcd 'reset run' $probeInfo.identity }
        else { $rr = Invoke-Exe $wlink.path ($deviceArgs + @('reset','quit')) 60 }
        if ($rr.code) { throw "Reset failed: $($rr.text)" }
        Set-Step 'reset' 'PASS' $backend
    }
    . (Join-Path $PSScriptRoot 'lib\serial.ps1')
    $stage = 'tests'
    if ($missingTarget -and $profile.tests) { Set-Step 'tests' 'SKIPPED' 'No confirmed target' }
    elseif ($Action -in 'run','test') { Invoke-ProjectTests }
}
catch {
    $fatalError = $_.Exception.Message
    if ($stage -eq 'probe' -and $Action -eq 'run' -and $fatalError -match '^WCH-Link unavailable$|^(openocd|wlink) unavailable') {
        Set-Step 'probe' 'UNAVAILABLE' $fatalError $true
        [void]$problems.Add($fatalError)
        $fatalError = $null
    } elseif ($stage -and !$steps.Contains($stage)) { Set-Step $stage 'FAIL' $fatalError }
    if ($fatalError) { Log ("ABORT/STOP: " + $fatalError) }
}
finally {
    $resetStepOk = ($steps.Contains('reset') -and $steps['reset'].status -eq 'PASS')
    $serialOk = ($steps.Contains('serial') -and $steps['serial'].status -eq 'PASS')
    if ($resetStepOk) { $deviceState = 'reset requested successfully' }
    elseif ($resetViaSerial -and $serialOk) { $deviceState = 'reset triggered during serial capture' }
    elseif (!$doProbe -and !$resetViaSerial) { $deviceState = 'not accessed by programmer' }
    elseif ($writeStarted -and $fatalError) { $deviceState = 'unknown after write; no automatic recovery' }
    else { $deviceState = 'unconfirmed' }
    if ($fatalError -and !$writeStarted -and $steps.probe.status -eq 'PASS' -and $profile.reset.recover_read_failure -eq $true -and $profile.reset.mode -ne 'none') {
        try {
            if ($backend -eq 'openocd') { $cleanup = Invoke-OpenOcd 'resume' $probeInfo.identity }
            else {
                if ((Get-TargetIdentity).identity -ne $probeInfo.identity) { throw 'Target changed' }
                $cleanup = Invoke-Exe $wlink.path ($deviceArgs + @('reset','quit')) 60
            }
            if ($cleanup.code) { throw 'Recovery failed' }
            $deviceState = 'recovery command succeeded'
        } catch { $deviceState = "recovery failed: $_" }
    }
    . (Join-Path $PSScriptRoot 'lib\report.ps1')
    exit $exitCode
}
