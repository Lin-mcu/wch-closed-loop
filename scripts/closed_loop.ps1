#requires -Version 5.1
<#
wch-closed-loop generic closed-loop runner (WCH chips only, profile driven).

Steps (each enabled step is recorded in run.json; disabled steps are SKIPPED, not penalized):
  build            build.cmd in project dir (GCC/make dirs prepended to PATH), locate build.bin
  static_cppcheck  cppcheck on configured files (soft: missing cppcheck => SKIPPED degraded => verdict PARTIAL)
  static_analyzer  GCC -fanalyzer -Wall -Wextra -Werror on configured files
  probe            wlink status; probe_match must match the attached chip (mismatch => abort, never flash)
  backup           backup.mode=first: verify existing manifest backup for this UID or create one (chunked
                   full-flash dump + sha256 + manifest + restore command); failure aborts before flashing
  flash            wlink flash -e -a <flash_base> --chip <wlink_chip> <bin>   (or flash.custom_cmd)
  verify           chunked wlink dump + byte compare against bin               (or verify.custom_cmd / none)
  serial           reset + serial capture + built-in verifier or custom verifier (or serial.enabled=false)
                   Built-in reset (wlink reset quit) is passed as --trigger so the capture starts at boot and
                   the chip runs from firmware clock setup (wlink attach leaves CH32V208 at HSI-PLL 120 MHz).

Verdict / exit code:
  PASS (0)     every enabled step passed (disabled steps allowed; soft tool missing would be degraded)
  FAIL (1)     any enabled step failed or the run aborted
  ABORT (2)    usage/profile/setup error before any step could run (no report or report with fatal error)
  PARTIAL (3)  no failure, but an enabled step was skipped because an optional tool was missing (e.g. cppcheck)
  MANUAL (4)   no failure, a verifier returned MANUAL (human confirmation required, not an automatic PASS)

Outputs: <reports>/runs/<YYYYMMDD_HHMMSS>_<runid>/run.json, summary.md, run.log, env_report.json + step folders;
         <reports>/latest.json (pointer to the most recent run). All files are UTF-8 without BOM.
