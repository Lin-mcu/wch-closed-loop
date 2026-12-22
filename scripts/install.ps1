#requires -Version 5.1
<#
wch-closed-loop installer.

Typical use:
  # clone mode (recommended): clone the repo to %LOCALAPPDATA%\wch-closed-loop\skill and run:
  powershell -ExecutionPolicy Bypass -File scripts\install.ps1 -LinkAgents
  # release/zip mode: unzip anywhere and run the same command; the skill is copied to %LOCALAPPDATA%\wch-closed-loop\skill

What it does:
  1. copies the skill to the install dir unless already running from it (clone-in-place mode), skipping
     .git, dev, dist, reports, backups, runtime, *.local.json, *.zip
  2. -LinkAgents: creates a directory junction named wch-closed-loop in the OpenCode personal skills dir
     (%USERPROFILE%\.config\opencode\skills) and in every -AgentSkillDirs folder. Existing real folders or
     junctions pointing elsewhere are left untouched and reported. Other agents can read AGENTS.md/README.md
     from the install dir, or be pointed at it with their own skill path option.
  3. runs doctor.ps1 (-Fix only on request, unless -SkipDoctor); auto-install is limited to winget Python /
     cppcheck / make, pip pyserial and extracting a standalone WCH GCC archive found locally.
#>
param(
    [string]$InstallDir = '',
    [switch]$LinkAgents,
    [string[]]$AgentSkillDirs = @(),
    [switch]$SkipDoctor,
    [switch]$Fix,
    [switch]$NoFix,
    [string]$OfflineDir = ''
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
Initialize-Utf8Console

$skillRoot = Get-SkillRoot
if (-not $InstallDir) { $InstallDir = Join-Path (Get-DataRoot) 'skill' }
$src = (Resolve-Path -LiteralPath $skillRoot).Path.TrimEnd('\')
$dst = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')
$linkName = 'wch-closed-loop'

Write-Host ("wch-closed-loop installer (version " + (Get-SkillVersion) + ")")
Write-Host ("  source      : " + $src)
Write-Host ("  install dir : " + $dst)

if ($src.ToLowerInvariant() -ne $dst.ToLowerInvariant()) {
    if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Force -Path $dst | Out-Null }
    $excludeTop = @('.git', 'dev', 'dist', 'reports', 'backups', 'runtime', 'obj', '__pycache__')
    $excludePattern = '\.local\.json$|\.zip$|\.bundle$'
    Get-ChildItem -LiteralPath $src -Force | ForEach-Object {
        $name = $_.Name
        if ($_.PSIsContainer -and ($excludeTop -contains $name)) { return }
        if (-not $_.PSIsContainer -and ($name -match $excludePattern)) { return }
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $dst $name) -Recurse -Force
    }
    if (-not (Test-Path -LiteralPath (Join-Path $dst 'SKILL.md'))) {
        Write-Host 'ERROR: copy failed: SKILL.md missing in install dir'
        exit 1
    }
    Write-Host '  copied skill files (clone-in-place mode would skip this step)'
} else {
    Write-Host '  source equals install dir: using in place (clone mode)'
}

# -------------------------------------------------------------- optional agent skill junctions
if ($LinkAgents) {
    $parents = New-Object System.Collections.ArrayList
    [void]$parents.Add((Join-Path $env:USERPROFILE '.config\opencode\skills'))
    foreach ($d in $AgentSkillDirs) { if ($d) { [void]$parents.Add($d) } }
    foreach ($pRaw in $parents) {
        $p = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($pRaw)
        if (-not (Test-Path -LiteralPath $p)) {
            try { New-Item -ItemType Directory -Force -Path $p | Out-Null } catch { Write-Host ("[link] cannot create " + $p + " : " + $_.Exception.Message); continue }
        }
        $target = Join-Path $p $linkName
        if (Test-Path -LiteralPath $target) {
            $item = Get-Item -LiteralPath $target -Force
            $isReparse = (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
            if ($isReparse) {
                $cur = $item.Target
                if ($cur -is [array]) { $cur = $cur[0] }
                $same = $false
                if ($cur) {
                    try { $same = ([IO.Path]::GetFullPath($cur).TrimEnd('\').ToLowerInvariant() -eq $dst.ToLowerInvariant()) } catch { }
                }
                if ($same) { Write-Host ("[link] OK      " + $target + " -> " + $dst) }
                else { Write-Host ("[link] SKIP    " + $target + " (existing link points to " + $cur + "; remove it manually to relink)") }
            } else {
                Write-Host ("[link] SKIP    " + $target + " (existing real file/directory; remove it manually to relink)")
            }
            continue
        }
        try {
            New-Item -ItemType Junction -Path $target -Target $dst -ErrorAction Stop | Out-Null
            Write-Host ("[link] created " + $target + " -> " + $dst)
        } catch {
            $null = & cmd.exe /c mklink /J "$target" "$dst" 2>&1
            if (Test-Path -LiteralPath $target) { Write-Host ("[link] created (mklink) " + $target + " -> " + $dst) }
            else { Write-Host ("[link] FAILED  " + $target + " : " + $_.Exception.Message) }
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
    Write-Host ("doctor exit: " + $LASTEXITCODE)
} else {
    Write-Host 'doctor skipped (-SkipDoctor)'
}

Write-Host ''
Write-Host ("installed: wch-closed-loop " + (Get-SkillVersion) + " at " + $dst)
Write-Host 'next steps:'
Write-Host ("  1. doctor:  powershell -ExecutionPolicy Bypass -File `"" + (Join-Path $dst 'scripts\doctor.ps1') + "`" -Task base")
Write-Host ("  2. profile: copy " + (Join-Path $dst 'assets\profile_template.json') + " to <project>\wch-loop.profile.json and adjust build/bin/flash/serial for your project")
Write-Host ("  3. loop:    powershell -ExecutionPolicy Bypass -File `"" + (Join-Path $dst 'scripts\closed_loop.ps1') + "`" -ProfilePath <project>\wch-loop.profile.json -ProjectDir <project>")
exit 0
