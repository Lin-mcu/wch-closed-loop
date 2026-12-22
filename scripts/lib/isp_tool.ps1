# Tested Windows x64 build. The upstream nightly URL moves; trust only this digest.
$script:IspBuild = 'nightly-20261115'
$script:IspHash = '4a38fbb0c8f535e0c0aece610dca18e6fcece3891f6d5ac58c8132e025a28d21'

function Get-IspRuntimePath {
    Join-Path (Get-DataRoot) "runtime\wchisp\$script:IspBuild\wchisp.exe"
}

function Find-IspTool($settings) {
    $path = Get-IspRuntimePath
    $bundled = Join-Path (Get-SkillRoot) 'third_party\wchisp\wchisp.exe'
    if ($settings.path) { $source='profile'; $path=Resolve-ExePath $settings.path 'wchisp.exe' }
    elseif ($env:WCHISP_PATH) { $source='WCHISP_PATH'; $path=Resolve-ExePath $env:WCHISP_PATH 'wchisp.exe' }
    elseif (Test-Path -LiteralPath $path -PathType Leaf) { $source='runtime' }
    elseif (Test-Path -LiteralPath $bundled -PathType Leaf) { $source='bundled'; $path=$bundled }
    else { $source='PATH'; $path=Get-CommandPath 'wchisp.exe' }
    if (!$path) {
        if ($source -ne 'PATH') { throw "Invalid wchisp path from $source. Correct the override." }
        return $null
    }
    if ([IO.Path]::GetExtension($path) -ne '.exe') { throw 'Expected a wchisp executable (.exe)' }
    $hash=Get-Sha256 $path
    $known=$hash -eq $script:IspHash
    if (!$hash -or (!$known -and $source -in 'runtime','bundled')) { throw "wchisp SHA256 mismatch: $path" }
    if ($settings.sha256 -and $settings.sha256 -ne $hash) { throw 'wchisp SHA256 differs from profile' }
    $version = if ($known) { $script:IspBuild } else { [Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileVersion }
    if (!$version) { $version='unknown' }
    return @{path=$path;version=$version;sha256=$hash;source=$source;tested_build=$known}
}

function Install-IspTool([string]$offline, [string]$url) {
    $ErrorActionPreference='Stop'
    $dest=Get-IspRuntimePath
    $dir=Split-Path -Parent $dest
    [void][IO.Directory]::CreateDirectory($dir)
    $tmp=Join-Path $dir ([guid]::NewGuid().ToString())
    try {
        if ($offline) {
            $exe=Join-Path $offline 'wchisp.exe'
            $zip=Join-Path $offline 'wchisp-win-x64.zip'
            if (Test-Path -LiteralPath $exe -PathType Leaf) { [IO.File]::Copy($exe,$tmp) }
        } else {
            if (!$url) { $url='https://github.com/ch32-rs/wchisp/releases/download/nightly/wchisp-win-x64.zip' }
            if ($url -notmatch '^https://') { throw 'Expected HTTPS ZIP URL' }
            $zip="$tmp.zip"
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip -TimeoutSec 90
        }
        if (!(Test-Path -LiteralPath $tmp)) {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archive=[IO.Compression.ZipFile]::OpenRead($zip)
            try {
                $entries=@($archive.Entries | Where-Object { $_.Name -eq 'wchisp.exe' })
                if ($entries.Count -ne 1 -or $entries[0].Length -gt 32MB) { throw 'Invalid wchisp ZIP' }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0],$tmp)
            } finally { $archive.Dispose() }
        }
        if ((Get-Sha256 $tmp) -ne $script:IspHash) {
            throw "wchisp SHA256 mismatch. Nightly may have changed. Supply $script:IspBuild via -OfflineDir."
        }
        $previous = "$tmp.previous"
        if ([IO.File]::Exists($dest)) {
            [IO.File]::Replace($tmp,$dest,$previous)
        } else {
            [IO.File]::Move($tmp,$dest)
        }
        try {
            if ((Get-Sha256 $dest) -ne $script:IspHash) { throw 'Installed wchisp SHA256 mismatch' }
        } catch {
            if ([IO.File]::Exists($previous)) {
                [IO.File]::Replace($previous,$dest,"$tmp.rejected")
                [IO.File]::Delete("$tmp.rejected")
            }
            throw
        }
        [IO.File]::Delete($previous)
    } finally {
        [IO.File]::Delete($tmp)
        [IO.File]::Delete("$tmp.zip")
    }
}
