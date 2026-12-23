#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$ProjectDir,
    [int]$TimeoutSec = 30,
    [string]$RunId = '',
    [int]$AfterAttempt = 0,
    [int]$BackgroundPid = 0
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\common.ps1')
Initialize-Utf8Console
if ($TimeoutSec -lt 1 -or $TimeoutSec -gt 600) { Write-Host 'ERROR: TimeoutSec must be 1..600'; exit 2 }
if (!(Test-Path -LiteralPath $ProjectDir -PathType Container)) { Write-Host 'ERROR: project directory not found'; exit 2 }
$file = Join-Path $ProjectDir '.wch-loop\temp\isp_prompt.json'
$started = [DateTime]::UtcNow
$deadline = $started.AddSeconds($TimeoutSec)
while ([DateTime]::UtcNow -lt $deadline) {
    try {
        $event = Read-JsonFile $file
        if ($event.run_id -match '^\d{8}_\d{6}_[a-f0-9]{6}$' -and (!$RunId -or $event.run_id -eq $RunId)) {
            $created = [DateTimeOffset]::Parse($event.created_utc).UtcDateTime
            if ($event.status -in 'completed','failed') {
                if ($RunId -or $created -ge $started) {
                    Write-Host ($event | ConvertTo-Json -Compress)
                    exit 3
                }
            } elseif ($event.pid -and (Get-Process -Id $event.pid -ErrorAction SilentlyContinue)) {
                $RunId = $event.run_id
                if ($event.status -eq 'waiting' -and $event.message -and $event.attempt -gt $AfterAttempt) {
                    $left = ([DateTimeOffset]::Parse($event.expires_utc).UtcDateTime - [DateTime]::UtcNow).TotalSeconds
                    if ($left -gt 0) {
                        $event | Add-Member NoteProperty remaining_s ([Math]::Ceiling($left)) -Force
                        Write-Host ($event | ConvertTo-Json -Compress)
                        exit 0
                    }
                }
            }
        }
    } catch { } # A concurrent update may briefly expose an incomplete file.
    if ($BackgroundPid -and !(Get-Process -Id $BackgroundPid -ErrorAction SilentlyContinue)) {
        Write-Host 'Background command ended. Check its result.'
        exit 3
    }
    Start-Sleep -Milliseconds 100
}
Write-Host "No ISP prompt observed within $TimeoutSec seconds. Check the background command output/result."
exit 2
