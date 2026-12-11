<#
.SYNOPSIS
    Start of day: gives the signed-in organizer the data-plane roles the doctor's checks need, once, at tenant root.
.DESCRIPTION
    Management-group Owner is control plane only: without data roles every Search, Storage and Foundry check returns
    403 and is reported as 'unverified', so a sweep can't tell a broken lab from missing access. One assignment per
    role at the tenant root management group covers every event, every lab subscription and labs added later.
    Data bootcamp subscriptions get the same read access; that is accepted (the tenant is a throwaway lab tenant).

    Roles: Search Index Data Reader, Storage Blob Data Reader, Storage Table Data Reader (read-only) and Foundry User
    (agents, datasets, toolboxes, evaluation rules; it can also write Foundry content).
    Assignment names are guid(scope, principal, role), so reruns find them and add nothing.

    Without -Fix: reports which roles are missing and exits 1 if any are. With -Fix: grants them, then polls one lab's
    Search and Blob endpoints until they answer 2xx (new data roles take about 2-10 minutes), so the sweep that
    follows doesn't hit 403s. Needs Owner or User Access Administrator at the tenant root management group.
.EXAMPLE
    .\grant-organizer-data-roles.ps1              # detect
    .\grant-organizer-data-roles.ps1 -Fix         # grant and wait until the data plane answers
    .\grant-organizer-data-roles.ps1 -Fix -NoWait
#>
[CmdletBinding()]
param(
    [switch]$Fix,
    [switch]$NoWait,
    [int]$WaitMinutes = 15
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force

$roles = [ordered]@{
    'Search Index Data Reader'  = '1407120a-92aa-4202-b7e9-c0e197c71c8f'
    'Storage Blob Data Reader'  = '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
    'Storage Table Data Reader' = '76199698-9eea-4c19-bc75-cec21354c6b6'
    'Foundry User'              = '53ca6127-db72-4b80-b1b0-d745d6d5456d'
}

# The principal comes from the ARM token's oid claim: no Graph call, so this works while a Graph login is stale.
$payload = (Get-DoctorToken -Resource arm).Split('.')[1].Replace('-', '+').Replace('_', '/')
$payload += '=' * ((4 - $payload.Length % 4) % 4)
$claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
$principal = $claims.oid
$tenant = $claims.tid
$scope = "/providers/Microsoft.Management/managementGroups/$tenant"

function New-StableGuid([string]$Text) {
    [guid]::new([Security.Cryptography.MD5]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToString()
}

function Get-HeldRoles {
    $filter = [uri]::EscapeDataString("assignedTo('$principal')")
    $r = Invoke-DoctorArm "$scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=$filter" -ThrowOnError
    @($r.Json.value | Where-Object { $_.properties.scope -eq $scope } | ForEach-Object { ($_.properties.roleDefinitionId -split '/')[-1] })
}

$held = Get-HeldRoles
$missing = @($roles.Keys | Where-Object { $roles[$_] -notin $held })
$roles.Keys | ForEach-Object { [pscustomobject]@{ Role = $_; AtTenantRoot = if ($roles[$_] -in $held) { 'yes' } else { 'missing' } } } |
    Format-Table -AutoSize | Out-Host

if (-not $missing) { Write-Host "Organizer $principal holds every data role at tenant root ($tenant)." -ForegroundColor Green; exit 0 }
if (-not $Fix) { Write-Host "Missing: $($missing -join ', '). Rerun with -Fix to grant them at $scope." -ForegroundColor Yellow; exit 1 }

foreach ($name in $missing) {
    $roleId = $roles[$name]
    $assignment = New-StableGuid "$scope|$principal|$roleId"
    $body = @{ properties = @{
        roleDefinitionId = "/providers/Microsoft.Authorization/roleDefinitions/$roleId"
        principalId      = $principal
        principalType    = 'User'
    } }
    $r = Invoke-DoctorArm -Method PUT "$scope/providers/Microsoft.Authorization/roleAssignments/$($assignment)?api-version=2022-04-01" -Body $body
    if ($r.Status -in 200, 201 -or $r.Content -match 'RoleAssignmentExists') { Write-Host "  granted $name" }
    else { throw "Granting $name at $scope failed: HTTP $($r.Status) $($r.Content)" }
}
if ($NoWait) { exit 0 }

# Wait on one lab's data plane, so the next sweep doesn't report 403s while the grants propagate.
$lab = @(Invoke-DoctorResourceGraph "resources | where type =~ 'microsoft.search/searchservices' and resourceGroup startswith 'rg-labuser-' | join kind=inner (resources | where type =~ 'microsoft.storage/storageaccounts' | project subscriptionId, resourceGroup, storage = name) on subscriptionId, resourceGroup | project resourceGroup, search = name, storage | take 1")[0]
if (-not $lab) { Write-Warning 'No lab found to probe; grants made, not verified.'; exit 0 }
$probes = @(
    "https://$($lab.search).search.windows.net/indexes?api-version=2026-10-01&`$select=name"
    "https://$($lab.storage).blob.core.windows.net/?comp=list&maxresults=1"
)
$deadline = (Get-Date).AddMinutes($WaitMinutes)
do {
    Clear-DoctorTokenCache
    $codes = @($probes | ForEach-Object { (Invoke-DoctorRest $_ -MaxAttempts 1 -TimeoutSec 30).Status })
    Write-Host "  $(Get-Date -Format HH:mm:ss) $($lab.resourceGroup): search $($codes[0]), blob $($codes[1])"
    if (@($codes | Where-Object { $_ -lt 200 -or $_ -ge 300 }).Count -eq 0) {
        Write-Host 'Data plane answers; data roles are effective.' -ForegroundColor Green; exit 0
    }
    Start-Sleep -Seconds 30
} while ((Get-Date) -lt $deadline)
Write-Warning "Data plane still refuses after $WaitMinutes minutes. Run 'az account clear' and 'az login' for a fresh token, then rerun."
exit 1
