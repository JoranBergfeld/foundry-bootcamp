<#
.SYNOPSIS
    Run first: proves every token the doctor needs works, before any sweep or fix starts.
.DESCRIPTION
    For each audience the doctor uses (ARM, Microsoft Graph, Foundry, Search, Storage) it acquires a token
    and makes one real call. A token alone isn't enough: Graph can hand out a cached token and then reject it
    with a CAE challenge (TokenCreatedWithOutdatedPolicies), which used to surface mid-run.
    Data-plane audiences have no tenant-wide endpoint: they are probed against -FoundryEndpoint, -SearchEndpoint
    and -StorageEndpoint, or else against one lab found through Resource Graph. An audience that could not be
    probed is reported as 'unverified', never 'ok'.
    Token lifetimes come from the az CLI's expiry metadata. On failure it prints the exact `az login` command to fix
    it and exits 1. Read-only.
.EXAMPLE
    .\preflight-auth.ps1                       # all audiences, data plane probed on one discovered lab
    .\preflight-auth.ps1 -Skip Search,Storage  # only what the next script needs
    .\preflight-auth.ps1 -SearchEndpoint https://srch-abc.search.windows.net -NoDiscovery
#>
[CmdletBinding()]
param(
    [string]$ManagementGroup,
    [ValidateSet('Arm', 'Graph', 'Foundry', 'Search', 'Storage')]
    [string[]]$Skip = @(),
    # A token valid for less than this is refreshed by a new login before a long sweep.
    [int]$MinValidMinutes = 20,
    # Foundry account or project endpoint, for example https://foundry-bootcamp-abc.services.ai.azure.com.
    [string]$FoundryEndpoint,
    # Search service endpoint, for example https://srch-abc.search.windows.net.
    [string]$SearchEndpoint,
    # Blob endpoint, for example https://stabc.blob.core.windows.net.
    [string]$StorageEndpoint,
    # Don't look up a lab through Resource Graph for endpoints that weren't passed.
    [switch]$NoDiscovery
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force

$account = az account show -o json 2>$null | ConvertFrom-Json
if (-not $account) {
    Write-Host 'Not signed in. Run: az login --tenant <event tenant>' -ForegroundColor Red
    exit 1
}
$tenant = $account.tenantId

$checks = [ordered]@{
    Arm     = @{ Resource = 'arm';     Url = 'https://management.azure.com/'; Probe = 'https://management.azure.com/subscriptions?api-version=2022-12-01&$top=1'; DataPlane = $false }
    Graph   = @{ Resource = 'graph';   Url = 'https://graph.microsoft.com/';  Probe = 'https://graph.microsoft.com/v1.0/me?$select=id'; DataPlane = $false }
    Foundry = @{ Resource = 'foundry'; Url = 'https://ai.azure.com/';         Probe = $null; DataPlane = $true }
    Search  = @{ Resource = 'search';  Url = 'https://search.azure.com/';     Probe = $null; DataPlane = $true }
    Storage = @{ Resource = 'storage'; Url = 'https://storage.azure.com/';    Probe = $null; DataPlane = $true }
}

$source = 'parameters'
if (-not $NoDiscovery -and 'Arm' -notin $Skip -and
    ((-not $FoundryEndpoint -and 'Foundry' -notin $Skip) -or (-not $SearchEndpoint -and 'Search' -notin $Skip) -or (-not $StorageEndpoint -and 'Storage' -notin $Skip))) {
    try {
        $scope = Get-DoctorLabScope -ManagementGroup $ManagementGroup
        $lab = Invoke-DoctorResourceGraph "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | project subscriptionId, resourceGroup, subdomain = tostring(properties.customSubDomainName)" -Subscription $scope.Subscriptions |
            Select-DoctorLabRow -Scope $scope | Select-Object -First 1
        if ($lab) {
            $source = "lab $($lab.resourceGroup)"
            if (-not $FoundryEndpoint -and $lab.subdomain) { $FoundryEndpoint = "https://$($lab.subdomain).services.ai.azure.com" }
            $neighbours = @(Invoke-DoctorResourceGraph "resources | where subscriptionId == '$($lab.subscriptionId)' and resourceGroup =~ '$($lab.resourceGroup)' and type in~ ('microsoft.search/searchservices', 'microsoft.storage/storageaccounts') | project type, name")
            $search = @($neighbours | Where-Object type -eq 'microsoft.search/searchservices')[0]
            $storage = @($neighbours | Where-Object type -eq 'microsoft.storage/storageaccounts')[0]
            if (-not $SearchEndpoint -and $search) { $SearchEndpoint = "https://$($search.name).search.windows.net" }
            if (-not $StorageEndpoint -and $storage) { $StorageEndpoint = "https://$($storage.name).blob.core.windows.net" }
        }
    } catch { Write-Warning "Could not discover a lab for data-plane probes: $($_.Exception.Message)" }
}
if ($FoundryEndpoint) {
    $base = $FoundryEndpoint.TrimEnd('/')
    $checks.Foundry.Probe = if ($base -match '/api/projects/[^/]+$') { "$base/agents?api-version=v1&limit=1" } else { "$base/api/projects/lab1/agents?api-version=v1&limit=1" }
}
if ($SearchEndpoint) { $checks.Search.Probe = "$($SearchEndpoint.TrimEnd('/'))/indexes?api-version=2026-10-01&`$select=name" }
if ($StorageEndpoint) { $checks.Storage.Probe = "$($StorageEndpoint.TrimEnd('/'))/?comp=list&maxresults=1" }

$results = foreach ($name in $checks.Keys) {
    if ($name -in $Skip) { continue }
    $c = $checks[$name]
    $status = 'ok'; $detail = ''; $minutes = $null
    try {
        $info = Get-DoctorTokenInfo $c.Resource
        $minutes = [int]($info.ExpiresOn - [DateTimeOffset]::UtcNow).TotalMinutes
    } catch {
        $status = 'fail'; $detail = (("$($_.Exception.Message)").Trim() -split "`n")[0]
    }
    if ($status -eq 'ok') {
        if (-not $c.Probe) {
            $status = 'unverified'; $detail = 'token issued, no endpoint to probe (pass -' + $name + 'Endpoint)'
        } else {
            $r = Invoke-DoctorRest -Uri $c.Probe -Resource $c.Resource -MaxAttempts 3 -TimeoutSec 60
            # Data plane: 401 means the token was rejected; 403/404 means it was accepted and the role is a per-lab matter.
            $accepted = ($r.Status -ge 200 -and $r.Status -lt 300) -or ($c.DataPlane -and $r.Status -in 403, 404)
            if (-not $accepted) {
                $status = if ($r.Status -eq 401 -or -not $c.DataPlane) { 'fail' } else { 'unverified' }
                $detail = "probe HTTP $($r.Status) ($($r.Error))"
                if ($r.Content -match 'TokenCreatedWithOutdatedPolicies|InteractionRequired|claims') { $status = 'fail'; $detail += ' (CAE challenge: cached token revoked)' }
            } elseif ($c.DataPlane) {
                $detail = "probed $(([uri]$c.Probe).Host): HTTP $($r.Status)"
                if ($r.Status -eq 403) { $detail += ' (check grant-organizer-data-roles.ps1 -ManagementGroup <event-id>)' }
            }
        }
        if ($status -eq 'ok' -and $minutes -lt $MinValidMinutes) { $status = 'expiring'; $detail = "valid $minutes min" }
    }
    [pscustomobject]@{ Audience = $name; Status = $status; ValidMinutes = $minutes; Detail = $detail; Resource = $c.Url }
}

$results | Format-Table Audience, Status, ValidMinutes, Detail -AutoSize | Out-Host
$bad = @($results | Where-Object Status -in 'fail', 'expiring')
$unverified = @($results | Where-Object Status -eq 'unverified')
if ($bad.Count -eq 0) {
    if ($unverified.Count) {
        Write-Host "Auth preflight passed as $($account.user.name) in tenant $tenant, but $($unverified.Audience -join ', ') could not be probed (endpoints from $source). Pass -FoundryEndpoint/-SearchEndpoint/-StorageEndpoint to verify." -ForegroundColor Yellow
    } else {
        Write-Host "Auth preflight OK as $($account.user.name) in tenant $tenant (data plane probed via $source)." -ForegroundColor Green
    }
    exit 0
}

# One login with all failing scopes. Graph CAE needs a fresh interactive login; a login in another console
# doesn't refresh this process's cache.
Write-Host "`nFix, then rerun this preflight:" -ForegroundColor Yellow
foreach ($b in $bad) {
    Write-Host "  az login --tenant $tenant --scope $($b.Resource.TrimEnd('/'))/.default"
}
exit 1
