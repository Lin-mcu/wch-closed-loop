#requires -Version 5.1
# Project runner. See references/profiles.md for action and backend contracts.
param(
    [ValidateSet('init','monitor','debug','plan','backups','restore','run','inspect','build','check','probe','backup','flash','verify','reset','serial','test','isp-unprotect')]
    [string]$Action = 'run',
    [switch]$Hardware,
    [switch]$Full,
    [switch]$Save,
    [switch]$ConfirmUnprotect,
    [switch]$SkipMonitor,
    [string]$FlashRunId,
    [string]$IspProbeRunId,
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
. (Join-Path $PSScriptRoot 'lib\runtime.ps1')
Initialize-Utf8Console

$skillRoot = Get-SkillRoot
$skillVersion = Get-SkillVersion
$dataRoot = Get-DataRoot

function Stop-Usage([string]$msg, [int]$code = 2) {
    Write-Host ("ERROR: " + $msg)
    exit $code
}
if ($FlashRunId -and ($Action -notin 'test','monitor','serial' -or $FlashRunId -notmatch '^\d{8}_\d{6}_[0-9a-f]{6}$')) { Stop-Usage 'Use -FlashRunId yyyyMMdd_HHmmss_xxxxxx with test, monitor or serial' }
if ($ConfirmUnprotect -and $Action -ne 'isp-unprotect') { Stop-Usage '-ConfirmUnprotect applies to isp-unprotect only' }
if ($Action -eq 'isp-unprotect' -and !$ConfirmUnprotect) { Stop-Usage 'isp-unprotect requires -ConfirmUnprotect after explicit user authorization' }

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
        foreach ($rel in @('.wch-loop\profile.json', 'wch-loop.profile.json', 'profile.json', 'docs\wch-loop\wch-loop.profile.json', 'docs\wch-loop\profile.json')) {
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
    $projectDirFull = if (!$ProfilePath) { (Get-Location).Path }
        elseif ((Split-Path -Leaf $profileDir) -eq '.wch-loop') { Split-Path -Parent $profileDir }
        else { $profileDir }
}

if ($Save -and $Action -ne 'init') { Stop-Usage '-Save applies to init only' }
if ($Action -eq 'init') {
    $hints = Get-ProjectHints $projectDirFull
    $bins = @($hints.artifacts | Where-Object { $_ -match '\.bin$' })
    $draftCmd = $null
    if ($hints.commands.Count -eq 1) { $draftCmd = [string]$hints.commands[0] }
    $draftBin = $null
    if ($bins.Count -eq 1) { $draftBin = [string]$bins[0].Substring($projectDirFull.TrimEnd('\').Length + 1) }
    $draft = [ordered]@{ vendor='wch'; build=[ordered]@{ cmd=$draftCmd; bin=$draftBin } }
    if ($Save) {
        $dest=Get-ProjectOutput $projectDirFull '.wch-loop\profile.json'
        if ($profileFile -or (Test-Path -LiteralPath $dest)) { Stop-Usage 'Existing profile left intact' }
        Write-JsonFile $dest $draft
    }
    $draft | ConvertTo-Json -Depth 5
    exit 0
}
Import-LocalSettings
if ($Action -eq 'inspect') { Get-ProjectHints $projectDirFull | ConvertTo-Json -Depth 6; exit 0 }
if ($Action -ne 'run' -and ($SkipFlash -or $SkipStatic -or $SkipSerial -or $SkipMonitor)) { Stop-Usage 'Skip switches apply to run only' }
$preview = $Action -eq 'plan'
$restore = $Action -eq 'restore'
if ($Hardware -and !$preview) { Stop-Usage '-Hardware applies to plan only' }
if ($Full -and $Action -notin 'backup','restore') { Stop-Usage '-Full applies to backup or restore' }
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
$doProbe = $doBackup -or ($doVerify -and (!$preview -or $Hardware)) -or $Action -in 'probe','reset','debug','isp-unprotect'
$SkipStatic = $SkipStatic -or $Action -notin 'run','check'
$SkipSerial = $SkipSerial -or $Action -notin 'run','serial'
if ($SerialPort -and !$profile.serial) { $profile | Add-Member NoteProperty serial ([pscustomobject]@{port=$SerialPort}) -Force }
$doSerial = !$SkipSerial -and $profile.serial -and "$($profile.serial.enabled)" -ne 'false'
$channel = if ($Action -in 'run','monitor') { "$($profile.monitor.type)".ToLowerInvariant() } else { '' }
if ($Action -eq 'monitor' -and !$channel -and !$profile.monitor.cmd) { Stop-Usage 'Choose monitor.type: tcp, udp, command, serial or sdi. Use debug for OpenOCD.' }
if ($SkipMonitor -and $Action -eq 'run') { $channel='none' }
if ($Action -eq 'monitor' -and $channel -eq 'none') { Stop-Usage 'Monitoring disabled' }
$channelLabel = if ($profile.monitor.name) { $profile.monitor.name } else { $channel }
if (($Action -in 'run','monitor') -and $profile.monitor.cmd -and $channel -ne 'none') { $channel='command' }
if ($channel -and $channel -notin 'tcp','udp','command','sdi','serial','none') { Stop-Usage 'Set monitor.cmd to capture this transport' }
if ($channel -in 'serial','sdi' -and $profile.monitor -and $profile.monitor.expect_regex) {
    $er = "$($profile.monitor.expect_regex)"
    if ($profile.monitor.expect) {
        if ("$($profile.monitor.expect.regex)" -and "$($profile.monitor.expect.regex)" -ne $er) { Stop-Usage 'Conflicting monitor.expect.regex and monitor.expect_regex' }
        if (-not $profile.monitor.expect.regex) { $profile.monitor.expect | Add-Member NoteProperty regex $er -Force }
    } else {
        $profile.monitor | Add-Member NoteProperty expect ([pscustomobject]@{ regex = $er }) -Force
    }
}
if ($channel -eq 'tcp' -and (!$profile.monitor.host -or !$profile.monitor.port)) { Stop-Usage 'monitor tcp needs host and port' }
if ($channel -eq 'udp' -and !$profile.monitor.port) { Stop-Usage 'monitor udp needs port' }
if ($channel -in 'tcp','udp') {
    $mp = 0
    if (-not [int]::TryParse("$($profile.monitor.port)", [ref]$mp) -or $mp -lt 1 -or $mp -gt 65535) { Stop-Usage 'monitor.port must be 1..65535' }
}
if ($channel) {
    $doSerial = $channel -in 'serial','sdi' -and !($Action -eq 'run' -and $SkipSerial)
    $SkipSerial = !$doSerial
    if ($doSerial) {
        $profile | Add-Member NoteProperty serial $profile.monitor -Force
        if ($channel -eq 'sdi' -and !$SerialPort -and !$profile.serial.port) { Stop-Usage 'Specify WCH-Link SDI port' }
    }
}
$debugOnly = $Action -eq 'debug'
if ($debugOnly -and !$profile.chip.model -and !$profile.chip.probe_match) { Stop-Usage 'Set target model or probe_match for debug' }
$backend = if ($debugOnly) { 'openocd' } elseif ($profile.flash.tool) { $profile.flash.tool } else { 'wlink' }
$isIsp = $backend -eq 'wchisp'
if (($doProbe -or $preview) -and $backend -notin 'wlink','openocd','wchisp') { Stop-Usage 'Expected flash.tool wlink, openocd or wchisp' }
if ($IspProbeRunId -and (!$isIsp -or !$doFlash -or $Action -notin 'flash','run' -or $IspProbeRunId -notmatch '^\d{8}_\d{6}_[0-9a-f]{6}$')) {
    Stop-Usage 'Use -IspProbeRunId yyyyMMdd_HHmmss_xxxxxx with ISP flash or run'
}
if ($Action -eq 'isp-unprotect' -and !$isIsp) { Stop-Usage 'isp-unprotect requires flash.tool=wchisp' }
if ($isIsp -and ($doProbe -or $preview)) {
    . (Join-Path $PSScriptRoot 'lib\isp.ps1')
    $ispMode = if ($profile.wchisp.boot_mode) { $profile.wchisp.boot_mode } else { 'manual' }
    $ispPort = "$($profile.wchisp.port)"
    $ispId = $null
    if ($ispMode -eq 'power_on' -and $profile.wchisp.no_key -eq $false) { Stop-Usage 'No-key disabled. Use manual BOOT or ready.' }
    if ($ispMode -notin 'power_on','manual','ready','auto') { Stop-Usage 'Expected wchisp.boot_mode auto, power_on, manual or ready' }
    if ($IspProbeRunId) { $ispMode='ready' }
    if ($restore -or $Action -eq 'backup') { Stop-Usage 'wchisp cannot dump or restore Code Flash. Use a readback-capable probe.' }
    if ($doProbe -and $profile.reset.mode -and $profile.reset.mode -notin 'none','auto') { Stop-Usage 'For UART ISP omit reset.mode or use none' }
    if ($Action -eq 'isp-unprotect') {
        if (!$profile.chip.model -and !$profile.chip.probe_match) { Stop-Usage 'Set chip.model or chip.probe_match before isp-unprotect' }
        if (-not "$($profile.chip.uid)".Trim()) { Stop-Usage 'Set chip.uid before isp-unprotect' }
        if ($ispPort -notmatch '^COM[1-9][0-9]*$') { Stop-Usage 'Set wchisp.port (COM number) before isp-unprotect' }
    }
}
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
if ($restore) {
    $erase = $true
    if ($Full -and $profile.flash.preserve) { $profile.flash.preserve = @() }
}
if ($Action -eq 'backup' -or $restore) { $backupMode = 'always' }

# outputs
if (!$ReportsDir) { $ReportsDir = $profile.output.reports_dir }
$reportsRoot = Get-ReportsRoot $projectDirFull $ReportsDir
foreach ($child in 'runs','latest.json','build-record.json') { $null = Get-ProjectOutput $reportsRoot $child }
$env:PYTHONDONTWRITEBYTECODE = '1'
$stamp = Get-LocalStamp
$runId = -join (1..6 | ForEach-Object { '{0:x}' -f (Get-Random -Minimum 0 -Maximum 16) })
$runDir = Join-Path $reportsRoot ("runs\" + $stamp + "_" + $runId)
foreach ($sub in @('', 'build', 'flash', 'serial', 'static', 'unprotect')) {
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
$restoreTemps = New-Object System.Collections.ArrayList
$locks = New-Object System.Collections.ArrayList
$script:lastStepMs=0

function Log([string]$text) {
    Write-Host $text
    if ($script:RunLogPath) { [IO.File]::AppendAllText($script:RunLogPath, $text + "`r`n", $script:Utf8NoBom) }
}

function Set-Step([string]$name, [string]$status, [string]$detail, [bool]$degraded = $false, $data = $null) {
    $now = $sw.ElapsedMilliseconds
    $s = @{ elapsed_ms=($now-$script:lastStepMs); status = $status; degraded = $degraded; detail = $detail }
    if ($null -ne $data) { $s['data'] = $data }
    $script:lastStepMs=$now
    $steps[$name] = $s
    $tag = $status
    if ($degraded) { $tag = $status + ' (degraded)' }
    Log ("[" + $name + "] " + $tag + "  " + $detail)
    if ($status -in 'FAIL','BLOCKED') { [void]$problems.Add($name + ': ' + $detail) }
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
$needReset = !$isIsp -and $doSerial -and $profile.serial.verifier -ne 'none' -and ($profile.reset.mode -eq 'wlink_reset_quit' -or (!$profile.reset.mode -and $Action -eq 'run' -and $doFlash))
if ($doFlash -and $null -ne $profile.flash.erase -and "$($profile.flash.erase)" -notin 'true','false') { Stop-Usage 'flash.erase must be true or false' }
if ($backend -eq 'wlink' -and ($doProbe -or $needReset)) { $wlink = Find-Wlink }
if ($backend -eq 'openocd' -and ($doProbe -or $needReset)) { $openocd = Find-OpenOcd $profile.openocd.path }
if (($doBuild -and "$($profile.build.detect_tools)" -ne "false") -or (!$SkipStatic -and $profile.static.analyzer)) { $gcc = Find-Gcc }
if ($doBuild -and "$($profile.build.detect_tools)" -ne "false") { $make = Find-Make }
if (!$SkipStatic -and $profile.static.cppcheck) { $cppcheck = Find-Cppcheck }
if (($isIsp -and $doProbe -and $ispMode -ne 'ready') -or $doSerial -or $channel -in 'tcp','udp') { $python = Find-Python }
Log ("=== wch-closed-loop " + $skillVersion + " | profile=" + $profile.name + " | run=" + $stamp + "_" + $runId + " ===")
Log ("project=" + $projectDirFull)
Log ("profile=" + $profileFile)
Log ("reports=" + $reportsRoot)

$backupInfo = $null
$envReportPath = $null
$resetViaSerial = $false

try {
    Set-Step 'discovery' 'PASS' 'Task tool discovery finished'
    $stage='lock'
    if ($channel -and $channel -ne 'none' -and $profile.monitor.resource) { Enter-LoopLock "monitor:$($profile.monitor.resource)" }
    Enter-LoopLock "project:$($projectDirFull.TrimEnd('\'))"
    if ($isIsp -and $doProbe) {
        try { $ispPromptFile = Get-ProjectOutput $projectDirFull '.wch-loop\temp\isp_prompt.json' }
        catch { $ispPromptFile = ''; Log "Cannot resolve ISP status path: $_" }
        Publish-IspStatus 'starting'
    }
    if ($IspProbeRunId) {
        $stage='link_probe'
        $prior=Read-JsonFile (Join-Path $reportsRoot "runs\$IspProbeRunId\run.json")
        $expectedIsp=$prior.steps.probe.data
        if ($prior.run_id -ne $IspProbeRunId -or $prior.project_dir -ne $projectDirFull -or
            $prior.action -ne 'probe' -or $prior.backend -ne 'wchisp' -or $prior.verdict -ne 'PASS' -or
            $prior.steps.probe.status -ne 'PASS' -or !$expectedIsp.identity -or $expectedIsp.port -ne $ispPort) {
            throw 'Expected successful ISP probe for this project and port'
        }
        $linkedProbe = @{run_id=$IspProbeRunId;uid=$expectedIsp.uid;protection=$expectedIsp.protection;device_reprobed=$false}
        if ($expectedIsp.protection -in 'protected','read_protected','write_protected','conflict') {
            $reason = "Linked probe reports protection or conflict ($($expectedIsp.protection)). Resolve and probe again."
            Set-Step 'link_probe' 'FAIL' $reason $false $linkedProbe
            throw $reason
        }
        Set-Step 'link_probe' 'INFO' "Recheck target from $IspProbeRunId without a new power cycle" $false $linkedProbe
    }
    if ($FlashRunId) {
        $stage='link_flash'
        $prior=Read-JsonFile (Join-Path $reportsRoot "runs\$FlashRunId\run.json")
        $priorUid=$prior.steps.probe.data.uid
        $priorHash=$prior.steps.verify.data.sha256
        if ($prior.run_id -ne $FlashRunId -or $prior.project_dir -ne $projectDirFull -or $prior.backend -ne 'wchisp' -or
            $prior.verdict -ne 'PASS' -or $prior.steps.flash.status -ne 'PASS' -or !$prior.evidence.isp_verify -or
            !$priorUid -or $priorHash -notmatch '^[a-f0-9]{64}$') { throw 'Expected successful verified ISP flash report for this project' }
        $priorModel=$prior.steps.probe.data.chip_line
        if (($profile.chip.model -and $profile.chip.model -ne $priorModel) -or
            ($profile.chip.probe_match -and $priorModel -notmatch $profile.chip.probe_match)) { throw 'Linked flash model mismatch' }
        if ($profile.chip.uid -and $profile.chip.uid -ne $priorUid) { throw 'Linked flash UID mismatch' }
        $imagePath=$prior.steps.plan.data.segments[0].file
        if (!$imagePath -or (Get-Sha256 $imagePath) -ne $priorHash) { throw 'Linked firmware missing or changed' }
        Set-Step 'link_flash' 'INFO' "Prior ISP write $FlashRunId; current device not re-probed" $false @{run_id=$FlashRunId;uid=$priorUid;sha256=$priorHash}
    }
    if ($isIsp -and ($doProbe -or $preview)) {
        $statePath = Get-ProjectOutput $projectDirFull '.wch-loop\state.json'
        $lastEntry = ''
        if ($ispMode -eq 'auto') {
            try {
                $previous = Read-JsonFile $statePath
                $stateModelOk = $false
                if ($profile.chip.model) { $stateModelOk = ($previous.model -eq $profile.chip.model) }
                elseif ($profile.chip.probe_match) {
                    $stateModelOk = ("$($previous.model)" -ne '' -and "$($previous.model)" -match $profile.chip.probe_match)
                } elseif ($profile.chip.uid -and $previous.model) { $stateModelOk = $true }
                if ($previous.model -and $previous.uid -and $previous.port -eq $ispPort -and $stateModelOk -and
                    (!$profile.chip.uid -or $previous.uid -eq $profile.chip.uid)) { $lastEntry = $previous.prompt_mode }
            } catch { Log 'Ignoring invalid ISP state.' }
        }
        $hint = switch ($ispMode) {
            'auto' {
                if ($profile.wchisp.no_key -eq $false -or $lastEntry -eq 'manual') { 'Use manual BOOT jumper or key at the wait prompt.' }
                else { 'Wait for UART readiness. Try power-on without BOOT first. On timeout follow the manual BOOT prompt.' }
            }
            'power_on' { 'No-key UART ISP must be enabled. Power-cycle at the wait prompt. If unsupported, use manual BOOT jumper mode.' }
            'manual' { 'Before download set BOOT/ISP jumper or hold the board ISP key per manual. Power-cycle at the wait prompt. Restore normal boot after entry.' }
            'ready' { 'Target must already be in ISP. Without no-key support use the BOOT jumper or ISP key before connecting.' }
        }
        Set-Step 'isp_entry' 'INFO' $hint $false @{port=$ispPort;mode=$ispMode;attempts=@();handshake=$false;physical_boot='unconfirmed'}
        if ($doFlash -or $preview) {
            $notice = 'UART ISP cannot create a full backup. First use and board changes require a verified full backup from a capable probe.'
            if ($backupMode -eq 'always') { $notice += ' This backend cannot satisfy backup.mode=always.' }
            elseif ($profile.chip.uid -and $backupMode -ne 'off') {
                try {
                    $uidHint=$profile.chip.uid
                    $candidate=Get-BackupCatalog | Where-Object { $_.valid -and $_.uid -eq $uidHint } | Select-Object -First 1
                    if ($candidate) { $notice += ' UID candidate found. Model and range still need probe confirmation.' }
                    else { $notice += ' No valid backup found for configured UID.' }
                } catch { $notice += ' Cannot inspect backup catalog.' }
            }
            Set-Step 'isp_backup_hint' 'INFO' $notice
        }
        if ($doProbe) {
            $stage='isp_tool'
            $ispTool = Find-IspTool $profile.wchisp
            if (!$ispTool) { throw 'Missing wchisp.exe. Run doctor -Task wchisp or set wchisp.path.' }
            $ispExe=$ispTool.path
            if (!$ispTool.tested_build) {
                if ($Action -eq 'isp-unprotect' -and "$($profile.wchisp.allow_untested)" -ne 'true') {
                    throw 'isp-unprotect requires a tested wchisp build. Set wchisp.allow_untested=true only after confirming the WriteConfig fix.'
                }
                Log 'External build: confirm chip support and WriteConfig fix before unprotect. Release 0.3.0 can falsely report success.'
            }
            Log "wchisp $($ispTool.version) via $($ispTool.source) SHA256=$($ispTool.sha256)"
            $ispArgs = @('-s','-p',$ispPort)
        }
    } elseif ($doProbe -or $needReset -or $channel -eq 'sdi') {
        $probeKey=if ($backend -eq 'wlink' -and $profile.wlink.device) { $profile.wlink.device } else { 'default' }
        Enter-LoopLock "probe:$probeKey"
    }

    $envReportPath = Join-Path $runDir 'env_report.json'
    Write-JsonFile $envReportPath @{kind='task_tools';wchisp=$ispTool;action=$Action;gcc=$gcc;make=$make;wlink=$wlink;openocd=$openocd;python=$python;cppcheck=$cppcheck}
    . (Join-Path $PSScriptRoot 'lib\build.ps1')
    if ($profile.static.policy -eq 'off') { $SkipStatic = $true }
    if ($stage -eq 'lock' -and $fatalError) {
        foreach ($lock in $locks) { $lock.ReleaseMutex(); $lock.Dispose() }
        exit 1
    }
    try { . (Join-Path $PSScriptRoot 'lib\static.ps1') }
    catch {
        if ($profile.static.policy -ne 'warn') { throw }
        foreach ($k in @($steps.Keys)) { if ($k -like 'static_*' -and $steps[$k].status -eq 'FAIL') { $steps[$k].status='WARN' } }
        Set-Step 'check' 'WARN' $_.Exception.Message
    }
    if ($missingTarget) { Set-Step 'probe' 'UNAVAILABLE' 'No confirmed target profile; no hardware writes' $true }
    if ($doVerify -and !$restore) {
        $stage = 'image'
        if (!$python -and ($artifacts.file -match '\.(hex|elf)$')) { $python = Find-Python }
        $parts = @(Get-ImageParts)
        foreach ($part in $parts) {
            if ("$($part.address)".Trim() -eq '') { throw 'Image outside flash or missing address' }
            $startAddress = Convert-HexOrIntToInt64 $part.address
            if ($isIsp -and $null -ne $profile.chip.flash_base -and $startAddress -ne (Convert-HexOrIntToInt64 $profile.chip.flash_base)) {
                throw 'wchisp writes one image at Code Flash offset zero only'
            }
        }
        if ($isIsp -and $parts.Count -ne 1) { throw 'wchisp writes one image at Code Flash offset zero only' }
    }
    if ($doProbe -or $preview) {
        if ($doProbe) {
        $stage = 'probe'
        if (($doFlash -or $preview) -and $profile.chip.probe_match -and ('' -match $profile.chip.probe_match)) { throw 'Target pattern must identify a chip' }
        if (($backend -eq 'openocd' -and !$openocd) -or ($backend -eq 'wlink' -and !$wlink)) { throw "$backend unavailable $script:LastToolError" }
        if ($isIsp) {
            $ispId = Start-IspEntry
            $probeInfo = Get-IspTarget -AfterHandshake:([bool]$ispId)
            if ($linkedProbe) { $linkedProbe.device_reprobed=$true }
        } else { $probeInfo = Get-TargetIdentity }
        Write-Utf8Lines (Join-Path $runDir 'flash\probe.log') $probeInfo.log
        $model = $probeInfo.chip_line
        if ($profile.chip.model -and $model -notmatch ('(?<![A-Za-z0-9])' + [regex]::Escape($profile.chip.model) + '(?![A-Za-z0-9])')) { throw "Target model mismatch: $model" }
        if (($profile.chip.probe_match -and $model -notmatch $profile.chip.probe_match) -or
            ($profile.chip.uid -and $probeInfo.uid -ne $profile.chip.uid) -or
            ($profile.chip.chipid -and $profile.chip.chipid -ne $probeInfo.chipid)) { throw "Target mismatch: $model" }
        if ($IspProbeRunId -and $probeInfo.identity -ne $expectedIsp.identity) { throw 'Target changed since ISP probe' }
        if ($probeInfo.uid) { Enter-LoopLock "uid:$($probeInfo.uid)" }
        if ($probeInfo.protection -eq 'unknown') {
            if ($doFlash -or $doBackup) { Log 'WARN: protection status unknown' } else { Log 'INFO: protection status unknown' }
        }
        Set-Step 'probe' 'PASS' "$backend $model UID $($probeInfo.uid)" $false $probeInfo
        if ($probeInfo.protection -eq 'conflict') { Log 'WARN: conflicting protection fields. Inspect flash/probe.log.' }
        if (($doBackup -or $Action -eq 'isp-unprotect') -and $probeInfo.protection -eq 'conflict' -or
            ($doBackup -and $probeInfo.protection -in 'read_protected','write_protected','protected')) {
            $stage='protection'
            $reason = if ($probeInfo.protection -eq 'conflict') { 'Conflicting protection fields' } else { 'Target protected' }
            Set-Step 'protection' 'BLOCKED' "$reason ($($probeInfo.protection)). No write attempted." $false @{state=$probeInfo.protection}
            throw $reason
        }
        if ($isIsp -and $steps.isp_entry.data.handshake -and $Action -in 'probe','flash','run','verify') {
            $entry = $steps.isp_entry.data
            try { Write-JsonFile $statePath @{port=$ispPort;model=$probeInfo.chip_line;uid=$probeInfo.uid;prompt_mode=$entry.prompt_mode;bootloader=$probeInfo.bootloader;no_key_download=$probeInfo.flags.no_key_download} }
            catch { Log "Cannot save optional ISP preference: $_" }
        }
        if ($debugOnly) {
            $stage='debug'
            $debugResetAfter = ($profile.debug -and ($profile.debug.reset_after -is [bool]) -and $profile.debug.reset_after)
            $debugFinish = if ($debugResetAfter) { 'reset run' } else { 'resume' }
            $debugOp = 'set rc [catch {echo "WCH_PC [reg pc]"; echo "WCH_SP [reg sp]"; if {[llength [info commands wch_loop_snapshot]]} {wch_loop_snapshot}} msg]; ' + $debugFinish + '; if {$rc} {error $msg}'
            $snapshot=Invoke-OpenOcd $debugOp $probeInfo.identity
            Write-Utf8Lines (Join-Path $runDir 'debug.log') $snapshot.lines
            $pcRaw=$null; $spRaw=$null
            foreach ($line in $snapshot.lines) {
                if ($line -match '^WCH_PC\s+(.+)$') { $pcRaw=$Matches[1].Trim() }
                elseif ($line -match '^WCH_SP\s+(.+)$') { $spRaw=$Matches[1].Trim() }
            }
            $pcVal=$null; $spVal=$null
            if ($pcRaw -and $pcRaw -match '0x([0-9a-fA-F]+)') { $pcVal = '0x' + $Matches[1].ToLowerInvariant().PadLeft(8,'0') }
            if ($spRaw -and $spRaw -match '0x([0-9a-fA-F]+)') { $spVal = '0x' + $Matches[1].ToLowerInvariant().PadLeft(8,'0') }
            if (-not $pcVal -or -not $spVal) { throw 'No PC/SP value in debug snapshot; inspect debug.log' }
            $extraLines = @($snapshot.lines | Where-Object {
                $t = $_.Trim()
                if ($t -eq '') { return $false }
                if ($t -match '^(WCH_PC|WCH_SP|WCH_LOOP_ID|WCH_LOOP_DONE)') { return $false }
                if ($t -match '^(Open On-Chip Debugger|Licensed under|For bug reports|https?://|Ready for Remote|wch_loop_(probe|snapshot|protection)$|shutdown command invoked|\[[^\]]+\]|Info\s*:|Warn\s*:|Error\s*:)') { return $false }
                return $true
            })
            $finishNote = if ($debugResetAfter) { 'reset run requested' } else { 'resume requested' }
            Set-Step 'debug' 'PASS' ("PC=$pcVal SP=$spVal; $finishNote") $false @{log='debug.log'; pc=$pcVal; sp=$spVal; pc_raw=$pcRaw; sp_raw=$spRaw; snapshot=$extraLines; reset_after=$debugResetAfter}
        }
        } else { $probeInfo = @{capacity=0} }
        if ($Action -eq 'isp-unprotect') {
            $stage = 'unprotect'
            $beforeUnprotect = $probeInfo
            if ($beforeUnprotect.protection -eq 'unprotected') { throw 'Target is already unprotected; no unprotect performed' }
            if ($beforeUnprotect.protection -notin 'protected','write_protected','read_protected') {
                throw "Cannot confirm protection state: $($beforeUnprotect.protection); no unprotect performed"
            }
            if ($beforeUnprotect.chip_line -match '^CH5') {
                throw 'wchisp config unprotect is not supported for CH5x CFG_ROM_READ/USER_CFG read protection layout; no unprotect performed'
            }
            Log 'WARNING: isp-unprotect is destructive; original firmware may be erased and cannot be recovered.'
            Log 'WARNING: No backup is possible while protected. After unprotect, probe again and obtain separate authorization before flash.'
            $ur = Invoke-Exe $ispExe ($ispArgs + @('config','unprotect')) 300
            Write-Utf8Lines (Join-Path $runDir 'unprotect\unprotect.log') $ur.lines
            if ($ur.code) { throw "wchisp unprotect failed (exit $($ur.code)); inspect unprotect\unprotect.log" }
            Start-Sleep -Milliseconds 500
            $afterUnprotect = Get-IspTarget
            Write-Utf8Lines (Join-Path $runDir 'unprotect\after.log') $afterUnprotect.log
            if ($afterUnprotect.identity -ne $beforeUnprotect.identity) { throw 'ISP identity changed after unprotect' }
            if ($afterUnprotect.protection -ne 'unprotected') { throw "Unprotect not confirmed: protection=$($afterUnprotect.protection); use a wchisp build with the WriteConfig fix (0.3.0 release is known broken)" }
            $probeInfo = $afterUnprotect
            Set-Step 'unprotect' 'PASS' ("$($beforeUnprotect.protection) -> $($afterUnprotect.protection); no flash performed; separate authorization required") $false @{before=$beforeUnprotect.protection; after=$afterUnprotect.protection; uid=$afterUnprotect.uid; chip_line=$afterUnprotect.chip_line; chipid=$afterUnprotect.chipid; log='unprotect\unprotect.log'; after_log='unprotect\after.log'}
        }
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
                if ($profile.flash.preserve) {
                    if ($backend -ne 'openocd') { throw 'Partial restore requires sector-aware OpenOCD' }
                    $artifacts = @(Get-RestoreParts)
                } else { $artifacts = @(@{file=$saved.file;address=$flashBase;sha256=$saved.sha256}) }
            }
            if ($configured -and !$restore) { $flashLimit = $flashBase + $configured }
            $flashBaseHex = '0x{0:x8}' -f $flashBase
            if ($doVerify) {
                if ($doFlash -and $probeInfo.flash_protected -match '^(true|yes|on|1)$') { throw 'Flash protected' }
                if ($restore) { $parts = @(Get-ImageParts) }
                $plan = @(Get-WritePlan)
                if ($isIsp) { Assert-IspPlan }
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
        if ($isIsp) { Invoke-IspImage 'flash' } else { Write-PlannedImages }
        Set-Step 'flash' 'PASS' "$backend wrote $($plan.Count) segment(s)" $false @{log='flash\flash.log'}
        if ($protectedBefore.Count) {
            $stage = 'preserve'
            $after = @(Get-PreserveHashes 'after')
            if (($protectedBefore -join ',') -ne ($after -join ',')) { throw 'Preserved bytes changed' }
            Set-Step 'preserve' 'PASS' 'Protected ranges unchanged' $false @{sha256=$after}
        }
    }
    . (Join-Path $PSScriptRoot 'lib\verify.ps1')
    if ($ocdWarning) {
        $confirmed = $steps.verify.data.bytes -gt 0
        Set-Step 'openocd_warning' 'WARN' "Register cache warning; native readback confirmed=$confirmed" (!$confirmed)
    }
    $stage = 'reset'
    $deferOcd = $doFlash -and $backend -eq 'openocd' -and $needReset -and $profile.reset.timing -ne 'before_capture' -and (!$profile.serial.verifier -or $profile.serial.verifier -eq 'capture')
    if ($isIsp) {
        if ($Action -eq 'reset') {
            $rr=Invoke-Exe $ispExe ($ispArgs + @('reset')) 30
            if ($rr.code) { throw "ISP reset failed: $($rr.text)" }
        }
        if ($Action -eq 'reset' -or ($doFlash -and $profile.reset.mode -ne 'none')) {
            Set-Step 'reset' 'INFO' 'wchisp requested reset; confirm APP via monitor or tests'
            $deviceState='ISP reset requested, APP startup unconfirmed'
        } elseif ($Action -eq 'isp-unprotect') {
            $deviceState='unprotect confirmed; no flash performed'
        } elseif ($doProbe) { $deviceState='ISP session, no reset requested' }
    } elseif (!$debugOnly -and !$preview -and $doProbe -and !$doSerial -and $Action -ne 'reset' -and $profile.reset.mode -eq 'custom') {
        if (!$profile.reset.custom_cmd) { throw 'Missing reset.custom_cmd' }
        $rr = Invoke-CmdLine $profile.reset.custom_cmd $projectDirFull
        if ($rr.code) { throw "Custom reset exit $($rr.code)" }
        Set-Step 'reset' 'PASS' 'custom'
    } elseif ($Action -eq 'reset' -or (!$debugOnly -and !$deferOcd -and !$preview -and $doProbe -and (!$needReset -or $backend -eq 'openocd') -and $profile.reset.mode -notin 'none','custom')) {
        if ($backend -eq 'openocd') { $rr = Invoke-OpenOcd 'reset run' $probeInfo.identity }
        else { $rr = Invoke-Exe $wlink.path ($deviceArgs + @('reset','quit')) 60 }
        if ($rr.code) { throw "Reset failed: $($rr.text)" }
        Set-Step 'reset' 'PASS' $backend
    }
    . (Join-Path $PSScriptRoot 'lib\serial.ps1')
    if (!$missingTarget -and $channel -in 'tcp','udp','command') {
        $stage='monitor'
        Invoke-Monitor
    }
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
    foreach ($tempFile in $restoreTemps) { Remove-Item -LiteralPath $tempFile -Force -ErrorAction Continue }
    $resetStepOk = ($steps.Contains('reset') -and $steps['reset'].status -eq 'PASS')
    $serialOk = ($steps.Contains('serial') -and $steps['serial'].status -eq 'PASS')
    if ($resetStepOk) { $deviceState = 'reset requested successfully' }
    elseif ($resetViaSerial -and $serialOk) { $deviceState = 'reset triggered during serial capture' }
    elseif (!$doProbe -and !$resetViaSerial) { $deviceState = 'not accessed by programmer' }
    elseif ($steps.protection.status -eq 'BLOCKED') { $deviceState="Target identified, operation blocked ($($probeInfo.protection))" }
    elseif ($writeStarted -and $fatalError) { $deviceState = 'unknown after write; no automatic recovery' }
    elseif ($Action -eq 'isp-unprotect' -and $fatalError) { $deviceState = 'unprotect failed or unconfirmed; inspect device' }
    elseif (!$isIsp -or !$deviceState) { $deviceState = 'unconfirmed' }
    if ($steps.protection.status -ne 'BLOCKED' -and !$isIsp -and $fatalError -and !$writeStarted -and !$debugOnly -and $steps.probe.status -eq 'PASS' -and $profile.reset.recover_read_failure -eq $true -and $profile.reset.mode -ne 'none') {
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
    if ($debugOnly -and $fatalError -and $steps.Contains('probe') -and $steps['probe'].status -eq 'PASS' -and $probeInfo.identity) {
        $debugResetAfter = ($profile.debug -and ($profile.debug.reset_after -is [bool]) -and $profile.debug.reset_after)
        $recoverOp = if ($debugResetAfter) { 'reset run' } else { 'resume' }
        try {
            $cleanup = Invoke-OpenOcd $recoverOp $probeInfo.identity
            if ($cleanup.code) { throw 'Recovery failed' }
            $deviceState = "debug failed; $recoverOp requested"
        } catch { $deviceState = "debug failed; $recoverOp failed: $($_.Exception.Message)" }
    }
    if ($steps.debug.status -eq 'PASS') {
        $debugResetAfter = [bool]($steps.debug.data -and $steps.debug.data.reset_after)
        $deviceState = if ($debugResetAfter) { 'debug snapshot; reset run requested' } else { 'debug snapshot; resume requested' }
    }
    if ($stage -eq 'lock' -and $fatalError) {
        foreach ($lock in $locks) { $lock.ReleaseMutex(); $lock.Dispose() }
        exit 1
    }
    try { . (Join-Path $PSScriptRoot 'lib\report.ps1') }
    finally {
        if ($ispPromptFile) {
            $status = if ($exitCode -eq 0 -and !$fatalError) { 'completed' } else { 'failed' }
            Publish-IspStatus $status @{exit_code=$exitCode}
        }
        foreach ($lock in $locks) { $lock.ReleaseMutex(); $lock.Dispose() }
    }
    exit $exitCode
}
