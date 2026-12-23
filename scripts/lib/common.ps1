# Shared helpers for the wch-closed-loop skill (Windows PowerShell 5.1 compatible, ASCII only).
# Dot-source from scripts\*.ps1:  . (Join-Path $PSScriptRoot 'lib\common.ps1')

$script:WchSkillRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:AnsiRegex = [regex]"\x1b\[[0-9;]*m"

function Get-SkillRoot { return $script:WchSkillRoot }

function Get-SkillVersion {
    $v = Join-Path $script:WchSkillRoot 'VERSION'
    if (Test-Path -LiteralPath $v) { return (Get-Content -LiteralPath $v -Encoding UTF8 -TotalCount 1).Trim() }
    return 'unknown'
}

function Get-DataRoot {
    if ($env:WCH_LOOP_DATA) { return $env:WCH_LOOP_DATA }
    $base = $env:LOCALAPPDATA
    if (-not $base) { $base = Join-Path $env:USERPROFILE 'AppData\Local' }
    return (Join-Path $base 'wch-closed-loop')
}

function Initialize-Utf8Console {
    try {
        [Console]::OutputEncoding = [Text.Encoding]::UTF8
        $global:OutputEncoding = [Text.Encoding]::UTF8
    } catch { }
    $env:PYTHONUTF8 = '1'
    $env:PYTHONIOENCODING = 'utf-8'
}

function Convert-StripAnsi([string]$text) {
    if ($null -eq $text) { return '' }
    return $script:AnsiRegex.Replace($text, '')
}

function Write-Utf8Text([string]$path, [string]$text) {
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($path, $text, $script:Utf8NoBom)
}

function Write-Utf8Lines([string]$path, $lines) {
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $text = (($lines | ForEach-Object { "$_" }) -join "`r`n")
    if ($text.Length -gt 0) { $text += "`r`n" }
    [IO.File]::WriteAllText($path, $text, $script:Utf8NoBom)
}

function Write-JsonFile([string]$path, $obj) {
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $json = ($obj | ConvertTo-Json -Depth 16)
    [IO.File]::WriteAllText($path, $json + "`r`n", $script:Utf8NoBom)
}

function Read-JsonFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

