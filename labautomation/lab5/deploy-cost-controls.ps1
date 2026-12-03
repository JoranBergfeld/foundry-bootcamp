param(
    [Parameter(Mandatory = $true)][string[]]$ProjectResourceId,
    [datetimeoffset]$EndDate = '2027-12-03T00:00:00Z',
    [string]$ApplicationInsightsResourceId
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1') -Force
Sync-LabCostControls @PSBoundParameters
