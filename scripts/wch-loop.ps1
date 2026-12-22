#requires -Version 5.1
# Forward named arguments unchanged to the standalone entry points.
param([string]$Action = 'run')
$exe = (Get-Process -Id $PID).Path
if ($Action -eq 'doctor') {
    & $exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'doctor.ps1') @args
} else {
    & $exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'closed_loop.ps1') -Action $Action @args
}
exit $LASTEXITCODE
