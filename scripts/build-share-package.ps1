[CmdletBinding()]
param(
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

if (-not $OutputPath) {
    $OutputPath = Join-Path $Root 'dist\ViMax-Windows-Share.zip'
}
elseif (-not [System.IO.Path]::IsPathRooted($OutputPath)) {
    $OutputPath = Join-Path $Root $OutputPath
}

$excludedDirs = @('.git', '.venv', 'node_modules', '.vimax', '.working_dir', '.test', 'dist', 'data', 'outputs', 'projects', '__pycache__')
$excludedFiles = @('.env', '.env.local', '.env.share', '.env.share.local', 'configs\agent.local.yaml', 'configs\agent.local.json')

function Test-Excluded([string]$RelativePath) {
    $normalized = $RelativePath.Replace('/', '\').TrimStart('\')
    $parts = $normalized -split '\\'
    foreach ($part in $parts[0..([Math]::Max(0, $parts.Count - 1))]) {
        if ($excludedDirs -contains $part) { return $true }
    }
    if ($parts.Count -gt 0 -and ($parts[-1] -like '*.local.yaml' -or $parts[-1] -like '*.local.json')) { return $true }
    foreach ($file in $excludedFiles) {
        if ($normalized.Equals($file, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-SourceFiles {
    $isGit = $false
    try {
        & git -C $Root rev-parse --is-inside-work-tree *> $null
        $isGit = ($LASTEXITCODE -eq 0)
    } catch { }

    if ($isGit) {
        $listed = & git -C $Root -c core.quotepath=false ls-files --cached --others --exclude-standard
        if ($LASTEXITCODE -eq 0) {
            return @($listed | Where-Object { $_ -and -not (Test-Excluded $_) })
        }
    }

    $all = Get-ChildItem -LiteralPath $Root -Recurse -File -Force
    $result = @()
    foreach ($file in $all) {
        $relative = $file.FullName.Substring($Root.Length).TrimStart('\')
        if (-not (Test-Excluded $relative)) { $result += $relative }
    }
    return $result
}

$stageBase = Join-Path $env:TEMP ('vimax-share-' + [guid]::NewGuid().ToString('N'))
$packageRoot = Join-Path $stageBase 'ViMax'
New-Item -ItemType Directory -Force -Path $packageRoot | Out-Null

try {
    $files = Get-SourceFiles
    foreach ($relative in $files) {
        $source = Join-Path $Root $relative
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { continue }
        $target = Join-Path $packageRoot $relative
        $targetDir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $targetDir)) {
            New-Item -ItemType Directory -Force -Path $targetDir | Out-Null
        }
        Copy-Item -LiteralPath $source -Destination $target -Force
    }

    $version = '1.5.0'
    if (Test-Path -LiteralPath (Join-Path $Root 'pyproject.toml')) {
        $line = Select-String -LiteralPath (Join-Path $Root 'pyproject.toml') -Pattern '^version\s*=\s*"([^"]+)"' | Select-Object -First 1
        if ($line -and $line.Matches.Count -gt 0) { $version = $line.Matches[0].Groups[1].Value }
    }
    $commit = 'local'
    try {
        $short = & git -C $Root rev-parse --short HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $short) { $commit = $short.Trim() }
    } catch { }
    @(
        "ViMax share package $version ($commit)",
        "Created: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        'This package does not contain API keys, local settings, generated projects, or dependency caches.'
    ) | Set-Content -LiteralPath (Join-Path $packageRoot 'PACKAGE-INFO.txt') -Encoding UTF8

    $outputDir = Split-Path -Parent $OutputPath
    if (-not (Test-Path -LiteralPath $outputDir)) {
        New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
    }
    if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force }
    Compress-Archive -LiteralPath $packageRoot -DestinationPath $OutputPath -CompressionLevel Optimal

    $sizeMb = [Math]::Round((Get-Item -LiteralPath $OutputPath).Length / 1MB, 2)
    Write-Host "Created: $OutputPath ($sizeMb MB)" -ForegroundColor Green
} finally {
    if (Test-Path -LiteralPath $stageBase) {
        Remove-Item -LiteralPath $stageBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}
