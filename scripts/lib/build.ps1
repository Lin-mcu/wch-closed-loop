# Internal stage, dot-sourced in closed_loop.ps1 run scope.
$stage = 'build'
$artifacts = @()
$sources = @()
$gccDir = if ($gcc) { $gcc.dir } else { $null }
$makeDir = if ($make) { $make.dir } else { $null }
if ($doBuild) {
    $before = @{}
    $targets = if ($profile.flash.images) { $profile.flash.images.file } else { $profile.build.bin }
    if (!$targets -or ($targets -match '[*?]')) {
        $prior = Get-ChildItem -LiteralPath $projectDirFull -Recurse -File | Where-Object { $_.Extension -in '.bin','.hex','.elf' -and $_.FullName -notmatch '\\(\.wch-loop|reports|backups|\.git)\\' }
    } else {
        $prior = foreach ($path in $targets) {
            if (![IO.Path]::IsPathRooted($path)) { $path = Join-Path $projectDirFull $path }
            Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        }
    }
    foreach ($f in $prior) {
        $before[$f.FullName] = @{hash=(Get-Sha256 $f.FullName); ticks=$f.LastWriteTimeUtc.Ticks}
    }
    $lastBuild = Read-JsonFile (Join-Path $reportsRoot 'build-record.json')
    $buildCmd = "$($profile.build.cmd)"
    if ($buildCmd -match '^[^ ]+\.ps1$') { $buildCmd = "powershell -NoProfile -ExecutionPolicy Bypass -File $buildCmd" }
    $br = Invoke-CmdLine $buildCmd $projectDirFull @($gccDir,$makeDir)
    Write-Utf8Lines (Join-Path $runDir 'build\build.log') (@("cmd: $buildCmd","exit: $($br.code)") + $br.lines)
    if ($br.code) { Set-Step 'build' 'FAIL' "exit $($br.code) (see build/build.log)"; throw 'Build failed' }
    if (!$profile.build.bin -and !$profile.flash.images) {
        $hints = Get-ProjectHints $projectDirFull
        $bins = @($hints.artifacts | Where-Object { $_ -match '\.bin$' })
        if ($bins.Count -ne 1) {
            $found = if ($bins.Count) { ' Found: ' + (($bins | Select-Object -First 8) -join ' | ') } else { ' No BIN artifact was produced.' }
            throw ('Set -Image or build.bin to select one artifact.' + $found)
        }
        $profile.build | Add-Member NoteProperty bin $bins[0] -Force
    }
    $generated = '\\(\.wch-loop|reports|backups|\.git|\.mrs|obj|build|out|dist|cmake-build-[^\\]+)\\|(?i)\\build_[^\\]+\\'
    $postFiles = @(Get-ChildItem -LiteralPath $projectDirFull -File -Recurse)
    $sources = @($postFiles | Where-Object {
        $_.FullName.Substring($projectDirFull.TrimEnd('\').Length) -notmatch $generated -and (
            $_.Name -match '\.(c|cpp|h|s|ld)$' -or
            $_.Name -match '^(Makefile|GNUmakefile|makefile)$' -or
            $_.Extension -eq '.mk' -or
            $_.Name -eq 'CMakeLists.txt'
        )
    })
}
if (!$doBuild) { $stage = 'image' }
if (!$restore -and ($doBuild -or $doVerify)) {
    $artifacts = @(Get-ImageFiles)
    $binFull = $artifacts[0].file
    $binBytes = $artifacts[0].bytes
    $binSha = $artifacts[0].sha256
    if ($doBuild) {
        # Only generated or previously confirmed images can be reused.
        Write-JsonFile (Join-Path $reportsRoot 'build-record.json') @{cmd=$buildCmd;images=$artifacts}
        $resources = Get-BuildResources
        $maps = @($postFiles | Where-Object Extension -eq '.map')
        $memory = @(Get-MemoryUsage $maps)
        $warnings = @($br.lines | Where-Object { $_ -match 'warning:' }).Count
        Set-Step 'build' 'PASS' "$binFull ($binBytes B), warnings=$warnings" $false @{
            maps=$memory;resources=$resources;cmd=$buildCmd;exit=0;bin=$binFull;bin_bytes=$binBytes;bin_sha256=$binSha;images=$artifacts;warnings=$warnings;log='build\build.log'
        }
    }
}