function Get-Sha256([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($path)
    try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','').ToLowerInvariant() }
    finally { $stream.Dispose(); $sha.Dispose() }
}

function Get-FileSize([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    return (Get-Item -LiteralPath $path).Length
}

function Get-UtcStamp { return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
function Get-LocalStamp { return (Get-Date).ToString('yyyyMMdd_HHmmss') }
function Get-IsoLocal { return (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }

function Resolve-ExePath([string]$candidate, [string]$defaultName) {
    if (-not $candidate) { return $null }
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return (Resolve-Path -LiteralPath $candidate).Path }
    if (Test-Path -LiteralPath $candidate -PathType Container) {
        $p = Join-Path $candidate $defaultName
        if (Test-Path -LiteralPath $p -PathType Leaf) { return (Resolve-Path -LiteralPath $p).Path }
    }
    return $null
}

# This advisory file belongs to the project lock holder. Reports remain authoritative.
function Publish-IspStatus([string]$status, [hashtable]$details=@{}) {
    if (!$ispPromptFile) { return }
    try {
        $record = @{run_id=(Split-Path -Leaf $runDir);port=$ispPort;status=$status;pid=$PID;
                    created_utc=[DateTime]::UtcNow.ToString('o');action=$Action}
        foreach ($key in $details.Keys) { $record[$key]=$details[$key] }
        Write-JsonFile $ispPromptFile $record
    } catch { Log "Cannot publish ISP status: $_" }
}

function Invoke-Exe {
    param([string]$Exe, [string[]]$Arguments = @(), [int]$TimeoutSec = 0, [string]$WorkingDirectory = '', [string]$ReadyFile = '', [string]$Prompt = '', [hashtable]$PromptMeta = @{})
    $result = @{ code = -1; lines = @(); text = '' }
    if (-not $Exe) { $result.lines = @('exe not specified'); return $result }
    try {
        if ($TimeoutSec -gt 0) {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $Exe
            $psi.Arguments = ($Arguments | ForEach-Object {
                if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
            }) -join ' '
            if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.CreateNoWindow = $true
            $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
            $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
            $p = New-Object System.Diagnostics.Process
            $p.StartInfo = $psi
            [void]$p.Start()
            $outTask = $p.StandardOutput.ReadToEndAsync()
            $errTask = $p.StandardError.ReadToEndAsync()
            $timer = [Diagnostics.Stopwatch]::StartNew()
            if ($ReadyFile) {
                while ($timer.Elapsed.TotalSeconds -lt $TimeoutSec -and !$p.WaitForExit(25)) {
                    if ([IO.File]::Exists($ReadyFile)) {
                        if ($PromptMeta.Count) {
                            $expires = [IO.File]::GetLastWriteTimeUtc($ReadyFile).AddSeconds($PromptMeta.timeout_s)
                            if ($p.WaitForExit(250) -or [DateTime]::UtcNow -ge $expires) { break }
                            $PromptMeta.message = $Prompt
                            $PromptMeta.expires_utc = $expires.ToString('o')
                            Publish-IspStatus 'waiting' $PromptMeta
                        }
                        Log $Prompt
                        break
                    }
                }
            }
            if (-not $p.WaitForExit([Math]::Max(0, [int]($TimeoutSec * 1000 - $timer.ElapsedMilliseconds)))) {
                try { $p.Kill() } catch { }
                $lines = @('ERROR: timed out after ' + $TimeoutSec + ' s')
                $result.code = 124; $result.lines = $lines; $result.text = ($lines -join "`n"); return $result
            }
            $p.WaitForExit()
            $text = (Convert-StripAnsi ($outTask.Result + $errTask.Result))
            $lines = @($text -split "`r?`n" | Where-Object { $_ -ne '' })
            $result.code = $p.ExitCode; $result.lines = $lines; $result.text = ($lines -join "`n")
            return $result
        }
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        if ($WorkingDirectory) { Push-Location -LiteralPath $WorkingDirectory }
        try {
            $out = & $Exe @Arguments 2>&1 | ForEach-Object { "$_" }
            $result.code = $LASTEXITCODE
        } finally {
            if ($WorkingDirectory) { Pop-Location }
        }
        $ErrorActionPreference = $prev
        $text = Convert-StripAnsi (($out | ForEach-Object { "$_" }) -join "`n")
        $result.lines = @($text -split "`r?`n" | Where-Object { $_ -ne '' })
        $result.text = $text
    } catch {
        $result.code = -1
        $result.lines = @('ERROR: ' + $_.Exception.Message)
        $result.text = $result.lines[0]
    }
    return $result
}

function Get-CommandPath([string]$name) {
    try {
        $c = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c -and $c.Source) { return $c.Source }
    } catch { }
    return $null
}

# ---------------------------------------------------------------- tool discovery

function Test-ToolExe([string]$path, [string[]]$versionArgs = @('--version')) {
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $r = Invoke-Exe -Exe $path -Arguments $versionArgs -TimeoutSec 15
    $ver = ''
    if ($r.lines.Count -gt 0) { $ver = ($r.lines[0]).Trim() }
    if ($r.code -ne 0 -or !$ver -or $ver -match '^ERROR:|^Exception' -or $ver -notmatch '\d') {
        $script:LastToolError = "$path exit $($r.code) $ver"
        return $null
    }
    return @{ path = (Resolve-Path -LiteralPath $path).Path; dir = (Split-Path -Parent (Resolve-Path -LiteralPath $path).Path); version = $ver; code = $r.code }
}

function Find-Python {
    $candidates = New-Object System.Collections.ArrayList
    if ($env:WCH_PYTHON) { [void]$candidates.Add($env:WCH_PYTHON) }
    foreach ($n in @('python.exe', 'python3.exe')) {
        $c = Get-CommandPath $n
        if ($c) { [void]$candidates.Add($c) }
    }
    $patterns = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python3*\python.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python3*\python.exe'),
        'C:\Python3*\python.exe',
        (Join-Path $env:ProgramFiles 'Python3*\python.exe')
    )
    foreach ($pat in $patterns) {
        Get-ChildItem -Path $pat -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | ForEach-Object { [void]$candidates.Add($_.FullName) }
    }
    $seen = @{}
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        if ($seen.ContainsKey($cand.ToLowerInvariant())) { continue }
        $seen[$cand.ToLowerInvariant()] = $true
        $t = Test-ToolExe -path $cand -versionArgs @('--version')
        if ($t -and $t.code -eq 0 -and $t.version -match '^Python\s+3\.(\d+)') {
            $t['major'] = 3; $t['minor'] = [int]$Matches[1]; $t['source'] = 'detected'
            return $t
        }
    }
    return $null
}

