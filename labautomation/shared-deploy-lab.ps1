<#
.SYNOPSIS
Deploys the Lab 06 (Govern it) governance hub once per subscription, and never fails the event.
.DESCRIPTION
MicroHack runs this hook once per subscription, in parallel, after every lab's resource group and RBAC exist and before
any deploy-lab.ps1. AllowedEntraUserIds holds every participant in the subscription. If the hook throws in any
subscription, MicroHack runs no deploy-lab.ps1 at all. Only Lab 06 uses the hub, so the hook runs govern-deploy.ps1
and turns any failure into one warning: Labs 01-05 deploy as usual, deploy-lab.ps1 leaves the participants' projects
unconnected, and no Lab 06 values are published. Redeploying the event reruns this hook, which converges.
#>
param(
    [Parameter(Mandatory=$true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory=$true)]
    [string]$PreferredLocation,

    [Parameter(Mandatory=$false)]
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

try {
    # Every value is collected before any is published, so a failure after the first one publishes none.
    $credentials = @(& (Join-Path $PSScriptRoot 'govern-deploy.ps1') -SubscriptionId $SubscriptionId `
        -PreferredLocation @($PreferredLocation -split ',') -AllowedEntraUserIds $AllowedEntraUserIds)
} catch {
    Write-Warning ("Lab 06 (Govern it) is unavailable in subscription ${SubscriptionId}: $($_.Exception.Message) " +
        'Labs 01-05 are unaffected. Fix the cause and redeploy the event to add Lab 06; resources created so far are kept and reused.')
    return
}
$credentials