#>
param(
    [string]$ProfilePath = '',
    [string]$ProjectDir = '',
    [string]$ReportsDir = '',
    [string]$SerialPort = '',
    [switch]$SkipFlash,
    [switch]$SkipSerial,
    [switch]$SkipStatic
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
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
if (-not $profileFile) {
    if ($ProfilePath) { Stop-Usage ("profile not found: " + $ProfilePath) }
    $where = if ($ProjectDir) { $ProjectDir } else { (Get-Location).Path }
    Stop-Usage ("no profile found under " + $where + " (expected wch-loop.profile.json; create one from assets\profile_template.json or pass -ProfilePath)")
}
try { $profile = Read-JsonFile $profileFile } catch { Stop-Usage ("profile is not valid JSON: " + $profileFile + " :: " + $_.Exception.Message) }
if (-not $profile) { Stop-Usage ("profile is empty or unreadable: " + $profileFile) }

# basic validation (explicit property access works for PSCustomObject; missing properties return $null)
if ($null -eq $profile.vendor) { Stop-Usage 'profile.vendor is missing (must be wch)' }
if ("$($profile.vendor)".ToLowerInvariant() -ne 'wch') { Stop-Usage ("profile.vendor must be 'wch': only WCH chips are supported, got '" + $profile.vendor + "'") }
if ("$($profile.schema_version)" -ne '1') { Stop-Usage ("unsupported profile schema_version: " + $profile.schema_version + " (this skill supports schema_version 1)") }
if (-not $profile.name) { Stop-Usage 'profile.name is missing' }
if (-not $profile.build -or -not $profile.build.cmd) { Stop-Usage 'profile.build.cmd is missing' }
if (-not $profile.build.bin) { Stop-Usage 'profile.build.bin is missing' }
if (-not $profile.chip -or -not $profile.chip.probe_match) { Stop-Usage 'profile.chip.probe_match is missing' }
if (-not $profile.chip.wlink_chip) { Stop-Usage 'profile.chip.wlink_chip is missing' }
$flashBase = 0
try { $flashBase = Convert-HexOrIntToInt64 $profile.chip.flash_base } catch { Stop-Usage 'profile.chip.flash_base is not a valid address' }
if ($flashBase -le 0) { Stop-Usage 'profile.chip.flash_base is missing or invalid' }
$flashBaseHex = ('0x{0:x8}' -f $flashBase)

# project dir
$profileDir = Split-Path -Parent $profileFile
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

function Invoke-CmdLine([string]$cmdLine, [string]$cwd, [string[]]$pathDirs) {
    $prevPath = $env:PATH
    if ($pathDirs) { [void](Add-EnvPathPrefix $pathDirs) }
    Push-Location -LiteralPath $cwd
    try {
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

# tool discovery (same logic as doctor.ps1)
$wlink = Find-Wlink
$gcc = Find-Gcc
$make = Find-Make
$cppcheck = Find-Cppcheck
$python = Find-Python
$wlinkPath = if ($wlink) { $wlink.path } else { $null }

Log ("=== wch-closed-loop " + $skillVersion + " | profile=" + $profile.name + " | run=" + $stamp + "_" + $runId + " ===")
Log ("project=" + $projectDirFull)
Log ("profile=" + $profileFile)
Log ("reports=" + $reportsRoot)

$backupInfo = $null
$envReportPath = $null

try {
    # -------------------------------------------------------------- env snapshot (host only, never attaches)
    $envReportPath = Join-Path $runDir 'env_report.json'
    $doctorPs1 = Join-Path $skillRoot 'scripts\doctor.ps1'
    $psExe = (Get-Process -Id $PID).Path
    if ($psExe -and (Test-Path -LiteralPath $doctorPs1)) {
        [void](Invoke-Exe -Exe $psExe -Arguments @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $doctorPs1, '-Quiet', '-JsonPath', $envReportPath) -TimeoutSec 120)
    }

    # -------------------------------------------------------------- 1. build
    Log '--- build ---'
    $gccDir = if ($gcc) { $gcc.dir } else { $null }
    $makeDir = if ($make) { $make.dir } else { $null }
    if (-not $gcc) { Log 'WARN: WCH RISC-V GCC not found by doctor; build depends on the project toolchain being on PATH' }
    if (-not $make) { Log 'WARN: GNU make not found by doctor; build depends on the project build command being available' }
    $buildCmd = "$($profile.build.cmd)"
    $br = Invoke-CmdLine -cmdLine $buildCmd -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
    $buildLog = @("cmd: $buildCmd", "cwd: $projectDirFull", "exit: $($br.code)", '') + $br.lines
    Write-Utf8Lines (Join-Path $runDir 'build\build.log') $buildLog
    $binRel = "$($profile.build.bin)"
    $binCand = if ([IO.Path]::IsPathRooted($binRel)) { $binRel } else { Join-Path $projectDirFull $binRel }
    $binFull = $null
    if (Test-Path -LiteralPath $binCand -PathType Leaf) { $binFull = (Resolve-Path -LiteralPath $binCand).Path }
    elseif ($binRel -match '[\*\?]') {
        $hit = Resolve-Path -Path $binCand -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { $binFull = $hit.Path }
    }
    if ($br.code -ne 0 -or -not $binFull) {
        $why = if ($br.code -ne 0) { "build command exit code $($br.code)" } else { "build output not found: $binRel" }
        $tail = (($br.lines | Select-Object -Last 4) -join ' | ')
        Set-Step 'build' 'FAIL' ($why + ' ; ' + $tail) $false @{ cmd = $buildCmd; exit = $br.code; bin = $binRel; log = 'build\build.log' }
        throw 'build failed'
    }
    $binBytes = Get-FileSize $binFull
    $binSha = Get-Sha256 $binFull
    if ($binBytes -le 0) {
        Set-Step 'build' 'FAIL' ("build output is empty: " + $binFull) $false @{ cmd = $buildCmd; exit = $br.code; log = 'build\build.log' }
        throw 'build output empty'
    }
    Set-Step 'build' 'PASS' ("exit 0 ; bin=" + $binFull + " (" + $binBytes + " B, sha256 " + $binSha.Substring(0, 16) + "...)") $false @{
        cmd = $buildCmd; exit = $br.code; bin = $binFull; bin_bytes = $binBytes; bin_sha256 = $binSha; log = 'build\build.log'
    }

    # -------------------------------------------------------------- 2. static: cppcheck
    Log '--- static analysis ---'
    $cppCfg = if ($profile.static) { $profile.static.cppcheck } else { $null }
    $cppEnabled = ($null -ne $cppCfg) -and ("$($cppCfg.enabled)" -ne 'false')
    if ($SkipStatic) {
        Set-Step 'static_cppcheck' 'SKIPPED' 'disabled (-SkipStatic)' $false @{ enabled = $false; reason = 'skip switch' }
    } elseif (-not $cppEnabled) {
        Set-Step 'static_cppcheck' 'SKIPPED' 'not configured in profile (static.cppcheck.enabled=false or missing)' $false @{ enabled = $false }
    } elseif (-not $cppcheck) {
        Set-Step 'static_cppcheck' 'SKIPPED' 'cppcheck.exe not found; run doctor.ps1 -Fix (winget Cppcheck.Cppcheck)' $true @{ enabled = $true; reason = 'tool missing' }
    } else {
        $argv = New-Object System.Collections.ArrayList
        [void]$argv.Add('--enable=' + $(if ($cppCfg.enable) { "$($cppCfg.enable)" } else { 'warning,performance,portability' }))
        [void]$argv.Add('--std=' + $(if ($cppCfg.std) { "$($cppCfg.std)" } else { 'c99' }))
        [void]$argv.Add('--language=c')
        [void]$argv.Add('--inline-suppr')
        [void]$argv.Add('--template={file}:{line}:{column}: {severity}: {message} [{id}]')
        $suppress = if ($cppCfg.suppress) { @($cppCfg.suppress) } else { @('missingIncludeSystem', 'unusedFunction', 'constParameterPointer') }
        foreach ($s in $suppress) { if ("$s" -ne '') { [void]$argv.Add('--suppress=' + "$s") } }
        if ($cppCfg.defines) { foreach ($d in @($cppCfg.defines)) { if ("$d" -ne '') { [void]$argv.Add('-D' + "$d") } } }
        if ($cppCfg.includes) { foreach ($i in @($cppCfg.includes)) { if ("$i" -ne '') { [void]$argv.Add('-I' + "$i") } } }
        $files = @($cppCfg.files)
        foreach ($f in $files) { [void]$argv.Add("$f") }
        $cr = Invoke-Exe -Exe $cppcheck.path -Arguments @($argv) -TimeoutSec 900 -WorkingDirectory $projectDirFull
        $findings = @($cr.lines | Where-Object { $_ -match ':\d+:\d+: (error|warning|style|performance|portability|information):' })
        $logLines = @(("tool: " + $cppcheck.version + " @ " + $cppcheck.path), ("args: " + ($argv -join ' ')), ("exit: " + $cr.code), '') + $cr.lines
        Write-Utf8Lines (Join-Path $runDir 'static\cppcheck.log') $logLines
        if ($cr.code -eq 0 -and $findings.Count -eq 0) {
            Set-Step 'static_cppcheck' 'PASS' ("0 findings (" + $files.Count + " file(s))") $false @{ tool = $cppcheck.version; exit = $cr.code; findings = 0; files = $files; log = 'static\cppcheck.log' }
        } else {
            $first = if ($findings.Count -gt 0) { ($findings | Select-Object -First 2) -join ' | ' } else { ($cr.lines | Select-Object -Last 3) -join ' | ' }
            Set-Step 'static_cppcheck' 'FAIL' ("exit " + $cr.code + " ; findings=" + $findings.Count + " ; " + $first) $false @{ tool = $cppcheck.version; exit = $cr.code; findings = $findings; log = 'static\cppcheck.log' }
            throw 'cppcheck findings'
        }
    }

    # -------------------------------------------------------------- 3. static: GCC -fanalyzer
    $anaCfg = if ($profile.static) { $profile.static.analyzer } else { $null }
    $anaEnabled = ($null -ne $anaCfg) -and ("$($anaCfg.enabled)" -ne 'false')
    if ($SkipStatic) {
        Set-Step 'static_analyzer' 'SKIPPED' 'disabled (-SkipStatic)' $false @{ enabled = $false; reason = 'skip switch' }
    } elseif (-not $anaEnabled) {
        Set-Step 'static_analyzer' 'SKIPPED' 'not configured in profile (static.analyzer.enabled=false or missing)' $false @{ enabled = $false }
    } elseif (-not $gcc) {
        Set-Step 'static_analyzer' 'SKIPPED' 'WCH RISC-V GCC not found; run doctor.ps1 -Fix' $true @{ enabled = $true; reason = 'tool missing' }
    } else {
        $anaLines = New-Object System.Collections.ArrayList
        [void]$anaLines.Add("tool: $($gcc.version) @ $($gcc.path)")
        $anaFiles = @($anaCfg.files)
        $allOk = $true
        $idx = 0
        foreach ($f in $anaFiles) {
            $idx++
            $aArgs = New-Object System.Collections.ArrayList
            if ($anaCfg.flags) { foreach ($fl in @($anaCfg.flags)) { if ("$fl" -ne '') { [void]$aArgs.Add("$fl") } } }
            [void]$aArgs.Add('-std=' + $(if ($anaCfg.std) { "$($anaCfg.std)" } else { 'gnu99' }))
            if ($anaCfg.defines) { foreach ($d in @($anaCfg.defines)) { if ("$d" -ne '') { [void]$aArgs.Add('-D' + "$d") } } }
            if ($anaCfg.includes) { foreach ($i in @($anaCfg.includes)) { if ("$i" -ne '') { [void]$aArgs.Add('-I' + "$i") } } }
            $objFile = Join-Path $runDir ("static\analyzer_" + $idx + ".o")
            foreach ($extra in @('-Wall', '-Wextra', '-Werror', '-fanalyzer', '-c', "$f", '-o', $objFile)) { [void]$aArgs.Add($extra) }
            $ar = Invoke-Exe -Exe $gcc.path -Arguments @($aArgs) -TimeoutSec 600 -WorkingDirectory $projectDirFull
            [void]$anaLines.Add("--- file: $f (exit $($ar.code)) ---")
            foreach ($l in $ar.lines) { [void]$anaLines.Add($l) }
            if (Test-Path -LiteralPath $objFile) { Remove-Item -LiteralPath $objFile -Force -ErrorAction SilentlyContinue }
            if ($ar.code -ne 0) { $allOk = $false }
        }
        Write-Utf8Lines (Join-Path $runDir 'static\analyzer.log') @($anaLines)
        if ($allOk) {
            Set-Step 'static_analyzer' 'PASS' ("0 diagnostics (" + $anaFiles.Count + " file(s), -Wall -Wextra -Werror -fanalyzer)") $false @{ tool = $gcc.version; files = $anaFiles; log = 'static\analyzer.log' }
        } else {
            $tail = (($anaLines | Select-Object -Last 4) -join ' | ')
            Set-Step 'static_analyzer' 'FAIL' ('gcc -fanalyzer reported errors: ' + $tail) $false @{ tool = $gcc.version; files = $anaFiles; log = 'static\analyzer.log' }
            throw 'static analyzer errors'
        }
    }

    # -------------------------------------------------------------- 4. probe (wlink status)
    $probeInfo = $null
    if ($SkipFlash) {
        Set-Step 'probe' 'SKIPPED' 'disabled (-SkipFlash)' $false @{ enabled = $false; reason = 'skip switch' }
    } elseif (-not $wlink) {
        Set-Step 'probe' 'FAIL' 'wlink.exe not found (re-extract the skill zip or set WLINK_PATH)' $false @{ enabled = $true }
        throw 'wlink missing'
    } else {
        Log '--- probe (wlink status) ---'
        $st = Invoke-Exe -Exe $wlink.path -Arguments @('status') -TimeoutSec 60
        Write-Utf8Lines (Join-Path $runDir 'flash\probe.log') @(("wlink: " + $wlink.version + " @ " + $wlink.path), ("exit: " + $st.code), '') + $st.lines
        $chipLine = ($st.lines | Where-Object { $_ -match 'Attached chip:' } | Select-Object -First 1)
        if ($chipLine -and $chipLine -match 'Attached chip:\s*(.+)$') { $chipLine = $Matches[1].Trim() } else { $chipLine = $null }
        if (-not $chipLine) {
            $tail = (($st.lines | Select-Object -Last 3) -join ' | ')
            Set-Step 'probe' 'FAIL' ('wlink status did not report an attached chip: ' + $tail) $false @{ exit = $st.code; log = 'flash\probe.log' }
            throw 'probe failed'
        }
        $esigText = ($st.lines | Where-Object { $_ -match 'Chip ESIG:' } | Select-Object -First 1)
        $flashKb = $null; $uid = $null
        if ($esigText -and $esigText -match 'FlashSize\((\d+)\s*KB\)') { $flashKb = [int]$Matches[1] }
        if ($esigText -and $esigText -match 'UID\(([^)]+)\)') { $uid = $Matches[1].Trim() }
        $protText = ($st.lines | Where-Object { $_ -match 'Flash protected:' } | Select-Object -First 1)
        $flashProtected = $null
        if ($protText -and $protText -match 'Flash protected:\s*(\w+)') { $flashProtected = $Matches[1] }
        $chipId = $null
        if ($chipLine -match 'ChipID:\s*(0x[0-9a-fA-F]+)') { $chipId = $Matches[1] }
        $probeMatch = "$($profile.chip.probe_match)"
        if ($chipLine -notmatch $probeMatch) {
            Set-Step 'probe' 'FAIL' ("chip mismatch: expected /" + $probeMatch + "/ but probe reported: " + $chipLine + " ; refusing to flash") $false @{ expected = $probeMatch; chip = $chipLine; exit = $st.code; log = 'flash\probe.log' }
            throw 'chip mismatch'
        }
        $probeInfo = @{ chip_line = $chipLine; chip = $chipLine; chipid = $chipId; flash_kb = $flashKb; uid = $uid; flash_protected = $flashProtected; wlink_version = $wlink.version }
        Set-Step 'probe' 'PASS' ("chip: " + $chipLine + $(if ($uid) { " ; UID " + $uid } else { '' }) + $(if ($flashKb) { " ; FlashSize " + $flashKb + "KB" } else { '' }) + $(if ($flashProtected) { " ; protected=" + $flashProtected } else { '' })) $false $probeInfo
    }

    # -------------------------------------------------------------- 5. backup gate (before any erase flash)
    $erase = $true
    if ($profile.flash -and ($null -ne $profile.flash.erase)) { $erase = ("$($profile.flash.erase)" -ne 'false') }
    $backupMode = if ($profile.backup -and $profile.backup.mode) { "$($profile.backup.mode)" } else { 'first' }
    if ($SkipFlash) {
        Set-Step 'backup' 'SKIPPED' 'disabled (skip flash)' $false @{ enabled = $false; reason = 'skip switch' }
    } elseif (-not $erase) {
        Set-Step 'backup' 'SKIPPED' 'not needed (flash.erase=false)' $false @{ enabled = $false; reason = 'erase disabled' }
    } elseif ($backupMode -eq 'off') {
        Set-Step 'backup' 'SKIPPED' 'disabled by profile (backup.mode=off)' $false @{ enabled = $false; reason = 'mode off' }
    } else {
        Log '--- backup gate ---'
        $uidRaw = if ($probeInfo.uid) { "$($probeInfo.uid)" } else { '' }
        $uidSafe = if ($uidRaw) { ($uidRaw -replace '[^A-Za-z0-9_.-]', '_') } else { 'uid_unknown_' + ($probeInfo.chipid -replace '[^A-Za-z0-9_.-]', '_') }
        $backupRoot = if ($profile.backup -and $profile.backup.dir) {
            $bd = "$($profile.backup.dir)"
            if (-not [IO.Path]::IsPathRooted($bd)) { $bd = Join-Path $projectDirFull $bd }
            $bd
        } else { Join-Path $dataRoot 'backups' }
        $uidDir = Join-Path $backupRoot $uidSafe
        if (-not (Test-Path -LiteralPath $uidDir)) { New-Item -ItemType Directory -Force -Path $uidDir | Out-Null }
        $manifestPath = Join-Path $uidDir 'manifest.json'
        $backupSize = 0
        if ($profile.backup -and $profile.backup.size_bytes) { $backupSize = [int64]$profile.backup.size_bytes }
        elseif ($probeInfo.flash_kb) { $backupSize = [int64]$probeInfo.flash_kb * 1024 }
        elseif ($profile.chip.flash_size_bytes) { $backupSize = [int64]$profile.chip.flash_size_bytes }
        $chunkBytes = if ($profile.backup -and $profile.backup.chunk_bytes) { [int]$profile.backup.chunk_bytes } else { 32768 }
        if ($backupSize -le 0) {
            Set-Step 'backup' 'FAIL' 'cannot determine backup size (probe FlashSize, backup.size_bytes and chip.flash_size_bytes are all missing)' $false @{ enabled = $true }
            throw 'backup size unknown'
        }
        $existing = $null
        $entries = @()
        if (Test-Path -LiteralPath $manifestPath) {
            try {
                $mf = Read-JsonFile $manifestPath
                if ($mf -and $mf.entries) { $entries = @($mf.entries) }
                foreach ($e in $entries) {
                    if ($null -eq $e) { continue }
                    $ebase = 0
                    try { $ebase = Convert-HexOrIntToInt64 $e.base } catch { continue }
                    if ($ebase -ne $flashBase) { continue }
                    if ([int64]$e.size -ne $backupSize) { continue }
                    $fp = Join-Path $uidDir "$($e.file)"
                    if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { continue }
                    $actualSha = Get-Sha256 $fp
                    if ($actualSha -eq "$($e.sha256)") { $existing = $e; break }
                }
            } catch { Log ("WARN: existing manifest is unreadable and will be rebuilt: " + $_.Exception.Message) }
        }
        if ($existing) {
            $fp = Join-Path $uidDir "$($existing.file)"
            $restoreCmd = "& '$($wlink.path)' flash -e -a $flashBaseHex --chip $($profile.chip.wlink_chip) '$fp'"
            $backupInfo = @{ source = 'existing'; file = $fp; size = $backupSize; sha256 = "$($existing.sha256)"; uid = $uidRaw; manifest = $manifestPath; restore_cmd = $restoreCmd; base = $flashBaseHex }
            Set-Step 'backup' 'PASS' ("existing backup verified: " + $fp + " (UID " + $uidRaw + ", " + $backupSize + " B, sha256 ok)") $false $backupInfo
        } else {
            $fileName = $stamp + '_' + $backupSize + '_' + $flashBaseHex + '.bin'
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
                    $dr = Invoke-Exe -Exe $wlink.path -Arguments @('dump', $addrHex, "$len", '-o', $chunkFile) -TimeoutSec 180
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
            $restoreCmd = "& '$($wlink.path)' flash -e -a $flashBaseHex --chip $($profile.chip.wlink_chip) '$finalPath'"
            $entry = [ordered]@{
                file = $fileName; base = $flashBaseHex; size = $bSize; chunk_bytes = $chunkBytes; sha256 = $bSha
                uid = $uidRaw; chip = $probeInfo.chip_line; chipid = $probeInfo.chipid
                created_local = (Get-IsoLocal); created_utc = (Get-UtcStamp); wlink_version = $wlink.version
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

    # -------------------------------------------------------------- 6. flash
    if ($SkipFlash) {
        Set-Step 'flash' 'SKIPPED' 'disabled (-SkipFlash)' $false @{ enabled = $false; reason = 'skip switch' }
    } else {
        Log '--- flash ---'
        $customFlash = if ($profile.flash) { "$($profile.flash.custom_cmd)" } else { '' }
        if ($customFlash) {
            $env:WCH_LOOP_BIN = $binFull
            $fr = Invoke-CmdLine -cmdLine $customFlash -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
            Write-Utf8Lines (Join-Path $runDir 'flash\flash.log') @("custom_cmd: $customFlash", "exit: $($fr.code)", '') + $fr.lines
            if ($fr.code -eq 0) {
                Set-Step 'flash' 'PASS' ("custom flash command exit 0: " + $customFlash) $false @{ custom = $true; cmd = $customFlash; exit = $fr.code; log = 'flash\flash.log' }
            } else {
                Set-Step 'flash' 'FAIL' ("custom flash command exit $($fr.code): " + (($fr.lines | Select-Object -Last 3) -join ' | ')) $false @{ custom = $true; cmd = $customFlash; exit = $fr.code; log = 'flash\flash.log' }
                throw 'flash failed'
            }
        } else {
            $fArgs = @('flash')
            if ($erase) { $fArgs += '-e' }
            $fArgs += @('-a', $flashBaseHex, '--chip', "$($profile.chip.wlink_chip)", $binFull)
            $fr = Invoke-Exe -Exe $wlink.path -Arguments $fArgs -TimeoutSec 600
            Write-Utf8Lines (Join-Path $runDir 'flash\flash.log') @(("wlink: " + $wlink.version + " @ " + $wlink.path), ("args: " + ($fArgs -join ' ')), ("exit: " + $fr.code), '') + $fr.lines
            if ($fr.code -eq 0) {
                $lastLine = ($fr.lines | Select-Object -Last 1)
                Set-Step 'flash' 'PASS' ("wlink flash exit 0 (" + $lastLine + ")") $false @{ exit = $fr.code; args = $fArgs; log = 'flash\flash.log' }
            } else {
                Set-Step 'flash' 'FAIL' ("wlink flash exit $($fr.code): " + (($fr.lines | Select-Object -Last 3) -join ' | ')) $false @{ exit = $fr.code; args = $fArgs; log = 'flash\flash.log' }
                throw 'flash failed'
            }
        }
    }

    # -------------------------------------------------------------- 7. verify (dump compare / custom / none)
    if ($SkipFlash) {
        Set-Step 'verify' 'SKIPPED' 'disabled (-SkipFlash)' $false @{ enabled = $false; reason = 'skip switch' }
    } else {
        Log '--- verify ---'
        $verifyMode = if ($profile.verify -and $profile.verify.mode) { "$($profile.verify.mode)" } else { 'dump_compare' }
        $customVerify = if ($profile.verify) { "$($profile.verify.custom_cmd)" } else { '' }
        if ($customVerify) {
            $env:WCH_LOOP_BIN = $binFull
            $vr = Invoke-CmdLine -cmdLine $customVerify -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
            Write-Utf8Lines (Join-Path $runDir 'flash\verify.log') @("custom_cmd: $customVerify", "exit: $($vr.code)", '') + $vr.lines
            if ($vr.code -eq 0) {
                Set-Step 'verify' 'PASS' ("custom verify command exit 0: " + $customVerify) $false @{ custom = $true; cmd = $customVerify; exit = $vr.code; log = 'flash\verify.log' }
            } else {
                Set-Step 'verify' 'FAIL' ("custom verify command exit $($vr.code): " + (($vr.lines | Select-Object -Last 3) -join ' | ')) $false @{ custom = $true; cmd = $customVerify; exit = $vr.code; log = 'flash\verify.log' }
                throw 'verify failed'
            }
        } elseif ($verifyMode -eq 'none') {
            Set-Step 'verify' 'SKIPPED' 'disabled by profile (verify.mode=none)' $false @{ enabled = $false; reason = 'mode none' }
        } else {
            if (-not $wlink) {
                Set-Step 'verify' 'FAIL' 'wlink.exe not found; cannot read back flash' $false @{ enabled = $true }
                throw 'wlink missing'
            }
            $vLog = New-Object System.Collections.ArrayList
            [void]$vLog.Add("bin: $binFull ($binBytes B, sha256 $binSha)")
            $dumpPath = Join-Path $runDir 'flash\verify_dump.bin'
            $vfs = [IO.File]::Open($dumpPath, [IO.FileMode]::Create, [IO.FileAccess]::Write)
            try {
                $off = [int64]0
                while ($off -lt $binBytes) {
                    $len = [int64][Math]::Min([int64]$chunkBytes, ($binBytes - $off))
                    $addr = $flashBase + $off
                    $addrHex = ('0x{0:x8}' -f $addr)
                    $chunkFile = Join-Path $runDir ("flash\verify_chunk_{0}.bin" -f $off)
                    if (Test-Path -LiteralPath $chunkFile) { Remove-Item -LiteralPath $chunkFile -Force }
                    $dr = Invoke-Exe -Exe $wlink.path -Arguments @('dump', $addrHex, "$len", '-o', $chunkFile) -TimeoutSec 180
                    [void]$vLog.Add("dump $addrHex $len -> exit $($dr.code)")
                    $got = Get-FileSize $chunkFile
                    if ($dr.code -ne 0 -or $got -ne $len) { throw ("readback dump failed at $addrHex (wanted $len B, got $got B, exit $($dr.code)): " + (($dr.lines | Select-Object -Last 2) -join ' | ')) }
                    $bytes = [IO.File]::ReadAllBytes($chunkFile)
                    $vfs.Write($bytes, 0, $bytes.Length)
                    Remove-Item -LiteralPath $chunkFile -Force -ErrorAction SilentlyContinue
                    $off += $len
                }
            } catch {
                $vfs.Close()
                Write-Utf8Lines (Join-Path $runDir 'flash\verify.log') @($vLog)
                Set-Step 'verify' 'FAIL' ("readback failed: " + $_.Exception.Message) $false @{ enabled = $true; log = 'flash\verify.log' }
                throw 'verify failed'
            }
            $vfs.Close()
            $srcBytes = [IO.File]::ReadAllBytes($binFull)
            $dstBytes = [IO.File]::ReadAllBytes($dumpPath)
            $diff = [Math]::Abs($srcBytes.Length - $dstBytes.Length)
            $minLen = [Math]::Min($srcBytes.Length, $dstBytes.Length)
            for ($i = 0; $i -lt $minLen; $i++) { if ($srcBytes[$i] -ne $dstBytes[$i]) { $diff++ } }
            $dumpSha = Get-Sha256 $dumpPath
            [void]$vLog.Add("dumped: $($dstBytes.Length) B, sha256 $dumpSha")
            [void]$vLog.Add("diffBytes: $diff")
            Write-Utf8Lines (Join-Path $runDir 'flash\verify.log') @($vLog)
            if ($diff -eq 0) {
                Set-Step 'verify' 'PASS' ("readback matches bin: bytes=$binBytes diffBytes=0 sha256=" + $dumpSha.Substring(0, 16) + "...") $false @{ bytes = $binBytes; diff_bytes = 0; dumped_sha256 = $dumpSha; log = 'flash\verify.log' }
            } else {
                Set-Step 'verify' 'FAIL' ("readback differs from bin: bytes=$binBytes diffBytes=$diff") $false @{ bytes = $binBytes; diff_bytes = $diff; dumped_sha256 = $dumpSha; log = 'flash\verify.log' }
                throw 'verify mismatch'
            }
        }
    }

    # -------------------------------------------------------------- 8. reset + serial verification
    if ($SkipSerial) {
        Set-Step 'serial' 'SKIPPED' 'disabled (-SkipSerial)' $false @{ enabled = $false; reason = 'skip switch' }
    } elseif (-not $profile.serial -or ("$($profile.serial.enabled)" -eq 'false')) {
        Set-Step 'serial' 'SKIPPED' 'not configured in profile (serial.enabled=false or missing)' $false @{ enabled = $false }
    } else {
        Log '--- serial verification ---'
        $serialOut = Join-Path $runDir 'serial'
        $verifierKind = if ($profile.serial.verifier) { "$($profile.serial.verifier)" } else { 'builtin_serial' }
        $baud = if ($profile.serial.baud) { [int]$profile.serial.baud } else { 115200 }
        $seconds = if ($profile.serial.seconds) { [double]$profile.serial.seconds } else { 6.5 }
        $resetMode = if ($profile.reset -and $profile.reset.mode) { "$($profile.reset.mode)" } else { 'wlink_reset_quit' }
        $resetCustom = if ($profile.reset) { "$($profile.reset.custom_cmd)" } else { '' }
        $resetNote = ''
        $triggerCmd = $null

        if ($verifierKind -eq 'none') {
            Set-Step 'serial' 'SKIPPED' 'disabled by profile (serial.verifier=none)' $false @{ enabled = $false; reason = 'verifier none' }
        } elseif (-not $python) {
            Set-Step 'serial' 'SKIPPED' 'Python 3 not found; run doctor.ps1 -Fix' $true @{ enabled = $true; reason = 'tool missing' }
        } else {
            $port = if ($SerialPort) { $SerialPort } elseif ($profile.serial.port) { "$($profile.serial.port)" } else { 'auto' }
            if ($port -eq 'auto') {
                $ports = Get-SerialPorts $python.path
                $ch340 = @()
                if ($ports) { $ch340 = @($ports | Where-Object { $_.vid -eq '1A86' -and $_.pid -eq '7523' }) }
                if ($ch340.Count -eq 1) { $port = $ch340[0].device }
                else {
                    $cand = if ($ports) { (@($ports) | ForEach-Object { $_.device + ':' + $_.description + $(if ($_.vid) { ' [' + $_.vid + ':' + $_.pid + ']' } else { '' }) }) -join ' ; ' } else { 'none' }
                    Set-Step 'serial' 'FAIL' ("serial.port is 'auto' but no unique CH340 port was found; candidates: " + $cand + " ; set serial.port in the profile or pass -SerialPort") $false @{ enabled = $true; port = 'auto' }
                    throw 'serial port'
                }
            }

            if ([string]::IsNullOrEmpty($verifierKind) -or $verifierKind -eq 'builtin_serial') {
                $builtin = Join-Path $skillRoot 'scripts\serial_acceptance.py'
                $exp = if ($profile.serial.expect) { $profile.serial.expect } else { $null }
                $ledP = if ($exp -and $exp.led_period_ms) { [int]$exp.led_period_ms } else { 500 }
                $dataP = if ($exp -and $exp.data_period_ms) { [int]$exp.data_period_ms } else { 1000 }
                $minData = if ($exp -and $exp.min_data) { [int]$exp.min_data } else { 2 }
                if ($resetMode -eq 'wlink_reset_quit') {
                    if ($wlink) { $triggerCmd = '"' + $wlink.path + '" reset quit'; $resetNote = 'trigger: wlink reset quit (passed to verifier)' }
                    else { Set-Step 'serial' 'FAIL' 'reset.mode=wlink_reset_quit but wlink.exe was not found' $false @{ enabled = $true }; throw 'wlink missing for reset' }
                } elseif ($resetMode -eq 'custom') {
                    if (-not $resetCustom) { Set-Step 'serial' 'FAIL' 'reset.mode=custom but reset.custom_cmd is empty' $false @{ enabled = $true }; throw 'reset custom missing' }
                    $rr = Invoke-CmdLine -cmdLine $resetCustom -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
                    $resetNote = "custom reset exit $($rr.code)"
                    if ($rr.code -ne 0) { Set-Step 'serial' 'FAIL' ("custom reset command failed (exit $($rr.code)): " + (($rr.lines | Select-Object -Last 2) -join ' | ')) $false @{ enabled = $true; port = $port }; throw 'reset failed' }
                } else { $resetNote = 'reset.mode=none' }
                $argv = @($builtin, '--port', $port, '--baud', "$baud", '--seconds', "$seconds", '--out-dir', $serialOut,
                    '--led-period-ms', "$ledP", '--data-period-ms', "$dataP", '--min-data', "$minData")
                if ($triggerCmd) { $argv += @('--trigger', $triggerCmd) }
                $sr = Invoke-Exe -Exe $python.path -Arguments $argv -TimeoutSec ([int]($seconds + 90))
                Write-Utf8Lines (Join-Path $runDir 'serial\verifier.log') @(("verifier: " + $builtin + " (builtin_serial)"), ("port: $port baud: $baud seconds: $seconds"), ("reset: " + $resetNote), ("exit: " + $sr.code), '') + $sr.lines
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
                    $rr = Invoke-Exe -Exe $wlink.path -Arguments @('reset', 'quit') -TimeoutSec 60
                    $resetNote = "wlink reset quit exit $($rr.code)"
                    if ($rr.code -ne 0) { Set-Step 'serial' 'FAIL' ("wlink reset quit failed (exit $($rr.code)): " + (($rr.lines | Select-Object -Last 2) -join ' | ')) $false @{ enabled = $true; port = $port }; throw 'reset failed' }
                } elseif ($resetMode -eq 'custom') {
                    if (-not $resetCustom) { Set-Step 'serial' 'FAIL' 'reset.mode=custom but reset.custom_cmd is empty' $false @{ enabled = $true }; throw 'reset custom missing' }
                    $rr = Invoke-CmdLine -cmdLine $resetCustom -cwd $projectDirFull -pathDirs @($gccDir, $makeDir)
                    $resetNote = "custom reset exit $($rr.code)"
                    if ($rr.code -ne 0) { Set-Step 'serial' 'FAIL' ("custom reset command failed (exit $($rr.code)): " + (($rr.lines | Select-Object -Last 2) -join ' | ')) $false @{ enabled = $true; port = $port }; throw 'reset failed' }
                } else { $resetNote = 'reset.mode=none' }
                $env:WCH_LOOP_RUN_DIR = $runDir
                $env:WCH_LOOP_PROJECT_DIR = $projectDirFull
                $env:WCH_LOOP_WLINK = if ($wlink) { $wlink.path } else { '' }
                $argv = @($cv, '--port', $port, '--baud', "$baud", '--seconds', "$seconds", '--out-dir', $serialOut)
                if ($profile.serial.custom_args) { foreach ($a in @($profile.serial.custom_args)) { if ($null -ne $a -and "$a" -ne '') { $argv += "$a" } } }
                $sr = Invoke-Exe -Exe $python.path -Arguments $argv -TimeoutSec ([int]($seconds + 180))
                Write-Utf8Lines (Join-Path $runDir 'serial\verifier.log') @(("verifier: " + $cv + " (custom)"), ("port: $port baud: $baud seconds: $seconds"), ("reset: " + $resetNote), ("exit: " + $sr.code), '') + $sr.lines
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
                Set-Step 'serial' 'FAIL' ("unknown serial.verifier: " + $verifierKind + " (expected builtin_serial, custom or none)") $false @{ enabled = $true }
                throw 'unknown verifier'
            }
        }
    }
}
catch {
    $fatalError = $_.Exception.Message
    Log ("ABORT/STOP: " + $fatalError)
}
finally {
    $sw.Stop()
    $finishedLocal = Get-IsoLocal
    $finishedUtc = Get-UtcStamp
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

    $gitInfo = Get-ProjectGitInfo $projectDirFull
    $result = [ordered]@{
        schema_version = 1
        kind           = 'closed_loop_run'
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
        profile        = [ordered]@{ name = "$($profile.name)"; path = $profileFile; sha256 = (Get-Sha256 $profileFile); schema_version = 1; vendor = "$($profile.vendor)" }
        project_dir    = $projectDirFull
        project_git    = @{ available = $gitInfo.available; commit = $gitInfo.commit; dirty = $gitInfo.dirty; branch = $gitInfo.branch }
        reports_dir    = $reportsRoot
        run_dir        = $runDir
        tools          = [ordered]@{ wlink = (Copy-ToolInfo $wlink); gcc = (Copy-ToolInfo $gcc); make = (Copy-ToolInfo $make); cppcheck = (Copy-ToolInfo $cppcheck); python = (Copy-ToolInfo $python) }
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
        $latest = [ordered]@{ schema_version = 1; run_id = $result.run_id; verdict = $verdict; exit_code = $exitCode; finished_local = $finishedLocal; duration_s = $result.duration_s; profile = "$($profile.name)"; project_dir = $projectDirFull; run_dir = $runDir; run_json = (Join-Path $runDir 'run.json'); summary_md = (Join-Path $runDir 'summary.md') }
        Write-JsonFile (Join-Path $reportsRoot 'latest.json') $latest
    } catch { }

    # summary.md (UTF-8 without BOM)
    $md = New-Object System.Collections.ArrayList
    [void]$md.Add('# Closed-loop run report: ' + $verdict)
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
    [void]$md.Add('|---|---|---|')
    foreach ($tn in @('gcc', 'make', 'cppcheck', 'python', 'wlink')) {
        $ti = $result.tools[$tn]
        if ($ti) { [void]$md.Add('| ' + $tn + ' | ' + ($ti.version -replace '\|', '/') + ' | `' + $ti.path + '` |') } else { [void]$md.Add('| ' + $tn + ' | (missing) | |') }
    }
    [void]$md.Add('')
    [void]$md.Add('## Steps')
    [void]$md.Add('')
    [void]$md.Add('| Step | Status | Details |')
    [void]$md.Add('|---|---|---|')
    foreach ($k in $steps.Keys) {
        $st = $steps[$k]
        $tag = $st.status
        if ($st.degraded) { $tag += ' (degraded)' }
        [void]$md.Add('| ' + $k + ' | ' + $tag + ' | ' + (("$($st.detail)") -replace '\|', '/') + ' |')
    }
    [void]$md.Add('')
    [void]$md.Add('## Key evidence')
    [void]$md.Add('')
    if ($steps.Contains('build') -and $steps['build'].data) { [void]$md.Add('- Firmware: `' + $steps['build'].data.bin + '` (' + $steps['build'].data.bin_bytes + ' B, sha256 `' + $steps['build'].data.bin_sha256 + '`)') }
    if ($steps.Contains('probe') -and $steps['probe'].data) { [void]$md.Add('- Chip: ' + $steps['probe'].data.chip_line + $(if ($steps['probe'].data.uid) { ', UID `' + $steps['probe'].data.uid + '`' } else { '' })) }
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
        } elseif ($ss.data -and $ss.data.verifier -eq 'custom') {
            [void]$md.Add('- Serial (custom verifier): ' + $ss.data.port + '@' + $ss.data.baud + ', ' + $ss.status)
        }
    }
    [void]$md.Add('')
    [void]$md.Add('## Problems')
    [void]$md.Add('')
    if ($problems.Count -gt 0) { foreach ($p in $problems) { [void]$md.Add('- ' + $p) } } else { [void]$md.Add('- None') }
    [void]$md.Add('')
    [void]$md.Add('## Artifacts')
    [void]$md.Add('')
    [void]$md.Add('- `run.json`, `run.log`, `summary.md`, `env_report.json`')
    [void]$md.Add('- `build\build.log`, `static\cppcheck.log`, `static\analyzer.log`, `flash\probe.log`, `flash\flash.log`, `flash\verify.log`, `flash\backup.log`, `serial\verifier.log`, `serial\capture.log`, `serial\acceptance.json` (files depend on enabled steps)')
    [void]$md.Add('')
    [void]$md.Add('## Next steps')
    [void]$md.Add('')
    if ($verdict -eq 'PASS') {
        [void]$md.Add('- Closed loop passed. Commit the project `wch-loop.profile.json` and `docs\wch-loop\board.md`; copy this summary to `docs\wch-loop\acceptance\` if an archive is needed.')
    } elseif ($verdict -eq 'PARTIAL') {
        [void]$md.Add('- An optional tool is missing and a step was degraded (for example, cppcheck). Run `scripts\doctor.ps1 -Fix`, then rerun the closed loop.')
    } elseif ($verdict -eq 'MANUAL') {
        [void]$md.Add('- The verifier requests manual confirmation. Confirm the result and update `docs\wch-loop\acceptance\`; this is not an automatic PASS.')
    } else {
        [void]$md.Add('- Resolve the problems and failed steps above. See `references\troubleshooting.md` for common causes such as serial output, chip mismatch, or backup failures.')
    }
    Write-Utf8Lines (Join-Path $runDir 'summary.md') @($md)

    Log ("=== RESULT: " + $verdict + " (exit " + $exitCode + ")  run_dir=" + $runDir + " ===")
    Log ("summary: " + (Join-Path $runDir 'summary.md'))
    exit $exitCode
}
