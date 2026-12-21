#requires -Version 5.1
<#
wch-closed-loop updater.

  update.ps1 -Check                 show installed version; in clone mode also list remote tags (git ls-remote)
  update.ps1                         clone mode: git pull --ff-only in the install dir, then re-run install.ps1
  update.ps1 -FromZip <zip>         release mode: unzip a release zip, sync skill files into the install dir, re-run install.ps1
  update.ps1 -FromDir <skill dir>   sync skill files from another skill folder (e.g. fresh git clone), re-run install.ps1

Common options: -InstallDir (default %LOCALAPPDATA%\wch-closed-loop\skill), -LinkAgents, -AgentSkillDirs,
                -SkipDoctor, -NoFix, -OfflineDir.
Only skill files are copied (never .git, dev, dist, reports, backups, runtime, *.local.json, *.zip).
#>
param(
    [string]$InstallDir = '',
    [string]$FromDir = '',
    [string]$FromZip = '',
    [string]$OfflineDir = '',
    [switch]$LinkAgents,
    [string[]]$AgentSkillDirs = @(),
    [switch]$SkipDoctor,
    [switch]$NoFix,
    [switch]$Check
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
Initialize-Utf8Console

if (-not $InstallDir) { $InstallDir = Join-Path (Get-DataRoot) 'skill' }
$dst = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')

function Get-DirVersion([string]$dir) {
    $v = Join-Path $dir 'VERSION'
    if (Test-Path -LiteralPath $v) { return (Get-Content -LiteralPath $v -Encoding UTF8 -TotalCount 1).Trim() }
    return 'not-installed'
}

function Copy-SkillFiles([string]$srcDir, [string]$dstDir) {
    if (-not (Test-Path -LiteralPath (Join-Path $srcDir 'SKILL.md'))) { throw ("not a skill source dir (SKILL.md missing): " + $srcDir) }
    if (-not (Test-Path -LiteralPath (Join-Path $dstDir 'scripts\install.ps1'))) { throw ("install dir is not initialized: " + $dstDir + " ; extract/clone the release first or run its scripts\install.ps1") }
    $srcFull = (Resolve-Path -LiteralPath $srcDir).Path.TrimEnd('\')
    if ($srcFull.ToLowerInvariant() -eq $dstDir.ToLowerInvariant()) { Write-Host 'source equals install dir: nothing to copy'; return }
    $excludeTop = @('.git', 'dev', 'dist', 'reports', 'backups', 'runtime', 'obj', '__pycache__')
    $excludePattern = '\.local\.json$|\.zip$|\.bundle$'
    Get-ChildItem -LiteralPath $srcFull -Force | ForEach-Object {
        $name = $_.Name
        if ($_.PSIsContainer -and ($excludeTop -contains $name)) { return }
        if (-not $_.PSIsContainer -and ($name -match $excludePattern)) { return }
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $dstDir $name) -Recurse -Force
    }
}

if ($Check) {
    Write-Host ("install dir : " + $dst)
    Write-Host ("installed   : wch-closed-loop " + (Get-DirVersion $dst))
    $git = Get-CommandPath 'git.exe'
    if ($git -and (Test-Path -LiteralPath (Join-Path $dst '.git'))) {
        $remote = Invoke-Exe -Exe $git -Arguments @('-C', $dst, 'remote', 'get-url', 'origin') -TimeoutSec 15
        if ($remote.code -eq 0) {
            Write-Host ("remote      : " + $remote.text.Trim())
            $ls = Invoke-Exe -Exe $git -Arguments @('-C', $dst, 'ls-remote', '--tags', '--refs', 'origin') -TimeoutSec 45
            if ($ls.code -eq 0) {
                $tags = @($ls.lines | ForEach-Object { (($_ -split "`t")[-1]) -replace '^refs/tags/', '' } | Sort-Object)
                if ($tags.Count -gt 0) { Write-Host ("remote tags : " + ($tags -join ', ')); Write-Host ("latest tag  : " + ($tags | Select-Object -Last 1)) }
                else { Write-Host 'remote tags : (none yet)' }
            } else { Write-Host ("ls-remote failed: " + (($ls.lines | Select-Object -Last 1))) }
        } else {
            Write-Host 'no git remote origin yet: add one (git remote add origin <url>) and re-run update.ps1 -Check'
        }
    } else {
        Write-Host 'mode        : not a git clone (release/zip install); compare VERSION with the release notes or use update.ps1 -FromZip <zip>'
    }
    exit 0
}

if ($FromZip) {
    if (-not (Test-Path -LiteralPath $FromZip -PathType Leaf)) { Write-Host ("ERROR: zip not found: " + $FromZip); exit 2 }
    $zip = (Resolve-Path -LiteralPath $FromZip).Path
    Write-Host ("zip sha256: " + (Get-Sha256 $zip) + "  " + $zip)
    $tmp = Join-Path $env:TEMP ("wch-loop-update-" + (Get-LocalStamp))
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
    $skill = Get-ChildItem -LiteralPath $tmp -Recurse -Depth 3 -Filter 'SKILL.md' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $skill) { Write-Host 'ERROR: zip does not contain SKILL.md'; exit 2 }
    $FromDir = Split-Path -Parent $skill.FullName
    Write-Host ("zip contains: wch-closed-loop " + (Get-DirVersion $FromDir))
}

if ($FromDir) {
    $newVer = Get-DirVersion $FromDir
    $oldVer = Get-DirVersion $dst
    Copy-SkillFiles -srcDir $FromDir -dstDir $dst
    Write-Host ("updated: " + $oldVer + " -> " + (Get-DirVersion $dst))
} else {
    $git = Get-CommandPath 'git.exe'
    if (-not $git -or -not (Test-Path -LiteralPath (Join-Path $dst '.git'))) {
        Write-Host ("ERROR: " + $dst + " is not a git clone; use -FromDir <new skill dir> or -FromZip <release.zip>")
        exit 2
    }
    $before = Get-DirVersion $dst
    $remote = Invoke-Exe -Exe $git -Arguments @('-C', $dst, 'remote', 'get-url', 'origin') -TimeoutSec 15
    if ($remote.code -ne 0) { Write-Host 'ERROR: no git remote origin configured in the install dir; add one first'; exit 2 }
    $r = Invoke-Exe -Exe $git -Arguments @('-C', $dst, 'pull', '--ff-only') -TimeoutSec 300
    Write-Host $r.text
    if ($r.code -ne 0) { Write-Host ("ERROR: git pull --ff-only failed (exit " + $r.code + ")"); exit $r.code }
    Write-Host ("version: " + $before + " -> " + (Get-DirVersion $dst))
}

# re-run install.ps1 from the updated install dir (link agents + doctor)
$instArgs = @{ InstallDir = $dst }
if ($LinkAgents) { $instArgs.LinkAgents = $true; if ($AgentSkillDirs.Count -gt 0) { $instArgs.AgentSkillDirs = $AgentSkillDirs } }
if ($SkipDoctor) { $instArgs.SkipDoctor = $true } else { if ($NoFix) { $instArgs.NoFix = $true }; if ($OfflineDir) { $instArgs.OfflineDir = $OfflineDir } }
& (Join-Path $dst 'scripts\install.ps1') @instArgs
exit 0
