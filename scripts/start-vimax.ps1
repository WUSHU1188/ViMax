[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$NoBrowser,
    [switch]$SkipInstall
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

if ($Port -le 0) {
    $Port = if ($env:VIMAX_WEB_PORT) { [int]$env:VIMAX_WEB_PORT } else { 4173 }
}
$ListenHost = if ($env:VIMAX_WEB_HOST) { $env:VIMAX_WEB_HOST } else { '127.0.0.1' }
$BrowserHost = if ($ListenHost -in @('0.0.0.0', '::')) { '127.0.0.1' } else { $ListenHost }
$Url = "http://${BrowserHost}:$Port"

function Write-Step([string]$Message) {
    Write-Host "`n[ViMax] $Message" -ForegroundColor Cyan
}

function Find-Python312 {
    $candidates = @()
    $venvPython = Join-Path $Root '.venv\Scripts\python.exe'
    if (Test-Path -LiteralPath $venvPython) {
        $candidates += ,@($venvPython)
    }
    if ($env:VIMAX_PYTHON_CMD) {
        $candidates += ,@($env:VIMAX_PYTHON_CMD)
    }
    foreach ($name in @('python', 'python3', 'python3.12')) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd -and $cmd.Source) { $candidates += ,@($cmd.Source) }
    }
    $py = Get-Command py -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($py -and $py.Source) { $candidates += ,@($py.Source, '-3.12') }
    $known = 'C:\Users\Administrator\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe'
    if (Test-Path -LiteralPath $known) { $candidates += ,@($known) }

    foreach ($candidate in $candidates) {
        $command = $candidate[0]
        $prefix = @()
        if ($candidate.Count -gt 1) { $prefix = @($candidate[1..($candidate.Count - 1)]) }
        try {
            $raw = & $command @prefix -c "import sys; print('{0}.{1}'.format(sys.version_info[0], sys.version_info[1]))" 2>$null
            if ($LASTEXITCODE -eq 0 -and $raw) {
                $version = [version](($raw | Select-Object -First 1).Trim())
                if ($version -ge [version]'3.12') {
                    return [pscustomobject]@{ Command = $command; Prefix = $prefix; Version = $version }
                }
            }
        } catch {
            continue
        }
    }
    throw 'Python 3.12 or newer was not found. Install it from https://www.python.org/downloads/ and run this launcher again.'
}

function Find-Node22 {
    $cmd = Get-Command node -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd -or -not $cmd.Source) {
        throw 'Node.js 22.19 or newer was not found. Install it from https://nodejs.org/ and run this launcher again.'
    }
    $raw = (& $cmd.Source --version).Trim().TrimStart('v')
    $version = [version]$raw
    if ($version -lt [version]'22.19.0') {
        throw "Node.js 22.19 or newer is required. Found $raw."
    }
    return $cmd.Source
}

