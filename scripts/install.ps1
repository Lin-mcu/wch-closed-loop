#requires -Version 5.1
# Git clones stay in place. Extracted releases are copied to the user runtime.
# -LinkAgents detects existing agent homes. -Agents takes a comma-separated list.
param(
    [string]$InstallDir = '',
    [switch]$LinkAgents,
    [string]$Agents = '',
    [string[]]$AgentSkillDirs = @(),
    [switch]$SkipDoctor,
    [switch]$Fix,
    [switch]$NoFix,
    [string]$OfflineDir = ''
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
Initialize-Utf8Console
$ErrorActionPreference = 'Stop'
$failed = $false
$agentHomes = [ordered]@{
    codex = '.codex'
    opencode = '.config\opencode'
    claude = '.claude'
}
$requested = @($Agents -split ',' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
foreach ($agent in $requested) {
    if (!$agentHomes.Contains($agent)) { throw "Unknown agent '$agent'. Use codex,opencode,claude or -AgentSkillDirs." }
}

$skillRoot = Get-SkillRoot
if (-not $InstallDir) {
    $InstallDir = if (Test-Path -LiteralPath (Join-Path $skillRoot '.git')) { $skillRoot } else { Join-Path (Get-DataRoot) 'skill' }
}
$src = (Resolve-Path -LiteralPath $skillRoot).Path.TrimEnd('\')
$dst = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')
$linkName = 'wch-closed-loop'

Write-Host ("wch-closed-loop installer (version " + (Get-SkillVersion) + ")")
Write-Host ("  source      : " + $src)
Write-Host ("  install dir : " + $dst)

if ($src.ToLowerInvariant() -ne $dst.ToLowerInvariant()) {
    . (Join-Path $PSScriptRoot 'lib\deploy.ps1')
    Copy-LoopRelease $src $dst
    if (-not (Test-Path -LiteralPath (Join-Path $dst 'SKILL.md'))) {
        Write-Host 'ERROR: copy failed: SKILL.md missing in install dir'
        exit 1
    }
    Write-Host '  copied skill files (clone-in-place mode would skip this step)'
} else {
    Write-Host '  source equals install dir: using in place (clone mode)'
}

# -------------------------------------------------------------- optional agent skill junctions
if ($LinkAgents -or $requested.Count -or $AgentSkillDirs.Count) {
    $parents = @($AgentSkillDirs)
    if (!$requested.Count -and $LinkAgents) {
        $requested = @($agentHomes.Keys | Where-Object {
            Test-Path -LiteralPath (Join-Path $env:USERPROFILE $agentHomes[$_]) -PathType Container
        })
    }
    foreach ($agent in $requested) {
        $rel = if ($agent -eq 'codex') { '.agents\skills' } else { $agentHomes[$agent] + '\skills' }
        $parents += Join-Path $env:USERPROFILE $rel
    }
    if (!$parents.Count) {
        Write-Host '[link] No agent home detected. Use -Agents codex,opencode,claude or -AgentSkillDirs <parent>.'
        $failed=$true
    }
    foreach ($pRaw in ($parents | Sort-Object -Unique)) {
        try {
            $p = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($pRaw)
            $target = Join-Path $p $linkName
            if ($target -eq $dst) { Write-Host "[link] Already in skills folder: $target"; continue }
            if ($target.StartsWith($dst + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Recursive link refused' }
            [void][IO.Directory]::CreateDirectory($p)
            $item = Get-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
            if ($item) {
                if ($item.LinkType -in 'Junction','SymbolicLink' -and @($item.Target)[0] -eq $dst -and
                    (Test-Path -LiteralPath (Join-Path $target 'SKILL.md') -PathType Leaf)) {
                    Write-Host "[link] OK $target -> $dst"
                    continue
                }
                Write-Host "[link] SKIP $target already exists. Kept existing folder or different link."
                $failed=$true
                continue
            }
            [void](New-Item -ItemType Junction -Path $target -Target $dst)
            if (!(Test-Path -LiteralPath (Join-Path $target 'SKILL.md') -PathType Leaf)) { throw 'Link verification failed' }
            Write-Host "[link] Created $target -> $dst"
        } catch {
            Write-Host "[link] FAILED $pRaw : $_"
            $failed=$true
        }
    }
}

# -------------------------------------------------------------- doctor
if (-not $SkipDoctor) {
    $doctorArgs = @('-File', (Join-Path $dst 'scripts\doctor.ps1'))
    if ($Fix -and !$NoFix) { $doctorArgs += '-Fix' } else { $doctorArgs += @('-Task','base') }
    if ($OfflineDir) { $doctorArgs += @('-OfflineDir', $OfflineDir) }
    Write-Host ("--- running doctor" + $(if ($Fix -and !$NoFix) { ' -Fix' } else { '' }) + " ---")
    & powershell.exe -NoProfile -ExecutionPolicy Bypass @doctorArgs
    if ($LASTEXITCODE) { $failed=$true }
    Write-Host ("doctor exit: " + $LASTEXITCODE)
} else {
    Write-Host 'doctor skipped (-SkipDoctor)'
}

Write-Host ''
Write-Host "Skill location: $dst"
if ($failed) { Write-Host 'Setup incomplete. Review messages above.'; exit 1 }
Write-Host 'Ready. Open a new agent session and select wch-closed-loop.'
exit 0
