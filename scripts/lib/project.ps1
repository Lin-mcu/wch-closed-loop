function Get-ProjectHints([string]$root) {
    $files = @(Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(\.wch-loop|\.git|reports|backups|node_modules)\\' })
    $commands = @()
    foreach ($item in 'tools\build.ps1','build.ps1','build.cmd','build.bat','Makefile') {
        if (Test-Path -LiteralPath (Join-Path $root $item) -PathType Leaf) {
            if ($item -eq 'Makefile') { $commands += 'make' }
            elseif ($item -like '*.ps1') { $commands += "powershell -NoProfile -ExecutionPolicy Bypass -File $item" }
            else { $commands += $item }
        }
    }
    $configs = @($files | Where-Object { $_.Name -match '^(Makefile|\.cproject)$|\.(ld|wvproj|map)$|^startup.*\.s$' })
    $hints = @($configs | Where-Object Length -lt 2MB | Select-String -Pattern 'CH[0-9]+[A-Z0-9]+|-march=\S+|-mabi=\S+|ORIGIN\s*=' |
        Select-Object -First 25 | ForEach-Object { "$($_.Path):$($_.LineNumber) $($_.Line.Trim())" })
    return [ordered]@{
        entry_candidates = @($files | Where-Object Name -match '^main\.(c|cpp|cc)$' | ForEach-Object FullName)
        openocd_candidates = @($files | Where-Object Extension -in '.cfg','.launch' | ForEach-Object FullName)
        test_candidates = @($files | Where-Object Name -match '^test.*\.(ps1|py|cmd|bat)$' | ForEach-Object FullName)
        memory_hints = @(Get-MemoryUsage $files)
        root = $root; commands = $commands; configs = @($configs.FullName | Where-Object { $_ })
        artifacts = @($files | Where-Object Extension -in '.bin','.elf','.hex' | ForEach-Object FullName)
        hints_unconfirmed = $hints
    }
}

function Resolve-ProjectFile([string]$file) {
    if (-not $file) { throw 'Missing image path. Set build.bin or flash.images[].file.' }
    if (-not [IO.Path]::IsPathRooted($file)) { $file = Join-Path $projectDirFull $file }
    if (Test-Path -LiteralPath $file -PathType Leaf) { return (Resolve-Path -LiteralPath $file).Path }
    $matchesFound = @(Get-Item -Path $file -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
    if ($matchesFound.Count -ne 1) { throw "Need exactly one artifact for $file, found $($matchesFound.Count)" }
    return $matchesFound[0].FullName
}

function Get-ImageFiles {
    $specs = @($profile.flash.images | Where-Object { $_ })
    if (!$specs.Count) { $specs = @(@{file=$profile.build.bin; address=$profile.flash.address}) }
    foreach ($spec in $specs) {
        $file = Resolve-ProjectFile $spec.file
        $item = Get-Item -LiteralPath $file
        if (!$item.Length) { throw "Empty artifact: $file" }
        $newer = @($sources | Where-Object { $_.LastWriteTimeUtc -gt $item.LastWriteTimeUtc })
        if ($doBuild -and $doFlash -and $newer.Count -and !(($profile.build.allow_older -is [bool]) -and $profile.build.allow_older)) {
            throw "Artifact older than $($newer[0].FullName). Check incremental build or use explicit flash after review."
        }
        $address = $spec.address
        if ($null -eq $address -and $specs.Count -eq 1 -and $item.Extension -eq '.bin') { $address = if ($null -ne $profile.flash.address) { $profile.flash.address } else { $profile.chip.flash_base } }
        $digest = Get-Sha256 $file
        $origin = 'existing'
        if ($doBuild) {
            $old = $before[$file]
            $origin = 'generated'
            if (!$old -and !$file.StartsWith($projectDirFull.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { $origin = 'uncertain' }
            if ($old -and $old.hash -eq $digest -and $old.ticks -eq $item.LastWriteTimeUtc.Ticks) { $origin = 'uncertain' }
            if ($origin -eq 'uncertain') {
                $known = @($lastBuild.images | Where-Object { $_.file -eq $file -and  $_.sha256 -eq $digest -and $_.origin -in 'generated','reused' })
                if ($known.Count -and $lastBuild.cmd -ceq $buildCmd) { $origin='reused' }
                elseif ($profile.build.reuse_unchanged -is [bool] -and $profile.build.reuse_unchanged) { $origin='reused' }
                elseif (!$doFlash) { $origin='observed' }
                elseif ($profile.build.allow_older -is [bool] -and $profile.build.allow_older) { $origin='explicit' }
                else { throw "Unconfirmed unchanged artifact: $file. The build command left the file unchanged and no matching build-record exists. Rebuild the image, or after reviewing the artifact run the 'flash' action explicitly, or set build.reuse_unchanged=true (keeps source timestamp checks) or build.allow_older=true." }
            }
        }
        @{file=$file; address=$address; bytes=$item.Length; sha256=$digest;origin=$origin}
    }
}

function Invoke-ProjectTests {
    $env:WCH_LOOP_RUN_DIR = $runDir
    $env:WCH_LOOP_PROJECT_DIR = $projectDirFull
    $index = 0
    foreach ($test in $profile.tests) {
        $index++
        $key = "test_$index"
        if ($test.type -eq 'manual') { Set-Step $key 'MANUAL' "$($test.name) $($test.instructions)"; continue }
        if (!$test.cmd -or ($test.type -and $test.type -ne 'custom')) { throw "Invalid tests entry $index" }
        $attempt = 0
        $logLines = @()
        do {
            $attempt++
            $r = Invoke-CmdLine $test.cmd $projectDirFull @() ([int]$test.timeout_s)
            $logLines += @("attempt $attempt exit $($r.code)") + $r.lines
            if (!$r.code -and $test.expect_regex -and $r.text -notmatch $test.expect_regex) { $r.code=1 }
        } while ($r.code -notin 0,4,124 -and $attempt -le [int]$test.retries)
        Write-Utf8Lines (Join-Path $runDir "$key.log") $logLines
        $status = switch ($r.code) { 0 {'PASS'} 4 {'MANUAL'} default {'FAIL'} }
        Set-Step $key $status "$($test.name) exit $($r.code)" $false @{log="$key.log";exit=$r.code;attempts=$attempt;evidence=$(if ($test.expect_regex) {"assertion"} else {"exit_code"})}
    }
    if (!$index -and $Action -eq 'test') { Set-Step 'tests' 'UNAVAILABLE' 'No tests configured' $true }
}

function Get-BuildResources {
    if (!$gcc) { return }
    $sizeTool = $gcc.path -replace 'gcc\.exe$', 'size.exe'
    if (!(Test-Path -LiteralPath $sizeTool)) { return }
    $elf = if ($profile.build.elf) { Resolve-ProjectFile $profile.build.elf } else { [IO.Path]::ChangeExtension($binFull,'elf') }
    if (!(Test-Path -LiteralPath $elf)) { return }
    $r = Invoke-Exe $sizeTool @($elf) 30
    Write-Utf8Lines (Join-Path $runDir 'build\size.log') $r.lines
    if (!$r.code -and $r.text -match '(?m)^\s*(\d+)\s+(\d+)\s+(\d+)\s+') {
        return @{elf=$elf;text=[int64]$Matches[1];data=[int64]$Matches[2];bss=[int64]$Matches[3]}
    }
    Log 'WARN: could not parse GNU size output; see build/size.log'
}

function Get-BackupCatalog {
    Get-BackupEntries (Get-BackupRoot)
    if (!$profile.backup.dir) { Get-BackupEntries (Join-Path $dataRoot 'backups') }
}

function Get-BackupRoot {
    $dir = if ($profile.backup.dir) { $profile.backup.dir } else { '.wch-loop\backups' }
    return Get-ProjectOutput $projectDirFull $dir
}

function Get-BackupEntries($root) {
    if (!(Test-Path -LiteralPath $root)) { return }
    foreach ($dir in Get-ChildItem -LiteralPath $root -Directory) {
        try { $manifest = Read-JsonFile (Join-Path $dir.FullName 'manifest.json') }
        catch { Write-Warning "Skipping unreadable backup manifest in $($dir.FullName)"; continue }
        foreach ($entry in $manifest.entries) {
            if (!$entry.file -or $entry.file -notmatch '^[\w.-]+\.bin$') { continue }
            $file = Join-Path $dir.FullName $entry.file
            $valid = $entry.uid -eq $dir.Name -and $entry.size -gt 0 -and (Get-FileSize $file) -eq $entry.size -and (Get-Sha256 $file) -eq $entry.sha256
            @{id=$entry.file;file=$file;uid=$entry.uid;chip=$entry.chip;size=$entry.size;base=$entry.base;sha256=$entry.sha256;valid=$valid;backend=$entry.backend}
        }
    }
}

function Get-MemoryUsage($files) {
    foreach ($map in $files | Where-Object Extension -eq '.map') {
        $regions = @()
        foreach ($line in [IO.File]::ReadLines($map.FullName)) {
            if ($line -match '^(\w+)\s+(0x\w+)\s+(0x\w+)\s+[rwx!]+') {
                $regions += @{name=$Matches[1];base=[int64]$Matches[2];size=[int64]$Matches[3];high_water=0}
            } elseif ($line -match '^(\.\S+)\s+(0x[0-9a-f]+)\s+(0x[0-9a-f]+)(?:\s+load address (0x[0-9a-f]+))?') {
                if ($Matches[1] -in '.stack','.heap') { continue }
                $length = [int64]$Matches[3]
                foreach ($a in @($Matches[2],$Matches[4])) {
                    if (!$a -or !$length) { continue }
                    foreach ($reg in $regions) {
                        $end = [int64]$a - $reg.base + $length
                        if ([int64]$a -ge $reg.base -and $end -le $reg.size -and $end -gt $reg.high_water) { $reg.high_water=$end }
                    }
                }
            }
        }
        if ($regions.Count) { @{file=$map.FullName;regions=$regions} }
    }
}
