#requires -Version 5.1
<#
wch-closed-loop environment check (doctor).

  doctor.ps1                 read-only check, writes reports\env_report.json under the data root
  doctor.ps1 -Fix            auto-install allowed small tools (winget: Python, cppcheck, make; pip: pyserial),
                             extract a standalone WCH GCC archive when found (offline dir / WCH_GCC_ARCHIVE)
  doctor.ps1 -OfflineDir D   directory with offline packages (e.g. RISC-V Embedded GCC15.7z)
  doctor.ps1 -Hardware       also attach WCH-LinkE (wlink status) and read chip/UID; always ends with reset quit
  doctor.ps1 -Quiet          no human table (the JSON report is still written)
  doctor.ps1 -RequireTarget  exit 1 also when target items (probe / serial / chip) are missing

Exit codes: 0 = no host hard requirement missing; 1 = host hard requirement missing (or target with -RequireTarget).
After -Fix the check list is rebuilt; the JSON report contains "fixes" with every action that was attempted.
#>
param(
    [ValidateSet('all','build','check','serial','wlink','openocd','wchisp','base')]
    [string]$Task = 'all',
    [string]$ProfilePath,
    [string]$ProjectDir,
    [ValidateSet('power_on','manual','ready','auto')][string]$BootMode,
    [string]$IspZipUrl,
    [switch]$Fix,
    [switch]$Hardware,
    [string]$OfflineDir = '',
    [string]$JsonPath = '',
    [switch]$Quiet,
    [switch]$RequireTarget
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
Initialize-Utf8Console
. (Join-Path $PSScriptRoot 'lib\isp_tool.ps1')
$ispSettings=$null
if ($ProjectDir) { $projectDirFull=(Resolve-Path -LiteralPath $ProjectDir -ErrorAction Stop).Path }
if ($Task -eq 'wchisp' -and $ProfilePath) {
    if (!(Test-Path -LiteralPath $ProfilePath -PathType Leaf)) { throw "Missing profile: $ProfilePath" }
    $profile=Read-JsonFile $ProfilePath
    if (!$ProjectDir) {
        $projectDirFull=Split-Path -Parent (Resolve-Path -LiteralPath $ProfilePath).Path
        if ((Split-Path -Leaf $projectDirFull) -eq '.wch-loop') { $projectDirFull=Split-Path -Parent $projectDirFull }
    }
    . (Join-Path $PSScriptRoot 'lib\runtime.ps1')
    Import-LocalSettings
    $ispSettings=$profile.wchisp
    if (!$BootMode) { $BootMode=$ispSettings.boot_mode }
}

$dataRoot = Get-DataRoot
$script:OfflineDir = $OfflineDir
$script:InstallLogDir = Join-Path $dataRoot 'install_log'
$script:InstallLogPath = Join-Path $script:InstallLogDir ('install_' + (Get-LocalStamp) + '.log')
$script:FixLog = New-Object System.Collections.ArrayList

function Add-FixLog([string]$line) {
    [void]$script:FixLog.Add($line)
    try {
        if (-not (Test-Path -LiteralPath $script:InstallLogDir)) { New-Item -ItemType Directory -Force -Path $script:InstallLogDir | Out-Null }
        [IO.File]::AppendAllText($script:InstallLogPath, $line + "`r`n", $script:Utf8NoBom)
    } catch { }
}

function New-Check([string]$id, [string]$group, [string]$title, [string]$level, [string]$status, [string]$detail, [string]$remedy) {
    return @{ id = $id; group = $group; title = $title; level = $level; status = $status; detail = $detail; remedy = $remedy }
}

function Invoke-WingetInstall([string]$id) {
    $wg = Get-CommandPath 'winget.exe'
    if (-not $wg) { Add-FixLog ("[fix] winget not found; cannot auto-install " + $id); return $false }
    Add-FixLog ("[fix] winget install -e --id " + $id)
    $r = Invoke-Exe -Exe $wg -Arguments @('install', '-e', '--id', $id, '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -TimeoutSec 900
    Add-FixLog ("       exit=" + $r.code + " :: " + (($r.lines | Select-Object -Last 3) -join ' | '))
    return ($r.code -eq 0)
}

function Install-GccFromArchive {
    $archives = New-Object System.Collections.ArrayList
    $dirs = @()
    if ($script:OfflineDir) { $dirs += $script:OfflineDir }
    $offlineDefault = Join-Path (Get-DataRoot) 'offline'
    if (Test-Path -LiteralPath $offlineDefault) { $dirs += $offlineDefault }
    foreach ($d in $dirs) {
        if ($d -and (Test-Path -LiteralPath $d)) {
            Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in @('.7z', '.zip') -and $_.Name -match 'GCC' } | ForEach-Object { [void]$archives.Add($_.FullName) }
        }
    }
    if ($env:WCH_GCC_ARCHIVE -and (Test-Path -LiteralPath $env:WCH_GCC_ARCHIVE -PathType Leaf)) { [void]$archives.Add($env:WCH_GCC_ARCHIVE) }
    foreach ($g in @(
        'D:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*.7z',
        'C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*.7z',
        'D:\MounRiver\*\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*.7z'
    )) { Get-ChildItem -Path $g -ErrorAction SilentlyContinue | ForEach-Object { [void]$archives.Add($_.FullName) } }

    $ordered = @($archives | Select-Object -Unique | Sort-Object -Descending)
    if ($ordered.Count -eq 0) {
        Add-FixLog '[fix] no WCH GCC archive found (expected *GCC*.7z or *.zip in -OfflineDir / offline dir / WCH_GCC_ARCHIVE)'
        return $null
    }
    $runtime = Join-Path (Get-DataRoot) 'runtime\toolchain'
    if (-not (Test-Path -LiteralPath $runtime)) { New-Item -ItemType Directory -Force -Path $runtime | Out-Null }
    $dest = Join-Path $runtime ('gcc_' + (Get-LocalStamp))
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    foreach ($arch in $ordered) {
        Add-FixLog ("[fix] extract GCC archive: " + $arch + " -> " + $dest)
        try {
            if ($arch.ToLowerInvariant().EndsWith('.zip')) {
                Expand-Archive -LiteralPath $arch -DestinationPath $dest -Force -ErrorAction Stop
            } else {
                $sevenZip = Get-CommandPath '7z.exe'
                if (-not $sevenZip) { if (Test-Path -LiteralPath 'C:\Program Files\7-Zip\7z.exe') { $sevenZip = 'C:\Program Files\7-Zip\7z.exe' } }
                if ($sevenZip) {
                    $r = Invoke-Exe -Exe $sevenZip -Arguments @('x', '-y', ('-o' + $dest), $arch) -TimeoutSec 1800
                    Add-FixLog ("       7z exit=" + $r.code)
                } else {
                    $tar = Get-CommandPath 'tar.exe'
                    if (-not $tar) { Add-FixLog '       neither 7z.exe nor tar.exe found; install 7-Zip (winget install -e --id 7zip.7zip)'; continue }
                    $r = Invoke-Exe -Exe $tar -Arguments @('-xf', $arch, '-C', $dest) -TimeoutSec 1800
                    Add-FixLog ("       tar exit=" + $r.code)
                }
            }
        } catch {
            Add-FixLog ("       extract error: " + $_.Exception.Message)
        }
        $gcc = Get-ChildItem -LiteralPath $dest -Recurse -Depth 6 -Filter 'riscv32-wch-elf-gcc.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($gcc) { Add-FixLog ("       found: " + $gcc.FullName); return $gcc.FullName }
    }
    return $null
}

function Invoke-Fixes {
    Add-FixLog ("=== doctor -Fix start " + (Get-IsoLocal) + " ===")
    $python = Find-Python
    if (-not $python) {
        [void](Invoke-WingetInstall 'Python.Python.3.12')
        $python = Find-Python
    } else { Add-FixLog ("[skip] python already present: " + $python.path + " (" + $python.version + ")") }
    if ($python) {
        if (-not (Get-PythonModuleVersion $python.path 'serial')) {
            Add-FixLog ("[fix] " + $python.path + " -m pip install pyserial")
            $r = Invoke-Exe -Exe $python.path -Arguments @('-m', 'pip', 'install', '--disable-pip-version-check', 'pyserial') -TimeoutSec 600
            Add-FixLog ("       exit=" + $r.code + " :: " + (($r.lines | Select-Object -Last 2) -join ' | '))
        } else { Add-FixLog '[skip] pyserial already installed' }
    } else { Add-FixLog '[fail] python is still missing after fix attempt' }

    if (-not (Find-Cppcheck)) {
        [void](Invoke-WingetInstall 'Cppcheck.Cppcheck')
        if (-not (Find-Cppcheck)) { Add-FixLog '[fail] cppcheck is still missing after winget attempt (optional tool: static analysis will be PARTIAL)' }
    } else { Add-FixLog '[skip] cppcheck already present' }

    if (-not (Find-Make)) {
        [void](Invoke-WingetInstall 'GnuWin32.Make')
        if (-not (Find-Make)) { Add-FixLog '[fail] make is still missing after winget attempt' }
    } else { Add-FixLog '[skip] make already present' }

    if (-not (Find-Gcc)) {
        $g = Install-GccFromArchive
        if (-not $g) { Add-FixLog '[fail] standalone WCH GCC still missing; put RISC-V Embedded GCC15.7z in -OfflineDir or set WCH_GCC_DIR to an existing toolchain bin directory' }
    } else { Add-FixLog ('[skip] gcc already present: ' + (Find-Gcc).path) }
    Add-FixLog ("=== doctor -Fix end " + (Get-IsoLocal) + " ===")
}

function Get-EnvChecks([bool]$DoHardware) {
    $list = New-Object System.Collections.ArrayList
    $skillRoot = Get-SkillRoot

    # --- host: OS / PowerShell
    $osVer = [Environment]::OSVersion.Version
    $isWin = ($env:OS -eq 'Windows_NT')
    if ($isWin -and [Environment]::Is64BitOperatingSystem) {
        [void]$list.Add((New-Check 'os' 'host' 'Windows x64' 'hard' 'OK' ("Windows " + $osVer + " x64") ''))
    } else {
        [void]$list.Add((New-Check 'os' 'host' 'Windows x64' 'hard' 'MISSING' ("unsupported OS: " + $osVer) 'Only Windows 10/11 x64 is supported by the WCH toolchain and scripts.'))
    }
    $psVer = $PSVersionTable.PSVersion
    if ($psVer -ge [Version]'5.1') {
        [void]$list.Add((New-Check 'powershell' 'host' 'PowerShell >= 5.1' 'hard' 'OK' ("PowerShell " + $psVer.ToString()) ''))
    } else {
        [void]$list.Add((New-Check 'powershell' 'host' 'PowerShell >= 5.1' 'hard' 'MISSING' ("PowerShell " + $psVer.ToString()) 'Install Windows PowerShell 5.1 or PowerShell 7.'))
    }

    # --- skill package integrity / data root
    $required = @('SKILL.md', 'AGENTS.md', 'VERSION', 'scripts\closed_loop.ps1', 'scripts\doctor.ps1', 'scripts\serial_acceptance.py', 'scripts\wch-loop.ps1', 'scripts\wch-loop.cmd', 'scripts\lib\runtime.ps1','scripts\network_capture.py','scripts\serial_capture.py', 'scripts\image_segments.py',
        'scripts\lib\build.ps1', 'scripts\lib\static.ps1', 'scripts\lib\backup.ps1', 'scripts\lib\verify.ps1', 'scripts\lib\serial.ps1', 'scripts\lib\report.ps1',
        'scripts\lib\project.ps1', 'scripts\lib\programmer.ps1')
    if ($Task -eq 'wchisp') { $required += @('scripts\lib\isp.ps1','scripts\lib\isp_tool.ps1','scripts\isp_wait.py') }
    $missing = @()
    foreach ($rel in $required) { if (-not (Test-Path -LiteralPath (Join-Path $skillRoot $rel))) { $missing += $rel } }
    if ($missing.Count -eq 0) {
        [void]$list.Add((New-Check 'skill_files' 'host' 'skill package files' 'hard' 'OK' ("wch-closed-loop " + (Get-SkillVersion) + " at " + $skillRoot) ''))
    } else {
        [void]$list.Add((New-Check 'skill_files' 'host' 'skill package files' 'hard' 'MISSING' ("missing: " + ($missing -join ', ')) 'Re-extract the release zip or re-clone the repository; do not run from a partial copy.'))
    }
    $dataRoot = Get-DataRoot
    $writable = $false
    try {
        if (-not (Test-Path -LiteralPath $dataRoot)) { New-Item -ItemType Directory -Force -Path $dataRoot | Out-Null }
        $probeFile = Join-Path $dataRoot '.write_test'
        [IO.File]::WriteAllText($probeFile, 'ok', $script:Utf8NoBom)
        Remove-Item -LiteralPath $probeFile -Force -ErrorAction SilentlyContinue
        $writable = $true
    } catch { }
    if ($writable) { [void]$list.Add((New-Check 'data_root' 'host' 'runtime data directory' 'hard' 'OK' $dataRoot '')) }
    else { [void]$list.Add((New-Check 'data_root' 'host' 'runtime data directory' 'hard' 'MISSING' ("not writable: " + $dataRoot) 'Set WCH_LOOP_DATA to a writable directory.')) }

    if ($Task -eq 'wchisp') {
        try {
            $tool=Find-IspTool $ispSettings
            if (!$tool) { throw 'Missing wchisp.exe' }
            $detail="$($tool.version) via $($tool.source) @ $($tool.path) SHA256=$($tool.sha256)"
            $state=if ($tool.tested_build) { 'OK' } else { 'WARN' }
            [void]$list.Add((New-Check 'wchisp' 'host' 'UART ISP' 'hard' $state $detail 'External build: verify WriteConfig support before unprotect.'))
        } catch { [void]$list.Add((New-Check 'wchisp' 'host' 'UART ISP' 'hard' 'MISSING' $_.Exception.Message 'Review overrides or use doctor -Task wchisp -Fix -OfflineDir <dir>')) }
    }
    if ($Task -eq 'openocd') {
        $tool = Find-OpenOcd
        if ($tool) { [void]$list.Add((New-Check 'openocd' 'host' 'OpenOCD' 'hard' 'OK' ($tool.version + ' @ ' + $tool.path) '')) }
        else { [void]$list.Add((New-Check 'openocd' 'host' 'OpenOCD' 'hard' 'MISSING' "OpenOCD unavailable $script:LastToolError" 'Set OPENOCD_PATH to WCH OpenOCD.')) }
    }
    # --- wlink
    if ($Task -in 'all','wlink') {
        $wlink = Find-Wlink
        if ($wlink) {
            $detail = $wlink.version + ' @ ' + $wlink.path + ' (' + $wlink.source + ')'
            $hashFile = Join-Path $skillRoot 'third_party\wlink\SHA256'
            $status = 'OK'
            if (Test-Path -LiteralPath $hashFile) {
                $expected = (Get-Content -LiteralPath $hashFile -Encoding UTF8 -TotalCount 1).Trim().Split(' ')[0].ToLowerInvariant()
                $actual = Get-Sha256 (Join-Path $skillRoot 'third_party\wlink\wlink.exe')
                if ($expected -and $actual -and $expected -ne $actual) { $status = 'WARN'; $detail += ' ; bundled wlink.exe SHA256 mismatch (expected ' + $expected + ', got ' + $actual + ')' }
                elseif ($actual) { $detail += ' ; sha256 ok' }
            }
            [void]$list.Add((New-Check 'wlink' 'host' 'wlink CLI (bundled)' 'hard' $status $detail 'Set WLINK_PATH to a trusted wlink.exe or re-extract the skill zip.'))
        } else {
            [void]$list.Add((New-Check 'wlink' 'host' 'wlink CLI (bundled)' 'hard' 'MISSING' 'wlink.exe not found' 'Re-extract the skill zip (third_party\wlink\wlink.exe) or set WLINK_PATH.'))
        }

    }
    if ($Task -in 'all','serial' -or ($Task -eq 'wchisp' -and $BootMode -ne 'ready')) {
        # --- python / pyserial
        $python = Find-Python
        if ($python) {
            [void]$list.Add((New-Check 'python' 'host' 'Python 3.x' 'hard' 'OK' ($python.version + ' @ ' + $python.path) ''))
            $pyserial = Get-PythonModuleVersion $python.path 'serial'
            if ($pyserial) {
                [void]$list.Add((New-Check 'pyserial' 'host' 'pyserial module' 'hard' 'OK' ('pyserial ' + $pyserial) ''))
            } else {
                [void]$list.Add((New-Check 'pyserial' 'host' 'pyserial module' 'hard' 'MISSING' 'python module pyserial is not importable' ('"' + $python.path + '" -m pip install pyserial   (or run doctor.ps1 -Fix)')))
            }
        } else {
            [void]$list.Add((New-Check 'python' 'host' 'Python 3.x' 'hard' 'MISSING' 'python 3 not found' 'winget install -e --id Python.Python.3.12   (or run doctor.ps1 -Fix)'))
            [void]$list.Add((New-Check 'pyserial' 'host' 'pyserial module' 'hard' 'MISSING' 'python missing' 'Install Python 3 first, then: python -m pip install pyserial'))
        }

    }
    # --- gcc / make / cppcheck / git / archive tool
    if ($Task -in 'all','build','check') {
        $gcc = Find-Gcc
        if ($gcc) {
            [void]$list.Add((New-Check 'gcc' 'host' 'WCH RISC-V GCC toolchain' 'hard' 'OK' ($gcc.version + ' @ ' + $gcc.dir + ' (' + $gcc.source + ')') ''))
        } else {
            [void]$list.Add((New-Check 'gcc' 'host' 'WCH RISC-V GCC toolchain' 'hard' 'MISSING' "RISC-V GCC unavailable $script:LastToolError" 'Set WCH_GCC_DIR to the toolchain bin folder, put a standalone archive (e.g. RISC-V Embedded GCC15.7z) in -OfflineDir and run doctor.ps1 -Fix, or install a WCH RISC-V GCC toolchain. MounRiver Studio is NOT required.'))
        }
    }
    if ($Task -in 'all','build') {
        $make = Find-Make
        if ($make) {
            [void]$list.Add((New-Check 'make' 'host' 'GNU make' 'hard' 'OK' ($make.version + ' @ ' + $make.path + ' (' + $make.source + ')') ''))
        } else {
            [void]$list.Add((New-Check 'make' 'host' 'GNU make' 'hard' 'MISSING' 'make.exe not found' 'winget install -e --id GnuWin32.Make   (or set MAKE_PATH / run doctor.ps1 -Fix)'))
        }
    }
    if ($Task -in 'all','check') {
        $cppcheck = Find-Cppcheck
        if ($cppcheck) {
            [void]$list.Add((New-Check 'cppcheck' 'host' 'cppcheck (optional static analysis)' 'soft' 'OK' ($cppcheck.version + ' @ ' + $cppcheck.path) ''))
        } else {
            [void]$list.Add((New-Check 'cppcheck' 'host' 'cppcheck (optional static analysis)' 'soft' 'MISSING' 'cppcheck.exe not found' 'winget install -e --id Cppcheck.Cppcheck   (if missing, enabled cppcheck steps are SKIPPED and the loop verdict becomes PARTIAL)'))
        }
    }
    if ($Task -in 'all') {
        $git = Get-CommandPath 'git.exe'
        if ($git) {
            [void]$list.Add((New-Check 'git' 'host' 'git (optional, report metadata / updates)' 'soft' 'OK' (Invoke-Exe -Exe $git -Arguments @('--version')).text ''))
        } else {
            [void]$list.Add((New-Check 'git' 'host' 'git (optional, report metadata / updates)' 'soft' 'MISSING' 'git.exe not found' 'Install Git for Windows if you want project commit info in reports and git-based updates.'))
        }
        $arc = Find-Editor7z
        if ($arc) {
            [void]$list.Add((New-Check 'archive_tool' 'host' 'archive extractor for GCC .7z (optional)' 'soft' 'OK' $arc ''))
        } else {
            [void]$list.Add((New-Check 'archive_tool' 'host' 'archive extractor for GCC .7z (optional)' 'soft' 'MISSING' 'neither 7z.exe nor tar.exe found' 'winget install -e --id 7zip.7zip   (needed only to extract a GCC .7z archive)'))
        }

    }
    # --- target: probe / serial ports / optional chip attach
    if ($Task -in 'all','wlink') {
        $probeOk = $false
        if ($wlink) {
            $pl = Get-WlinkProbeList $wlink.path
            if ($pl.code -eq 0 -and $pl.probes.Count -gt 0) {
                $probeOk = $true
                [void]$list.Add((New-Check 'probe' 'target' 'WCH-Link probe on USB (wlink list)' 'hard' 'OK' ($pl.probes -join ' ; ') ''))
            } else {
                [void]$list.Add((New-Check 'probe' 'target' 'WCH-Link probe on USB (wlink list)' 'hard' 'MISSING' 'no WCH-Link device reported by wlink list' 'Plug in a WCH-LinkE / WCH-Link and install the WCH-Link USB driver, then re-run doctor.ps1 -Hardware.'))
            }
        } else {
            [void]$list.Add((New-Check 'probe' 'target' 'WCH-Link probe on USB (wlink list)' 'hard' 'MISSING' 'wlink missing' 'Fix the host wlink entry first.'))
        }
    }
    if ($Task -in 'all','serial') {
        if ($python -and (Get-PythonModuleVersion $python.path 'serial')) {
            $ports = Get-SerialPorts $python.path
            if ($null -eq $ports) {
                [void]$list.Add((New-Check 'serial_ports' 'target' 'serial ports' 'hard' 'MISSING' 'failed to enumerate serial ports' 'Re-run doctor.ps1; check pyserial installation.'))
            } elseif (@($ports).Count -eq 0) {
                [void]$list.Add((New-Check 'serial_ports' 'target' 'serial ports' 'hard' 'MISSING' 'no COM port found' 'Plug in the board USB-UART (e.g. CH340) and its driver.'))
            } else {
                $desc = @()
                foreach ($p in @($ports)) {
                    $ids = ''
                    if ($p.vid -or $p.pid) { $ids = ' [' + $p.vid + ':' + $p.pid + ']' }
                    $desc += ($p.device + ': ' + $p.description + $ids)
                }
                [void]$list.Add((New-Check 'serial_ports' 'target' 'serial ports' 'hard' 'OK' ($desc -join ' ; ') ''))
            }
        } else {
            [void]$list.Add((New-Check 'serial_ports' 'target' 'serial ports' 'hard' 'MISSING' 'python + pyserial required to enumerate ports' 'Fix python / pyserial first.'))
        }

    }
    if ($DoHardware) {
        if ($wlink) {
            $st = Invoke-Exe -Exe $wlink.path -Arguments @('status') -TimeoutSec 30
            $rst = Invoke-Exe -Exe $wlink.path -Arguments @('reset', 'quit') -TimeoutSec 30
            $chipLine = ($st.lines | Where-Object { $_ -match 'Attached chip:' } | Select-Object -First 1)
            $esig = ($st.lines | Where-Object { $_ -match 'Chip ESIG:' } | Select-Object -First 1)
            $prot = ($st.lines | Where-Object { $_ -match 'Flash protected:' } | Select-Object -First 1)
            if ($chipLine -and !$st.code -and !$rst.code) {
                $detail = $chipLine.Trim()
                if ($esig) { $detail += ' ; ' + $esig.Trim() }
                if ($prot) { $detail += ' ; ' + $prot.Trim() }
                $detail += ' ; reset quit exit=' + $rst.code
                [void]$list.Add((New-Check 'chip' 'target' 'attached chip (wlink status)' 'hard' 'OK' $detail ''))
            } else {
                $tail = (($st.lines | Select-Object -Last 3) -join ' | ')
                [void]$list.Add((New-Check 'chip' 'target' 'attached chip (wlink status)' 'hard' 'MISSING' ('wlink status did not report an attached chip: ' + $tail) 'Check SWD wiring (SWDIO/SWCLK/GND/3V3), board power, and that the chip is a supported WCH RISC-V device.'))
            }
        } else {
            [void]$list.Add((New-Check 'chip' 'target' 'attached chip (wlink status)' 'hard' 'MISSING' 'wlink missing' 'Fix the host wlink entry first.'))
        }
    }
    return @($list)
}

# ------------------------------------------------------------------ main
if ($Task -notin 'all','wchisp' -and $Fix) { throw 'Use full doctor for -Fix (installs the complete tool set)' }
if ($Hardware -and $Task -notin 'all','wlink') { throw '-Hardware is for wlink only' }
$fixRun = $false
if ($Fix -and $Task -eq 'wchisp') {
    $needInstall=$false
    try {
        if (!(Find-IspTool $ispSettings)) { $needInstall=$true }
    } catch {
        $msg=$_.Exception.Message
        if ($msg -like 'wchisp SHA256 mismatch:*' -and (Test-Path -LiteralPath (Get-IspRuntimePath) -PathType Leaf)) {
            $needInstall=$true
            Add-FixLog ("[fix] runtime wchisp hash mismatch: " + $msg)
        } else { throw }
    }
    if ($needInstall) {
        if ($ispSettings.sha256 -and $ispSettings.sha256 -ne $script:IspHash) { throw 'Profile requires another build. Set wchisp.path.' }
        Install-IspTool $OfflineDir $IspZipUrl
        Add-FixLog "Installed verified $script:IspBuild in user runtime"
    }
    $fixRun=$true
} elseif ($Fix) {
    $before = Get-EnvChecks $false
    $needFix = $false
    foreach ($c in $before) {
        if ($c.group -eq 'host' -and $c.status -eq 'MISSING') { $needFix = $true }
        if ($c.id -eq 'wlink' -and $c.status -eq 'WARN') { $needFix = $false }
    }
    # cppcheck is soft but -Fix installs it too (allowed auto-install list).
    Invoke-Fixes
    $fixRun = $true
}
$checks = Get-EnvChecks ([bool]$Hardware)
$hostHardMissing = @($checks | Where-Object { $_.group -eq 'host' -and $_.level -eq 'hard' -and $_.status -eq 'MISSING' })
$hostSoftMissing = @($checks | Where-Object { $_.group -eq 'host' -and $_.level -eq 'soft' -and $_.status -eq 'MISSING' })
$targetMissing = @($checks | Where-Object { $_.group -eq 'target' -and $_.status -eq 'MISSING' })
$warnings = @($checks | Where-Object { $_.status -eq 'WARN' })

$report = [ordered]@{
    schema_version = 1
    kind           = 'env_report'
    generated_local = (Get-IsoLocal)
    generated_utc  = (Get-UtcStamp)
    skill_version  = (Get-SkillVersion)
    host           = [ordered]@{ name = $env:COMPUTERNAME; user = $env:USERNAME; ps_version = $PSVersionTable.PSVersion.ToString(); os = [Environment]::OSVersion.Version.ToString() }
    summary        = [ordered]@{
        host_hard_missing = $hostHardMissing.Count
        host_soft_missing = $hostSoftMissing.Count
        target_missing    = $targetMissing.Count
        warnings          = $warnings.Count
        fix_actions       = $script:FixLog.Count
        task              = $Task
        ready_target      = $(if (@($checks | Where-Object group -eq 'target').Count) { $targetMissing.Count -eq 0 } else { $null })
        ready_host        = ($hostHardMissing.Count -eq 0)
    }
    fixes          = @($script:FixLog)
    checks         = $checks
}

$reportPath = $JsonPath
if ($ProjectDir -or ($Task -eq 'wchisp' -and $ProfilePath)) {
    if (!$reportPath) { $reportPath = Join-Path (Get-ReportsRoot $projectDirFull '') 'env_report.json' }
    $reportPath = Get-ProjectOutput $projectDirFull $reportPath
} elseif (!$reportPath) { $reportPath = Get-ProjectOutput $dataRoot 'reports\env_report.json' }
else { $reportPath = Get-ProjectOutput (Get-Location).Path $reportPath }
try {
    Write-JsonFile $reportPath $report
} catch {
    Write-Host ("ERROR: failed to write environment report " + $reportPath + " :: " + $_.Exception.Message)
    exit 1
}

if (-not $Quiet) {
    Write-Host ("wch-closed-loop doctor " + (Get-SkillVersion) + "  data_root=" + $dataRoot)
    foreach ($c in $checks) {
        Write-Host ("[{0,-7}] {1,-10} {2} :: {3}" -f $c.status, $c.id, $c.title, $c.detail)
        if ($c.remedy -and $c.status -ne 'OK') { Write-Host ("          remedy: " + $c.remedy) }
    }
    if ($fixRun) {
        Write-Host '--- fix log ---'
        foreach ($l in $script:FixLog) { Write-Host $l }
        if ($script:FixLog.Count -gt 0) { Write-Host ("install log: " + $script:InstallLogPath) }
    }
    $ready = ($hostHardMissing.Count -eq 0)
    if ($ready) { Write-Host ("doctor: READY (host hard missing=0, warnings=" + $warnings.Count + ", target missing=" + $targetMissing.Count + ")") }
    else { Write-Host ("doctor: NOT READY (host hard missing=" + $hostHardMissing.Count + ")") }
    Write-Host ("report: " + $reportPath)
}

$failed = ($hostHardMissing.Count -gt 0)
if ($RequireTarget -and $targetMissing.Count -gt 0) { $failed = $true }
if ($failed) { exit 1 } else { exit 0 }