function Get-PythonModuleVersion([string]$pythonPath, [string]$module) {
    if (-not $pythonPath) { return $null }
    $code = "import importlib,sys`ntry:`n m=importlib.import_module('$module'); print(getattr(m,'__version__','ok'))`nexcept Exception as e:`n sys.exit(3)"
    $r = Invoke-Exe -Exe $pythonPath -Arguments @('-c', $code) -TimeoutSec 20
    if ($r.code -eq 0 -and $r.lines.Count -gt 0) { return ($r.lines[0]).Trim() }
    return $null
}

function Find-Gcc {
    $exeNames = @('riscv32-wch-elf-gcc.exe', 'riscv32-unknown-elf-gcc.exe', 'riscv-none-embed-gcc.exe', 'riscv-none-elf-gcc.exe')
    $candidates = New-Object System.Collections.ArrayList
    foreach ($envName in @('WCH_GCC_BIN', 'WCH_GCC_DIR')) {
        $v = [Environment]::GetEnvironmentVariable($envName)
        if ($v) {
            foreach ($n in $exeNames) {
                [void]$candidates.Add((Join-Path $v $n))
                [void]$candidates.Add((Join-Path $v ('bin\' + $n)))
            }
        }
    }
    $dataRoot = Get-DataRoot
    $rt = Join-Path $dataRoot 'runtime\toolchain'
    if (Test-Path -LiteralPath $rt) {
        foreach ($n in $exeNames) {
            Get-ChildItem -LiteralPath $rt -Recurse -Depth 5 -Filter $n -ErrorAction SilentlyContinue | ForEach-Object { [void]$candidates.Add($_.FullName) }
        }
    }
    foreach ($n in $exeNames) {
        $c = Get-CommandPath $n
        if ($c) { [void]$candidates.Add($c) }
    }
    $mrsGlobs = @(
        'D:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*\bin\riscv32-wch-elf-gcc.exe',
        'C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*\bin\riscv32-wch-elf-gcc.exe',
        'D:\MounRiver\*\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*\bin\riscv32-wch-elf-gcc.exe',
        'C:\MounRiver\*\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*\bin\riscv32-wch-elf-gcc.exe'
    )
    if ($env:MRS_HOME) { $mrsGlobs = @((Join-Path $env:MRS_HOME 'resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC*\bin\riscv32-wch-elf-gcc.exe')) + $mrsGlobs }
    foreach ($g in $mrsGlobs) {
        Get-ChildItem -Path $g -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | ForEach-Object { [void]$candidates.Add($_.FullName) }
    }
    $seen = @{}
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        if ($seen.ContainsKey($cand.ToLowerInvariant())) { continue }
        $seen[$cand.ToLowerInvariant()] = $true
        $t = Test-ToolExe -path $cand -versionArgs @('--version')
        if ($t) {
            $t['source'] = if ($cand -match 'MounRiver') { 'mounriver' } else { 'detected' }
            return $t
        }
    }
    return $null
}

function Find-Make {
    $candidates = New-Object System.Collections.ArrayList
    if ($env:MAKE_PATH) { [void]$candidates.Add($env:MAKE_PATH) }
    foreach ($n in @('make.exe', 'mingw32-make.exe')) {
        $c = Get-CommandPath $n
        if ($c) { [void]$candidates.Add($c) }
    }
    $runtime = Join-Path (Get-DataRoot) 'runtime\make'
    if (Test-Path -LiteralPath $runtime) {
        Get-ChildItem -LiteralPath $runtime -Recurse -Depth 5 -Filter 'make.exe' -ErrorAction SilentlyContinue | ForEach-Object { [void]$candidates.Add($_.FullName) }
    }
    foreach ($p in @(
        'C:\Program Files (x86)\GnuWin32\bin\make.exe',
        'C:\Program Files\GnuWin32\bin\make.exe',
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\make.exe'),
        'D:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\others\Build_Tools\Make\bin\make.exe',
        'C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\others\Build_Tools\Make\bin\make.exe',
        'D:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\others\Build_Tools\Make\bin\mingw32-make.exe'
    )) { [void]$candidates.Add($p) }
    foreach ($g in @(
        'D:\MounRiver\*\resources\app\resources\win32\others\Build_Tools\Make\bin\make.exe',
        'C:\MounRiver\*\resources\app\resources\win32\others\Build_Tools\Make\bin\make.exe'
    )) {
        Get-ChildItem -Path $g -ErrorAction SilentlyContinue | ForEach-Object { [void]$candidates.Add($_.FullName) }
    }
    $seen = @{}
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $p = Resolve-ExePath -candidate $cand -defaultName 'make.exe'
        if (-not $p -or $seen.ContainsKey($p.ToLowerInvariant())) { continue }
        $seen[$p.ToLowerInvariant()] = $true
        $t = Test-ToolExe -path $p -versionArgs @('--version')
        if ($t) {
            $t['source'] = if ($p -match 'MounRiver') { 'mounriver' } elseif ($p -match 'GnuWin32|WinGet') { 'winget' } else { 'detected' }
            return $t
        }
    }
    return $null
}

function Find-Cppcheck {
    $candidates = New-Object System.Collections.ArrayList
    if ($env:CPPCHECK_PATH) { [void]$candidates.Add($env:CPPCHECK_PATH) }
    $c = Get-CommandPath 'cppcheck.exe'
    if ($c) { [void]$candidates.Add($c) }
    foreach ($p in @(
        'C:\Program Files\Cppcheck\cppcheck.exe',
        'C:\Program Files (x86)\Cppcheck\cppcheck.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\Cppcheck\cppcheck.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\cppcheck.exe')
    )) { [void]$candidates.Add($p) }
    $runtime = Join-Path (Get-DataRoot) 'runtime\cppcheck'
    if (Test-Path -LiteralPath $runtime) {
        Get-ChildItem -LiteralPath $runtime -Recurse -Depth 5 -Filter 'cppcheck.exe' -ErrorAction SilentlyContinue | ForEach-Object { [void]$candidates.Add($_.FullName) }
    }
    $seen = @{}
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $p = Resolve-ExePath -candidate $cand -defaultName 'cppcheck.exe'
        if (-not $p -or $seen.ContainsKey($p.ToLowerInvariant())) { continue }
        $seen[$p.ToLowerInvariant()] = $true
        $t = Test-ToolExe -path $p -versionArgs @('--version')
        if ($t) { $t['source'] = 'detected'; return $t }
    }
    return $null
}

