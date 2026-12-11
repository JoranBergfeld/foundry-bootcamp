# Bootcamp doctor, project storage: grants every Foundry project identity Storage Blob Data Contributor on its lab's
# storage account. The portal stages File Search / toolbox uploads in that account as the project identity
# (ResourceMsiTokenDoesntHavePermissionsOnStorage otherwise); foundry-core.bicep originally granted it to lab3 and
# lab5 only. Assignment names reproduce bicep's guid(storage.id, project.id, roleDefinitionId), so later template
# runs see the same assignment instead of failing with RoleAssignmentExists. Without -Fix it only reports.
param(
    [switch]$Fix,

    # Limit to these participant resource groups, for example rg-labuser-0075.
    [string[]]$ResourceGroup,

    [ValidateRange(1, 128)]
    [int]$ThrottleLimit = 48
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$roleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
$tagValue = 'project-storage'

function Write-Step([string]$Message) { Write-Host "[doctor] $Message" -ForegroundColor Cyan }

Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
$doctor = Get-DoctorShare
$null = Get-DoctorToken arm

# ARM/bicep guid(): UUID v5 over the '-'-joined arguments with ARM's fixed namespace.
$armGuidText = {
    param([string[]]$Parts)
    $nb = ([Guid]'11fb06fb-712d-4ddd-98c7-e71bbd588830').ToByteArray()
    [Array]::Reverse($nb, 0, 4); [Array]::Reverse($nb, 4, 2); [Array]::Reverse($nb, 6, 2)
    $h = [Security.Cryptography.SHA1]::Create().ComputeHash($nb + [Text.Encoding]::UTF8.GetBytes(($Parts -join '-')))[0..15]
    $h[6] = ($h[6] -band 0x0F) -bor 0x50; $h[8] = ($h[8] -band 0x3F) -bor 0x80
    [Array]::Reverse($h, 0, 4); [Array]::Reverse($h, 4, 2); [Array]::Reverse($h, 6, 2)
    ([Guid]::new([byte[]]$h)).ToString()
}.ToString()

# --- Discover every Foundry bootcamp project and its identity.
$projects = [Collections.Generic.List[object]]::new()
$skip = $null
do {
    $options = @{ resultFormat = 'objectArray'; '$top' = 1000 }
    if ($skip) { $options['$skipToken'] = $skip }
    $query = "resources | where type =~ 'microsoft.cognitiveservices/accounts/projects' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | project id, subscriptionId, resourceGroup, name, principalId = tostring(identity.principalId)"
    $body = @{ query = $query; options = $options } | ConvertTo-Json -Depth 4
    $r = Invoke-DoctorArm -Method POST '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Body $body
    if ($r.Status -ne 200) { throw "Resource Graph query failed: HTTP $($r.Status) $($r.Content)" }
    $json = $r.Content | ConvertFrom-Json
    $json.data | ForEach-Object { $projects.Add($_) }
    $skip = if ($json.PSObject.Properties['$skipToken']) { $json.'$skipToken' } else { $null }
} while ($skip)
if ($ResourceGroup) { $projects = @($projects | Where-Object { $_.resourceGroup -in $ResourceGroup }) }
$projects = @($projects | Where-Object { $_.principalId })
$labs = @($projects | Group-Object subscriptionId, resourceGroup)
Write-Step "Foundry projects: $($projects.Count) in $($labs.Count) labs."

# --- Per lab: list the storage account's role assignments, then grant missing project identities.
$results = @($labs | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
    ${function:Get-ArmGuid} = [scriptblock]::Create($using:armGuidText)
    $first = $_.Group[0]
    $suffix = ($first.name -split '/')[0] -replace '^foundry-bootcamp-', ''
    $storageId = "/subscriptions/$($first.subscriptionId)/resourceGroups/$($first.resourceGroup)/providers/Microsoft.Storage/storageAccounts/st$suffix"
    $roleDef = "/subscriptions/$($first.subscriptionId)/providers/Microsoft.Authorization/roleDefinitions/$($using:roleId)"
    $r = Invoke-DoctorArm -Method GET "$storageId/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()"
    if ($r.Status -ne 200) {
        return [pscustomobject]@{ Lab = $first.resourceGroup; Rg = "/subscriptions/$($first.subscriptionId)/resourceGroups/$($first.resourceGroup)"; Missing = @(); Granted = 0; Errors = @("storage st${suffix}: HTTP $($r.Status)") }
    }
    $have = @(($r.Content | ConvertFrom-Json).value | Where-Object { ($_.properties.roleDefinitionId -split '/')[-1] -eq $using:roleId } | ForEach-Object { $_.properties.principalId })
    $missing = @($_.Group | Where-Object { $_.principalId -notin $have })
    $granted = 0; $errors = @()
    if ($using:Fix) {
        foreach ($p in $missing) {
            $name = Get-ArmGuid @($storageId, $p.id, $roleDef)
            $body = @{ properties = @{ roleDefinitionId = $roleDef; principalId = $p.principalId; principalType = 'ServicePrincipal' } } | ConvertTo-Json -Compress
            $g = Invoke-DoctorArm -Method PUT "$storageId/providers/Microsoft.Authorization/roleAssignments/${name}?api-version=2022-04-01" -Body $body
            if ($g.Status -in @(200, 201) -or $g.Content -match 'RoleAssignmentExists') { $granted++ } else { $errors += "$($p.name): HTTP $($g.Status) $($g.Content)" }
        }
    }
    [pscustomobject]@{ Lab = $first.resourceGroup; Rg = "/subscriptions/$($first.subscriptionId)/resourceGroups/$($first.resourceGroup)"; Missing = @($missing | ForEach-Object { ($_.name -split '/')[-1] }); Granted = $granted; Errors = $errors }
})

$broken = @($results | Where-Object { $_.Missing.Count -gt 0 })
$missingTotal = ($broken | ForEach-Object { $_.Missing.Count } | Measure-Object -Sum).Sum
Write-Step "Missing: $missingTotal project identities in $($broken.Count) labs."
$broken | Group-Object { ($_.Missing | Sort-Object) -join ',' } | Sort-Object Count -Descending | ForEach-Object { Write-Host "  $($_.Count) labs missing: $($_.Name)" }
# One line per affected lab, read by doctor.ps1 (named-labs adapter) and status-table.ps1.
$broken | Sort-Object Lab | ForEach-Object { Write-Host "  $($_.Lab): missing $(($_.Missing | Sort-Object) -join ',')" }
foreach ($e in $results | Where-Object { $_.Errors.Count -gt 0 }) { $e.Errors | ForEach-Object { Write-Warning "$($e.Lab): $_" } }
if (-not $Fix) { Write-Step 'Report only. Rerun with -Fix to grant them.'; return }

$fixed = @($results | Where-Object { $_.Granted -gt 0 } | ForEach-Object Rg | Sort-Object -Unique)
$tagged = @($fixed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
    $path = "$_/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
    $current = Invoke-DoctorArm -Method GET $path
    $existing = ''
    if ($current.Status -eq 200) { $tags = ($current.Content | ConvertFrom-Json).properties.tags; if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { $existing = $tags.DoctorFixed } }
    $value = (@($existing -split ',' | Where-Object { $_ }) + $using:tagValue | Sort-Object -Unique) -join ','
    $body = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 4 -Compress
    (Invoke-DoctorArm -Method PATCH $path -Body $body).Status
})
Write-Step "Granted $(($results | Measure-Object Granted -Sum).Sum) assignments; tagged $(@($tagged | Where-Object { $_ -eq 200 }).Count) resource groups DoctorFixed=$tagValue. Rerun without -Fix to verify."
