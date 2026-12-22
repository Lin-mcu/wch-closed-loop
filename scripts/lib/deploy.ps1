# Merge release files without nesting existing scripts/scripts or touching user data.
function Copy-LoopRelease([string]$sourceDir, [string]$destinationDir) {
    if ($destinationDir.StartsWith($sourceDir + '\',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Destination cannot be inside the source folder.'
    }
    if (Test-Path -LiteralPath (Join-Path $destinationDir '.git')) {
        throw 'Destination is a Git checkout. Update it with git pull --ff-only.'
    }
    [void][IO.Directory]::CreateDirectory($destinationDir)
    foreach ($item in Get-ChildItem -LiteralPath $sourceDir -Force) {
        if ($item.Name -in '.git','.wch-loop','dev','dist','reports','backups','runtime','offline','obj','__pycache__' -or
            $item.Name -match '\.local\.json$|\.zip$|\.bundle$|\.log$') { continue }
        $dest = Join-Path $destinationDir $item.Name
        if ($item.PSIsContainer -and [IO.Directory]::Exists($dest)) {
            foreach ($child in Get-ChildItem -LiteralPath $item.FullName -Force) {
                Copy-Item -LiteralPath $child.FullName -Destination $dest -Recurse -Force
            }
        } else {
            Copy-Item -LiteralPath $item.FullName -Destination $destinationDir -Recurse -Force
        }
    }
}
