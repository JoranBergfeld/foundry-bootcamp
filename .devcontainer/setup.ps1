Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
    foreach ($tool in @('az', 'azd', 'uv')) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
            throw "Install $tool first; it is required by the devcontainer setup."
        }
    }
    $extensions = azd extension list -o json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect azd extensions.' }
    foreach ($extension in @('azure.ai.agents', 'azure.ai.skills', 'azure.ai.evaluations')) {
        $installed = $extensions | Where-Object { $_.id -eq $extension -and $_.installedVersion }
        if (-not $installed) {
            azd extension install $extension --no-prompt
            if ($LASTEXITCODE -ne 0) { throw "Cannot install azd extension $extension." }
        }
    }
    az bicep version --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        az bicep install --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw 'Cannot install Bicep.' }
    }
    uv sync --locked
    if ($LASTEXITCODE -ne 0) { throw 'Python dependency installation failed.' }
    uv run --locked python -m ipykernel install --user --name bootcamp-s5 --display-name 'Python (bootcamp-s5)'
    if ($LASTEXITCODE -ne 0) { throw 'Jupyter kernel registration failed.' }
    Write-Host 'Tools ready. Authentication and Azure deployment are deliberately not started.'
} finally {
    Pop-Location
}
