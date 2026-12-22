#requires -Version 5.1
<#
Prune old closed-loop run directories (reports\runs\<stamp>_<runid>) under a project's reports folder.
Keeps the newest -Keep run folders (default 30). Reports only: backups (data root \backups\<uid>)
are NEVER pruned. latest.json is left untouched (it just points at the most recent run).

  prune.ps1 -ProjectDir C:\path\to\project [-Keep 30] [-WhatIf]
  prune.ps1 -ReportsDir C:\path\to\project\reports [-Keep 30] [-WhatIf]
#>
param(
    [string]$ProjectDir = '',
    [string]$ReportsDir = '',
    [int]$Keep = 30,
    [switch]$WhatIf
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
Initialize-Utf8Console

if ($Keep -lt 1) { Write-Host 'ERROR: -Keep must be >= 1'; exit 2 }
if (!$ProjectDir) { $ProjectDir = (Get-Location).Path }
$root = Get-ReportsRoot (Resolve-Path -LiteralPath $ProjectDir -ErrorAction Stop).Path $ReportsDir
$runsDir = Get-ProjectOutput $root 'runs'
if (-not (Test-Path -LiteralPath $runsDir)) {
    Write-Host ("no runs directory: " + $runsDir)
    exit 0
}
$runs = @(Get-ChildItem -LiteralPath $runsDir -Directory | Where-Object { !$_.LinkType -and $_.Name -match '^\d{8}_\d{6}_[a-f0-9]{6}$' } | Sort-Object Name)
if ($runs.Count -le $Keep) {
    Write-Host ("runs: " + $runs.Count + " (keep " + $Keep + "): nothing to prune under " + $runsDir)
    exit 0
}
$remove = @($runs | Select-Object -First ($runs.Count - $Keep))
foreach ($d in $remove) {
    if ($WhatIf) { Write-Host ("would remove " + $d.FullName) }
    else {
        Remove-Item -LiteralPath $d.FullName -Recurse -Force
        Write-Host ("removed " + $d.Name)
    }
}
Write-Host ("kept " + $Keep + " newest run(s) under " + $runsDir + " ; backups are never pruned")
exit 0
