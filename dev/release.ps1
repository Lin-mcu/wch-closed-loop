#requires -Version 5.1
<#
Build the release zip for the current VERSION.

  dist\wch-closed-loop-v<version>.zip     (top folder wch-closed-loop-v<version>\ ; contains per-file SHA256SUMS)
  dist\SHA256SUMS.txt                     (sha256 of the zip, one line: "<sha256>  wch-closed-loop-v<version>.zip")

Excluded from the zip: .git, dev, dist, runtime, reports, backups, offline, *.local.json, *.zip, *.bundle, *.log.
Runs dev\checks.ps1 first unless -SkipChecks is given.
#>
param(
    [switch]$SkipChecks,
    [string]$OutDir = ''
)

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\lib\common.ps1')
Initialize-Utf8Console

$repo = Split-Path -Parent $PSScriptRoot
$ver = (Get-Content -LiteralPath (Join-Path $repo 'VERSION') -Encoding UTF8 -TotalCount 1).Trim()
if ($ver -notmatch '^\d+\.\d+\.\d+([\-+][0-9A-Za-z.-]+)?$') { Write-Host ("ERROR: VERSION is not SemVer: " + $ver); exit 2 }

if (-not $SkipChecks) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'checks.ps1')
    if ($LASTEXITCODE -ne 0) { Write-Host 'ERROR: checks failed; release aborted'; exit 1 }
}

if (-not $OutDir) { $OutDir = Join-Path $repo 'dist' }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

$name = 'wch-closed-loop-v' + $ver
$stageRoot = Join-Path $env:TEMP ('wch-loop-release-' + $ver + '-' + (Get-LocalStamp))
$stage = Join-Path $stageRoot $name
if (Test-Path -LiteralPath $stageRoot) { Remove-Item -LiteralPath $stageRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null

$excludeTop = @('.git','.wch-loop', 'dev', 'dist', 'runtime', 'reports', 'backups', 'offline', 'obj', '__pycache__')
$excludePattern = '\.local\.json$|\.zip$|\.bundle$|\.log$'
Get-ChildItem -LiteralPath $repo -Force | ForEach-Object {
    $n = $_.Name
    if ($_.PSIsContainer -and ($excludeTop -contains $n)) { return }
    if (-not $_.PSIsContainer -and ($n -match $excludePattern)) { return }
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $stage $n) -Recurse -Force
}
# drop any __pycache__ inside copied dirs
Get-ChildItem -LiteralPath $stage -Recurse -Directory -Filter '__pycache__' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

# per-file SHA256SUMS (LF newlines, forward slashes, sorted) inside the staged skill folder
$lines = New-Object System.Collections.ArrayList
Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($stage.Length + 1).Replace('\', '/')
    if ($rel -eq 'SHA256SUMS') { return }
    [void]$lines.Add(((Get-Sha256 $_.FullName) + '  ' + $rel))
}
$sumsText = ($lines -join "`n") + "`n"
[IO.File]::WriteAllText((Join-Path $stage 'SHA256SUMS'), $sumsText, (New-Object System.Text.UTF8Encoding($false)))

$zipPath = Join-Path $OutDir ($name + '.zip')
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = $null
try {
    $archive = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName | ForEach-Object {
        $entryName = $_.FullName.Substring($stageRoot.Length + 1).Replace('\', '/')
        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $archive,
            $_.FullName,
            $entryName,
            [System.IO.Compression.CompressionLevel]::Optimal
        )
    }
} catch {
    Write-Host ("ERROR: failed to create release zip: " + $_.Exception.Message)
    exit 1
} finally {
    if ($archive) { $archive.Dispose() }
}
if (-not (Test-Path -LiteralPath $zipPath)) { Write-Host 'ERROR: release zip was not created'; exit 1 }

$zipSha = Get-Sha256 $zipPath
$sumFile = Join-Path $OutDir 'SHA256SUMS.txt'
$existing = @()
if (Test-Path -LiteralPath $sumFile) { $existing = @(Get-Content -LiteralPath $sumFile -Encoding UTF8 | Where-Object { $_ -notmatch [regex]::Escape($name + '.zip') -and $_.Trim() -ne '' }) }
$existing += ($zipSha + '  ' + $name + '.zip')
[IO.File]::WriteAllText($sumFile, (($existing -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))

try { Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue } catch { }

Write-Host ("release: wch-closed-loop " + $ver)
Write-Host ("zip   : " + $zipPath)
Write-Host ("sha256: " + $zipSha)
Write-Host ("files : " + $lines.Count + " (per-file SHA256SUMS inside zip)")
Write-Host ("sums  : " + $sumFile)
exit 0