function Find-Wlink {
    $candidates = New-Object System.Collections.ArrayList
    if ($env:WLINK_PATH) { [void]$candidates.Add($env:WLINK_PATH) }
    [void]$candidates.Add((Join-Path $script:WchSkillRoot 'third_party\wlink\wlink.exe'))
    $c = Get-CommandPath 'wlink.exe'
    if ($c) { [void]$candidates.Add($c) }
    $seen = @{}
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $p = Resolve-ExePath -candidate $cand -defaultName 'wlink.exe'
        if (-not $p -or $seen.ContainsKey($p.ToLowerInvariant())) { continue }
        $seen[$p.ToLowerInvariant()] = $true
        $t = Test-ToolExe -path $p -versionArgs @('--version')
        if ($t) { $t['source'] = if ($p -match 'third_party') { 'bundled' } else { 'detected' }; return $t }
    }
    return $null
}

function Get-WlinkProbeList([string]$wlinkPath) {
    $r = Invoke-Exe -Exe $wlinkPath -Arguments @('list') -TimeoutSec 20
    $probes = @()
    foreach ($l in $r.lines) { if ($l -match 'WCH-Link#\d+') { $probes += $l.Trim() } }
    return @{ code = $r.code; probes = $probes; raw = $r.lines }
}

function Get-SerialPorts([string]$pythonPath) {
    if (-not $pythonPath) { return $null }
    $code = "import json,sys`ntry:`n from serial.tools import list_ports`n ps=[{'device':p.device,'description':p.description,'vid':('%04X'%p.vid) if p.vid else None,'pid':('%04X'%p.pid) if p.pid else None,'hwid':p.hwid} for p in list_ports.comports()]`n print(json.dumps(ps))`nexcept Exception as e:`n sys.stderr.write(str(e)); sys.exit(3)"
    $r = Invoke-Exe -Exe $pythonPath -Arguments @('-c', $code) -TimeoutSec 20
    if ($r.code -ne 0) { return $null }
    try { return ($r.text | ConvertFrom-Json) } catch { return $null }
}

