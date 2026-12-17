<#
.SYNOPSIS
    Report failed Search services in verified Foundry labs. Never cancel or delete resources.
.EXAMPLE
    .\fix-search-replace.ps1 -ManagementGroup $eventId
#>
[CmdletBinding()]
param(
    [string]$ManagementGroup,
    [string[]]$ResourceGroup,
    [switch]$Fix
)
foreach ($listParam in 'ResourceGroup') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
$ErrorActionPreference = 'Stop'
if ($Fix) { throw 'Search replacement is disabled. A failed service may still contain participant data.' }
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1')
$scope = Get-DoctorLabScope -ManagementGroup $ManagementGroup -ResourceGroup $ResourceGroup
$query = "resources | where type =~ 'microsoft.search/searchservices' and resourceGroup startswith 'rg-labuser-' and properties.provisioningState =~ 'failed' | project subscriptionId, resourceGroup, name"
$failed = @(Invoke-DoctorResourceGraph $query -Subscription $scope.Subscriptions | Select-DoctorLabRow -Scope $scope)
foreach ($service in $failed) {
    Write-Host "  $($service.resourceGroup): $($service.name) failed ($($service.subscriptionId))"
}
Write-Host "$($failed.Count) failed Search services. Detection only."
