<#
.SYNOPSIS
Deploys the event's governance hub for Lab 06 (Govern it) once per event, and never fails the event.
.DESCRIPTION
MicroHack runs this opt-in hook once per event, in the event's lowest-GUID subscription, with the object IDs of every
event participant, before any deploy-lab.ps1. This bootcamp places one lab per subscription, so one hub per event
rather than per subscription keeps the event to one gateway and one set of central models. If the hook throws,
MicroHack stops the whole event's deployment. Only Lab 06 uses the hub, so the hook runs govern-deploy.ps1 and turns
any failure into one warning: Labs 01-05 deploy as usual, each participant's deploy-lab.ps1 leaves their projects
unconnected, and no Lab 06 values are published. Every value this hook publishes reaches every participant, so it
publishes only public hub names. Redeploying the event reruns this hook, which converges.
#>
param(
    [Parameter(Mandatory=$true)] [string]$SubscriptionId,
    [Parameter(Mandatory=$true)] [string[]]$PreferredLocation = @(),
    [Parameter(Mandatory=$false)] [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

try {
    # Every value is collected before any is published, so a failure after the first one publishes none.
    $credentials = @(& (Join-Path $PSScriptRoot 'govern-deploy.ps1') -SubscriptionId $SubscriptionId `
        -PreferredLocation $PreferredLocation -AllowedEntraUserIds $AllowedEntraUserIds)
} catch {
    Write-Warning ("Lab 06 (Govern it) is unavailable for this event: $($_.Exception.Message) Labs 01-05 are " +
        'unaffected. Fix the cause and redeploy the event to add Lab 06; resources created so far are kept and reused.')
    return
}
$credentials