function Get-ProjectGitInfo([string]$dir) {
    $info = @{ available = $false; commit = $null; dirty = $null; branch = $null }
    $git = Get-CommandPath 'git.exe'
    if (-not $git) { return $info }
    $r = Invoke-Exe -Exe $git -Arguments @('-C', $dir, 'rev-parse', '--is-inside-work-tree') -TimeoutSec 10
    if ($r.code -ne 0 -or $r.text.Trim() -ne 'true') { return $info }
    $info.available = $true
    $c = Invoke-Exe -Exe $git -Arguments @('-C', $dir, 'rev-parse', 'HEAD') -TimeoutSec 10
    if ($c.code -eq 0) { $info.commit = $c.text.Trim() }
    $s = Invoke-Exe -Exe $git -Arguments @('-C', $dir, 'status', '--porcelain') -TimeoutSec 15
    if ($s.code -eq 0) { $info.dirty = ($s.text.Trim().Length -gt 0) }
    $b = Invoke-Exe -Exe $git -Arguments @('-C', $dir, 'rev-parse', '--abbrev-ref', 'HEAD') -TimeoutSec 10
    if ($b.code -eq 0) { $info.branch = $b.text.Trim() }
    return $info
}

function Add-EnvPathPrefix([string[]]$dirs) {
    $old = $env:PATH
    $prefix = @()
    foreach ($d in $dirs) { if ($d -and (Test-Path -LiteralPath $d)) { $prefix += $d } }
    if ($prefix.Count -gt 0) { $env:PATH = (($prefix -join ';') + ';' + $old) }
    return $old
}

function Find-Editor7z {
    $c = Get-CommandPath '7z.exe'; if ($c) { return $c }
    foreach ($p in @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')) { if (Test-Path -LiteralPath $p) { return $p } }
    $tar = Get-CommandPath 'tar.exe'; if ($tar) { return $tar }
    return $null
}

function Find-OpenOcd([string]$explicitPath) {
    $path = if ($explicitPath) { $explicitPath } elseif ($env:OPENOCD_PATH) { $env:OPENOCD_PATH } else { Get-CommandPath 'openocd.exe' }
    if (!$path) {
        $path = Get-Item 'D:\MounRiver\*\resources\app\resources\win32\components\WCH\OpenOCD\OpenOCD\bin\openocd.exe','C:\MounRiver\*\resources\app\resources\win32\components\WCH\OpenOCD\OpenOCD\bin\openocd.exe' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
    }
    $t = Test-ToolExe $path
    if ($t -and $t.version -match 'Open On-Chip Debugger|OpenOCD') { $t.source = 'detected'; return $t }
}

# Resolve existing junctions too (e.g. a linked Agent installation).
function Get-PhysicalPath([string]$path, [int]$depth=0) {
    if ($depth -gt 12) { throw "Circular link: $path" }
    $path = [IO.Path]::GetFullPath($path)
    $tail = ''
    for ($part=$path; $part; $part=Split-Path -Parent $part) {
        $item = Get-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        if ($item -and $item.LinkType -in 'Junction','SymbolicLink') {
            $target = [string]@($item.Target)[0]
            if (!$target) { throw "Unresolved link: $part" }
            if (![IO.Path]::IsPathRooted($target)) { $target = Join-Path (Split-Path -Parent $part) $target }
            return Get-PhysicalPath ($target.TrimEnd('\') + $tail) ($depth+1)
        }
        $tail = '\' + (Split-Path -Leaf $part) + $tail
        if ($part -eq [IO.Path]::GetPathRoot($part)) { break }
    }
    return $path.TrimEnd('\')
}

function Get-ProjectOutput([string]$project, [string]$relative) {
    $path = if ([IO.Path]::IsPathRooted($relative)) { $relative } else { Join-Path $project $relative }
    $path = [IO.Path]::GetFullPath($path)
    if (!$script:PhysicalSkillRoot) { $script:PhysicalSkillRoot = Get-PhysicalPath $script:WchSkillRoot }
    $actual = (Get-PhysicalPath $path) + '\'
    if ($actual.StartsWith($script:PhysicalSkillRoot + '\',[StringComparison]::OrdinalIgnoreCase)) {
        throw "Output inside Skill. Specify -ProjectDir for the firmware project: $path"
    }
    return $path
}

function Get-ReportsRoot([string]$project, [string]$custom) {
    if (!$custom) {
        $custom = '.wch-loop\reports'
        if (!(Test-Path -LiteralPath (Join-Path $project $custom)) -and
            ((Test-Path -LiteralPath (Join-Path $project 'reports\latest.json')) -or
             (Test-Path -LiteralPath (Join-Path $project 'reports\runs')))) { $custom = 'reports' }
    }
    return Get-ProjectOutput $project $custom
}
