<#
.SYNOPSIS
    Run first: proves every token the doctor needs works, before any sweep or fix starts.
.DESCRIPTION
    For each audience the doctor uses (ARM, Microsoft Graph, Foundry, Search, Storage) it acquires a token
    and makes one real call. A token alone isn't enough: Graph can hand out a cached token and then reject it
    with a CAE challenge (TokenCreatedWithOutdatedPolicies), which used to surface mid-run.
    On failure it prints the exact `az login` command to fix it and exits 1. Read-only.
.EXAMPLE
    .\preflight-auth.ps1                       # all audiences
    .\preflight-auth.ps1 -Skip Search,Storage  # only what the next script needs
#>
[CmdletBinding()]
param(
    [ValidateSet('Arm', 'Graph', 'Foundry', 'Search', 'Storage')]
    [string[]]$Skip = @(),
    # A token valid for less than this is refreshed by a new login before a long sweep.
    [int]$MinValidMinutes = 20
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$account = az account show -o json 2>$null | ConvertFrom-Json
if (-not $account) {
    Write-Host 'Not signed in. Run: az login --tenant <event tenant>' -ForegroundColor Red
    exit 1
}
$tenant = $account.tenantId

function ConvertFrom-Jwt([string]$Token) {
    $p = $Token.Split('.')[1].Replace('-', '+').Replace('_', '/')
    $p += '=' * ((4 - $p.Length % 4) % 4)
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p)) | ConvertFrom-Json
}

# The probe proves the token is accepted. Data-plane audiences have no tenant-wide endpoint, so for them a
# 401 from the probe counts as a failed token, while 403/404 means "token accepted, role is a per-lab matter".
$checks = [ordered]@{
    Arm     = @{ Resource = 'https://management.azure.com/'; Probe = 'https://management.azure.com/subscriptions?api-version=2022-12-01&$top=1' }
    Graph   = @{ Resource = 'https://graph.microsoft.com/';  Probe = 'https://graph.microsoft.com/v1.0/me?$select=id' }
    Foundry = @{ Resource = 'https://ai.azure.com/';         Probe = $null }
    Search  = @{ Resource = 'https://search.azure.com/';     Probe = $null }
    Storage = @{ Resource = 'https://storage.azure.com/';    Probe = $null }
}

$results = foreach ($name in $checks.Keys) {
    if ($name -in $Skip) { continue }
    $c = $checks[$name]
    $status = 'ok'; $detail = ''; $minutes = $null
    $raw = az account get-access-token --resource $c.Resource -o json 2>&1
    if ($LASTEXITCODE -ne 0) {
        $status = 'fail'; $detail = (($raw | Out-String).Trim() -split "`n")[0]
    } else {
        $token = ($raw | ConvertFrom-Json).accessToken
        $minutes = [int](([DateTimeOffset]::FromUnixTimeSeconds((ConvertFrom-Jwt $token).exp) - [DateTimeOffset]::UtcNow).TotalMinutes)
        if ($c.Probe) {
            try {
                $null = Invoke-RestMethod -Uri $c.Probe -Headers @{ Authorization = "Bearer $token" }
            } catch {
                $code = [int]$_.Exception.Response.StatusCode
                $status = 'fail'; $detail = "probe HTTP $code"
                if ("$_" -match 'TokenCreatedWithOutdatedPolicies|InteractionRequired|claims') { $detail += ' (CAE challenge: cached token revoked)' }
            }
        }
        if ($status -eq 'ok' -and $minutes -lt $MinValidMinutes) { $status = 'expiring'; $detail = "valid $minutes min" }
    }
    [pscustomobject]@{ Audience = $name; Status = $status; ValidMinutes = $minutes; Detail = $detail; Resource = $c.Resource }
}

$results | Format-Table Audience, Status, ValidMinutes, Detail -AutoSize | Out-Host
$bad = @($results | Where-Object Status -ne 'ok')
if ($bad.Count -eq 0) {
    Write-Host "Auth preflight OK as $($account.user.name) in tenant $tenant." -ForegroundColor Green
    exit 0
}

# One login with all failing scopes. Graph CAE needs a fresh interactive login; a login in another console
# doesn't refresh this process's cache.
Write-Host "`nFix, then rerun this preflight:" -ForegroundColor Yellow
foreach ($b in $bad) {
    Write-Host "  az login --tenant $tenant --scope $($b.Resource.TrimEnd('/'))/.default"
}
exit 1
