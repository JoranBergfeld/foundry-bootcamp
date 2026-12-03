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
    # microsoft.foundry bundles agents, skills, toolboxes, projects and connections; evaluations ships separately.
    foreach ($extension in @('microsoft.foundry', 'azure.ai.evaluations')) {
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
    # Repository tests: Pester 5.5+ and the Az modules used by the provisioning hooks.
    $modules = @(
        @{ Name = 'Pester'; MinimumVersion = '5.5.0' },
        @{ Name = 'Az.Accounts'; MinimumVersion = '3.0.0' },
        @{ Name = 'Az.Resources'; MinimumVersion = '7.0.0' }
    )
    foreach ($module in $modules) {
        $present = Get-Module -ListAvailable -Name $module.Name |
            Where-Object { $_.Version -ge [version]$module.MinimumVersion }
        if (-not $present) {
            Install-Module -Name $module.Name -MinimumVersion $module.MinimumVersion -Repository PSGallery `
                -Scope CurrentUser -Force -SkipPublisherCheck -AllowClobber
        }
    }
    uv sync --locked
    if ($LASTEXITCODE -ne 0) { throw 'Python dependency installation failed.' }
    uv run --locked python -m ipykernel install --user --name bootcamp-s5 --display-name 'Python (bootcamp-s5)'
    if ($LASTEXITCODE -ne 0) { throw 'Jupyter kernel registration failed.' }
    Write-Host 'Tools ready. Authentication and Azure deployment are deliberately not started.'
} finally {
    Pop-Location
}