try {
    try {
        $existing = Invoke-RestMethod -Uri "$Url/api/config" -TimeoutSec 2
        if ($existing.sections -and $existing.sections.llm) {
            Write-Step "ViMax is already running at $Url"
            if (-not $NoBrowser) { Start-Process $Url }
            exit 0
        }
    } catch {
        # No existing server on this port.
    }

    $nodeExe = Find-Node22

    if (-not $SkipInstall) {
        $venvPython = Join-Path $Root '.venv\Scripts\python.exe'
        if (-not (Test-Path -LiteralPath $venvPython)) {
            Write-Step 'Creating the Python virtual environment...'
            $python = Find-Python312
            & $python.Command @($python.Prefix) -m venv (Join-Path $Root '.venv')
            if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python virtual environment.' }
            $venvPython = Join-Path $Root '.venv\Scripts\python.exe'
        }

        $pipMarker = Join-Path $Root '.venv\.vimax-ready'
        $pyproject = Get-Item -LiteralPath (Join-Path $Root 'pyproject.toml')
        $needPythonInstall = -not (Test-Path -LiteralPath $pipMarker) -or
            $pyproject.LastWriteTimeUtc -gt (Get-Item -LiteralPath $pipMarker).LastWriteTimeUtc
        if ($needPythonInstall) {
            Write-Step 'Installing ViMax Python dependencies. This is only needed on the first run or after an update...'
            & $venvPython -m pip install --disable-pip-version-check --index-url https://pypi.org/simple -e .
            if ($LASTEXITCODE -ne 0) { throw 'Python dependency installation failed.' }
            Set-Content -LiteralPath $pipMarker -Value (Get-Date).ToString('o') -Encoding ASCII
        }

        $webDir = Join-Path $Root 'web'
        $webMarker = Join-Path $webDir 'node_modules\.vimax-ready'
        $packageLock = Get-Item -LiteralPath (Join-Path $webDir 'package-lock.json')
        $distIndex = Join-Path $webDir 'dist\index.html'
        $piPackage = Join-Path $webDir 'node_modules\@earendil-works\pi-coding-agent\package.json'
        $needWebInstall = -not (Test-Path -LiteralPath $distIndex) -or
            -not (Test-Path -LiteralPath $piPackage) -or
            -not (Test-Path -LiteralPath $webMarker) -or
            $packageLock.LastWriteTimeUtc -gt (Get-Item -LiteralPath $webMarker).LastWriteTimeUtc
        if ($needWebInstall) {
            Write-Step 'Installing and building the ViMax Web UI...'
            Push-Location $webDir
            try {
                & npm.cmd ci --include=optional --no-audit --no-fund
                if ($LASTEXITCODE -ne 0) { throw 'Web dependency installation failed.' }
                & npm.cmd run build
                if ($LASTEXITCODE -ne 0) { throw 'Web UI build failed.' }
                Set-Content -LiteralPath $webMarker -Value (Get-Date).ToString('o') -Encoding ASCII
            } finally {
                Pop-Location
            }
        }
    }

    $venvPython = Join-Path $Root '.venv\Scripts\python.exe'
    if (-not (Test-Path -LiteralPath $venvPython)) {
        throw 'Python dependencies are missing. Run the launcher without -SkipInstall first.'
    }

    $configDir = Join-Path $Root 'configs'
    $localConfig = Join-Path $configDir 'agent.local.yaml'
    if (-not (Test-Path -LiteralPath $localConfig)) {
        New-Item -ItemType Directory -Force -Path $configDir | Out-Null
        Copy-Item -LiteralPath (Join-Path $configDir 'agent.example.yaml') -Destination $localConfig
    }

    $env:VIMAX_WORKSPACE_ROOT = $Root
    $env:VIMAX_AGENT_ENTRY = Join-Path $Root 'main_agent.py'
    $env:VIMAX_PYTHON_CMD = $venvPython
    $env:VIMAX_WEB_HOST = $ListenHost
    $env:VIMAX_WEB_PORT = [string]$Port
    $env:PYTHONUTF8 = '1'
    $env:PYTHONIOENCODING = 'utf-8'

    Write-Step "Starting ViMax at $Url ..."
    $serverScript = Join-Path $Root 'web\server.mjs'
    $nodeProcess = Start-Process -FilePath $nodeExe -ArgumentList ('"' + $serverScript + '"') -WorkingDirectory $Root -NoNewWindow -PassThru

    $ready = $false
    for ($i = 0; $i -lt 160; $i++) {
        if ($nodeProcess.HasExited) { break }
        Start-Sleep -Milliseconds 250
        try {
            $probe = Invoke-WebRequest -UseBasicParsing -Uri $Url -TimeoutSec 1
            if ($probe.StatusCode -eq 200) { $ready = $true; break }
        } catch {
            # Server is still starting.
        }
    }

    if (-not $ready) {
        if (-not $nodeProcess.HasExited) { Stop-Process -Id $nodeProcess.Id -Force -ErrorAction SilentlyContinue }
        throw 'The ViMax Web server did not become ready. Check that the port is free and dependencies are installed.'
    }

    Write-Step "ViMax is ready. Open $Url in your browser. Press Ctrl+C here to stop the service."
    if (-not $NoBrowser) { Start-Process $Url }
    Wait-Process -Id $nodeProcess.Id
} catch {
    Write-Host "`n[ViMax] ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
