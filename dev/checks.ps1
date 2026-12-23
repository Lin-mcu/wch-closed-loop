#requires -Version 5.1
<#
Pre-release checks for the wch-closed-loop repository (run from anywhere):
  1. dev\check_utf8.py  (UTF-8 no BOM, .ps1 ASCII-only, no forbidden artifacts)
  2. PowerShell syntax parse for every *.ps1 (scripts\ and dev\)
  3. Python syntax parse for every *.py (ast.parse)
  4. JSON parse for every *.json under profiles\ and assets\
  5. required files exist; VERSION format; SKILL.md has YAML frontmatter name/description
  6. third_party\wlink\wlink.exe sha256 matches third_party\wlink\SHA256
Exit code 0 = all passed, 1 = failures.
#>
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\lib\common.ps1')
Initialize-Utf8Console

$repo = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.ArrayList
function Pass([string]$msg) { Write-Host ("[PASS] " + $msg) }
function Fail([string]$msg) { Write-Host ("[FAIL] " + $msg); [void]$failures.Add($msg) }

# locate python
$python = Find-Python
if (-not $python) { Fail 'python 3 not found (needed for the UTF-8 / syntax checks)'; Write-Host '=== checks: FAILED ==='; exit 1 }

# 1. UTF-8 / hygiene
$py = $python.path
$prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& $py (Join-Path $PSScriptRoot 'check_utf8.py')
$code = $LASTEXITCODE
$ErrorActionPreference = $prev
if ($code -eq 0) { Pass 'check_utf8.py' } else { Fail ("check_utf8.py exit " + $code) }

# 2. PowerShell syntax parse
$psErrors = 0
$psCount = 0
Get-ChildItem -LiteralPath (Join-Path $repo 'scripts') -Recurse -Filter '*.ps1' | ForEach-Object {
    $psCount++
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errs)
    if ($errs -and $errs.Count -gt 0) {
        $psErrors += $errs.Count
        Fail ("PowerShell parse error in " + $_.FullName + ": " + (($errs | ForEach-Object { $_.Message }) -join ' | '))
    }
}
Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' | ForEach-Object {
    $psCount++
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errs)
    if ($errs -and $errs.Count -gt 0) {
        $psErrors += $errs.Count
        Fail ("PowerShell parse error in " + $_.FullName + ": " + (($errs | ForEach-Object { $_.Message }) -join ' | '))
    }
}
if ($psErrors -eq 0) { Pass ("PowerShell syntax (" + $psCount + " files)") }

# 3. Python syntax
$pyErrors = 0; $pyCount = 0
$pyFiles = @()
$pyFiles += @(Get-ChildItem -LiteralPath (Join-Path $repo 'scripts') -Filter '*.py')
$pyFiles += @(Get-ChildItem -LiteralPath (Join-Path $repo 'assets') -Filter '*.py')
$pyFiles += @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.py')
foreach ($f in $pyFiles) {
    $pyCount++
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & $py -c "import ast,sys; ast.parse(open(sys.argv[1], encoding='utf-8').read())" $f.FullName 2>&1 | Out-Null
    $c = $LASTEXITCODE
    $ErrorActionPreference = $prev
    if ($c -ne 0) { $pyErrors++; Fail ("Python syntax error: " + $f.FullName) }
}
if ($pyErrors -eq 0) { Pass ("Python syntax (" + $pyCount + " files)") }

# 4. JSON parse
$jsonErrors = 0; $jsonCount = 0
foreach ($dir in @('profiles', 'assets')) {
    $d = Join-Path $repo $dir
    if (-not (Test-Path -LiteralPath $d)) { continue }
    Get-ChildItem -LiteralPath $d -Filter '*.json' | ForEach-Object {
        $jsonCount++
        try { $null = (Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { $jsonErrors++; Fail ("JSON parse error: " + $_.FullName + " :: " + $_.Exception.Message) }
    }
}
if ($jsonErrors -eq 0) { Pass ("JSON parse (" + $jsonCount + " files)") }

# 5. required files, VERSION, SKILL.md frontmatter
$required = @('SKILL.md', 'AGENTS.md', 'README.md', 'VERSION', 'CHANGELOG.md', 'LICENSE', 'NOTICE',
    'scripts\doctor.ps1', 'scripts\install.ps1', 'scripts\update.ps1', 'scripts\prune.ps1', 'scripts\closed_loop.ps1', 'scripts\serial_acceptance.py', 'scripts\isp_wait.py', 'scripts\wait_isp_prompt.ps1',
    'scripts\wch-loop.ps1','scripts\wch-loop.cmd','scripts\lib\common.ps1','scripts\lib\build.ps1', 'scripts\lib\static.ps1', 'scripts\lib\backup.ps1', 'scripts\lib\verify.ps1', 'scripts\lib\serial.ps1', 'scripts\lib\report.ps1', 'scripts\lib\isp.ps1', 'scripts\lib\isp_tool.ps1',
        'scripts\lib\project.ps1','scripts\lib\programmer.ps1','scripts\lib\runtime.ps1','scripts\network_capture.py','scripts\serial_capture.py','scripts\image_segments.py',
    'profiles\ch32v208_eth_rs485_mb.json', 'third_party\wlink\wlink.exe', 'third_party\wlink\SHA256',
    'third_party\wlink\LICENSE-MIT', 'third_party\wlink\LICENSE-APACHE', 'third_party\wlink\VERSION')
$missing = @()
foreach ($rel in $required) { if (-not (Test-Path -LiteralPath (Join-Path $repo $rel))) { $missing += $rel } }
if ($missing.Count -eq 0) { Pass 'required files' } else { Fail ("missing required files: " + ($missing -join ', ')) }

$ver = (Get-Content -LiteralPath (Join-Path $repo 'VERSION') -Encoding UTF8 -TotalCount 1).Trim()
if ($ver -match '^\d+\.\d+\.\d+([\-+][0-9A-Za-z.-]+)?$') { Pass ("VERSION " + $ver) } else { Fail ("VERSION is not SemVer: " + $ver) }
$skillMd = Get-Content -LiteralPath (Join-Path $repo 'SKILL.md') -Raw -Encoding UTF8
if ($skillMd -match '(?s)^---\s*\r?\n.*?name:\s*wch-closed-loop.*?\r?\n.*?description:\s*\S.*?\r?\n---') { Pass 'SKILL.md frontmatter (name/description)' }
else { Fail 'SKILL.md frontmatter must start with ---, contain name: wch-closed-loop and a non-empty description' }

# 6. wlink hash
$wlinkExe = Join-Path $repo 'third_party\wlink\wlink.exe'
$wlinkSha = Get-Content -LiteralPath (Join-Path $repo 'third_party\wlink\SHA256') -Encoding UTF8 -TotalCount 1
if ($wlinkSha) { $wlinkSha = $wlinkSha.Trim().Split(' ')[0].ToLowerInvariant() }
$actual = Get-Sha256 $wlinkExe
if ($wlinkSha -and $actual -and $wlinkSha -eq $actual) { Pass ("wlink.exe sha256 " + $actual.Substring(0, 16) + "...") }
else { Fail ("wlink.exe sha256 mismatch (recorded " + $wlinkSha + ", actual " + $actual + ")") }

if ($failures.Count -eq 0) {
    Write-Host '=== checks: PASSED ==='
    exit 0
} else {
    Write-Host ("=== checks: FAILED (" + $failures.Count + " issue(s)) ===")
    exit 1
}
