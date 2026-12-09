#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroupName
)
Import-Module (Join-Path $PSScriptRoot 'Readiness.psm1') -Force
Test-LabReadiness -Lab 4 -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
