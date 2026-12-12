# Bootcamp doctor, hub egress rollback (#120): undoes hub-nat-gateway-up.ps1 and puts the hub AKS cluster back on the
# AKS-managed load balancer for outbound traffic, as recorded before the change.
#
# The baseline comes from the NAT gateway's 'baseline-*' tags (written by the up script). Parameters override it.
# Order keeps an outbound path at every step:
#   1. az aks update --outbound-type loadBalancer (AKS recreates its outbound rule and managed outbound IP; egress still
#      leaves through the NAT gateway, which takes precedence while attached)
#   2. detach the NAT gateway from the subnets (egress moves back to the load balancer here)
#   3. remove the NAT IP/32 entries from the API server's authorized IP ranges (keeps everything else, including
#      entries a hub redeploy added after the up script ran)
#   4. delete the NAT gateway and its public IP(s), unless -KeepNatGateway
#   5. verify, including that every node is still Ready
#
# Safety: it only touches a NAT gateway tagged managed-by=bootcamp-doctor that serves no subnet outside this cluster.
# If the cluster is 'Failed' after an aks update, check 'az aks operation show-latest', then pass -RecoverFromFailed.
#
# The restored egress IP is new: AKS deletes its managed outbound IP when the up script runs, and Azure doesn't hand
# the same address back. Nothing in the tenant allowlists the old one (checked for #120). Existing outbound connections
# drop once. Run it when no lab is provisioning. Rerunning is safe. -WhatIf prints the plan only.
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$SubscriptionId = 'a13dfd75-30fe-4197-bca1-7272eb4ab9a2',
    [string]$ResourceGroup = 'microhack-hub-neth-rg',
    [string]$ClusterName = 'microhack-hub-neth-aks-cluster',
    [string]$NatGatewayName = 'microhack-hub-neth-natgw',

    # Overrides for the recorded baseline (needed only when the NAT gateway or its tags are gone).
    [ValidateRange(1, 100)]
    [int]$ManagedOutboundIpCount,
    [string[]]$AuthorizedIpRanges,

    [switch]$KeepNatGateway,

    # Continue from provisioningState 'Failed' (e.g. the up script's aks update failed). Check the cause first:
    # az aks operation show-latest -g <rg> -n <cluster>
    [switch]$RecoverFromFailed
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Write-Step([string]$Message) { Write-Host "[hub-nat] $Message" -ForegroundColor Cyan }

function Invoke-Az {
    $out = & az @args --only-show-errors -o json
    if ($LASTEXITCODE) { throw "az $($args -join ' ') failed (exit $LASTEXITCODE)." }
    if ($out) { ($out -join "`n") | ConvertFrom-Json }
}

function Get-AuthorizedRange($Cluster) {
    @(if ($Cluster.apiServerAccessProfile) { $Cluster.apiServerAccessProfile.authorizedIpRanges | Where-Object { $_ } })
}

# az omits unset properties, so StrictMode needs a guarded read.
function Get-SubnetNatId($Subnet) {
    $p = $Subnet.PSObject.Properties['natGateway']
    if ($p -and $p.Value) { $p.Value.id }
}

function Assert-ClusterState($Cluster) {
    $state = $Cluster.provisioningState
    if ($state -eq 'Succeeded') { return }
    if ($state -eq 'Failed' -and $RecoverFromFailed) { Write-Step "Cluster is 'Failed'; continuing because of -RecoverFromFailed."; return }
    if ($state -eq 'Failed') { throw "Cluster provisioningState is 'Failed'. Check 'az aks operation show-latest', fix the cause, then rerun with -RecoverFromFailed." }
    throw "Cluster provisioningState is '$state' (an operation is running); wait until it finishes."
}

function Test-NodesReady {
    $result = Invoke-Az aks command invoke @sub -g $ResourceGroup -n $ClusterName --command 'kubectl get nodes --no-headers'
    Write-Host $result.logs
    $lines = @("$($result.logs)" -split "`n" | Where-Object { $_.Trim() })
    $result.exitCode -eq 0 -and $lines.Count -and -not @($lines | Where-Object { ($_ -split '\s+')[1] -notmatch '^Ready' }).Count
}

# pwsh -File binds 'a,b' as one string.
$AuthorizedIpRanges = @($AuthorizedIpRanges | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$sub = @('--subscription', $SubscriptionId)
$tagPrefix = 'baseline-'

# --- Current state and baseline
Write-Step "Reading $ClusterName in $ResourceGroup ($SubscriptionId)."
$aks = Invoke-Az aks show @sub -g $ResourceGroup -n $ClusterName
Assert-ClusterState $aks
$clusterSubnets = @($aks.agentPoolProfiles | ForEach-Object { $_.PSObject.Properties['vnetSubnetId'] } | Where-Object { $_ -and $_.Value } | ForEach-Object { $_.Value } | Sort-Object -Unique)
$nat = @(Invoke-Az network nat gateway list @sub -g $ResourceGroup --query "[?name=='$NatGatewayName']") | Select-Object -First 1

# Only touch a gateway the up script created for this cluster, and only while it serves nothing but this cluster.
if ($nat) {
    $tags = $nat.PSObject.Properties['tags']
    $owned = $tags -and $tags.Value -and $tags.Value.PSObject.Properties['managed-by'] -and $tags.Value.'managed-by' -eq 'bootcamp-doctor'
    if (-not $owned) { throw "NAT gateway $NatGatewayName has no managed-by=bootcamp-doctor tag, so hub-nat-gateway-up.ps1 didn't create it. Not touching it." }
    $natSubnets = @(if ($nat.PSObject.Properties['subnets'] -and $nat.subnets) { $nat.subnets.id })
    $foreign = @($natSubnets | Where-Object { $_ -notin $clusterSubnets })
    if ($foreign) { throw "NAT gateway $NatGatewayName also serves subnet(s) outside $ClusterName`: $($foreign -join ', '). Resolve that by hand first." }
}

function Get-BaselineTag([string]$Name) {
    $tags = if ($nat) { $nat.PSObject.Properties['tags'] }
    if ($tags -and $tags.Value -and $tags.Value.PSObject.Properties["$tagPrefix$Name"]) { "$($tags.Value."$tagPrefix$Name")" }
}
$ipCount = if ($PSBoundParameters.ContainsKey('ManagedOutboundIpCount')) { $ManagedOutboundIpCount } else { Get-BaselineTag 'lb-managed-ip-count' }
$idleTimeout = Get-BaselineTag 'lb-idle-timeout'
$allocatedPorts = Get-BaselineTag 'lb-allocated-ports'

$natIps = @(if ($nat) { $nat.publicIpAddresses | ForEach-Object { (Invoke-Az network public-ip show --ids $_.id).ipAddress } })
$attachedSubnets = @(if ($nat -and $nat.PSObject.Properties['subnets'] -and $nat.subnets) { $nat.subnets.id })
$currentRanges = Get-AuthorizedRange $aks
# Remove only this NAT gateway's /32s from what is allowed now. A hub redeploy may have rewritten the list since the
# up script ran, so the recorded baseline (baseline-authorized-ip-ranges tag) is kept for reference only.
$baselineRanges = if ($PSBoundParameters.ContainsKey('AuthorizedIpRanges')) { $AuthorizedIpRanges }
else { @($currentRanges | Where-Object { $_ -notin @($natIps | ForEach-Object { "$_/32" }) }) }

$needOutbound = $aks.networkProfile.outboundType -ne 'loadBalancer'
if ($needOutbound -and -not $ipCount) { throw "No baseline: NAT gateway $NatGatewayName or its tags are missing. Pass -ManagedOutboundIpCount (and -AuthorizedIpRanges)." }
$needRanges = (@($currentRanges | Sort-Object) -join ',') -ne (@($baselineRanges | Sort-Object) -join ',')

if (-not $needOutbound -and -not $attachedSubnets -and -not $needRanges -and (-not $nat -or $KeepNatGateway)) {
    Write-Step 'Already on the load balancer with nothing left to remove; nothing to do.'
    return
}

$lbDetail = "managed outbound IPs: $ipCount"
if ($idleTimeout) { $lbDetail += ", idle timeout $idleTimeout min" }
if ($allocatedPorts -and $allocatedPorts -ne '0') { $lbDetail += ", ports/node $allocatedPorts" }
Write-Host ''
Write-Host 'Plan:'
Write-Host "  - outbound type : $($aks.networkProfile.outboundType) -> loadBalancer $(if ($needOutbound) { "($lbDetail)" } else { '(already)' })"
Write-Host "  - detach NAT    : $(if ($attachedSubnets) { ($attachedSubnets | ForEach-Object { ($_ -split '/')[-1] }) -join ', ' } else { 'no subnets attached' })"
Write-Host "  - authorized IPs: $(if ($needRanges) { "$($currentRanges -join ', ') -> $(if ($baselineRanges) { $baselineRanges -join ', ' } else { '(none)' })" } else { 'unchanged' })"
Write-Host "  - delete        : $(if ($nat -and -not $KeepNatGateway) { "$NatGatewayName + its public IP(s) $($natIps -join ', ')" } else { 'nothing' })"
Write-Host ''
if (-not $PSCmdlet.ShouldProcess($ClusterName, 'Move cluster egress back to the load balancer (existing outbound connections drop once)')) { return }

# --- 1. Tell AKS first; the attached NAT gateway keeps carrying traffic meanwhile.
if ($needOutbound) {
    $lbArgs = @('--outbound-type', 'loadBalancer', '--load-balancer-managed-outbound-ip-count', "$ipCount")
    if ($idleTimeout) { $lbArgs += @('--load-balancer-idle-timeout', $idleTimeout) }
    if ($allocatedPorts -and $allocatedPorts -ne '0') { $lbArgs += @('--load-balancer-outbound-ports', $allocatedPorts) }
    Write-Step 'Switching the outbound type back to loadBalancer (a few minutes).'
    $null = Invoke-Az aks update @sub -g $ResourceGroup -n $ClusterName --yes @lbArgs
}

# --- 2. Detach (egress moves to the load balancer here)
foreach ($subnetId in $attachedSubnets) {
    Write-Step "Detaching the NAT gateway from subnet $(($subnetId -split '/')[-1])."
    $null = Invoke-Az network vnet subnet update --ids $subnetId --remove natGateway
}

# --- 3. Authorized IP ranges
if ($needRanges) {
    if (-not $baselineRanges) { throw 'The baseline has no authorized IP ranges, and this script will not disable the API server allowlist. Set it by hand if that is really wanted.' }
    Write-Step "Restoring the API server's authorized IP ranges to $($baselineRanges -join ', ') (a few minutes)."
    $null = Invoke-Az aks update @sub -g $ResourceGroup -n $ClusterName --yes --api-server-authorized-ip-ranges ($baselineRanges -join ',')
}

# --- 4. Delete
if ($nat -and -not $KeepNatGateway) {
    $pipIds = @($nat.publicIpAddresses | ForEach-Object { $_.id })
    Write-Step "Deleting NAT gateway $NatGatewayName."
    $null = Invoke-Az network nat gateway delete @sub -g $ResourceGroup -n $NatGatewayName
    foreach ($pipId in $pipIds) {
        $pip = Invoke-Az network public-ip show --ids $pipId
        if (-not ($pip.tags -and $pip.tags.PSObject.Properties['managed-by'] -and $pip.tags.'managed-by' -eq 'bootcamp-doctor')) { Write-Step "Keeping public IP $($pip.name): not created by the up script."; continue }
        Write-Step "Deleting public IP $($pip.name)."
        $null = Invoke-Az network public-ip delete --ids $pipId
    }
}

# --- Verify
$aks = Invoke-Az aks show @sub -g $ResourceGroup -n $ClusterName
$stillAttached = @($clusterSubnets | Where-Object { Get-SubnetNatId (Invoke-Az network vnet subnet show --ids $_) })
$lbProfile = $aks.networkProfile.loadBalancerProfile
$egressIps = @(if ($lbProfile -and $lbProfile.effectiveOutboundIPs) { $lbProfile.effectiveOutboundIPs | ForEach-Object { (Invoke-Az network public-ip show --ids $_.id).ipAddress } })
$ranges = Get-AuthorizedRange $aks
Write-Step 'Checking that every node still reaches the API server over the load balancer.'
$nodesReady = Test-NodesReady
$ok = $aks.provisioningState -eq 'Succeeded' -and $aks.networkProfile.outboundType -eq 'loadBalancer' -and -not $stillAttached -and $nodesReady -and
    (@($ranges | Sort-Object) -join ',') -eq (@($baselineRanges | Sort-Object) -join ',')
Write-Host ''
Write-Host "outboundType     : $($aks.networkProfile.outboundType)"
Write-Host "managed IPs      : $(if ($lbProfile -and $lbProfile.managedOutboundIPs) { $lbProfile.managedOutboundIPs.count })"
Write-Host "egress IP(s)     : $($egressIps -join ', ')"
Write-Host "subnets with NAT : $($stillAttached.Count)"
Write-Host "nodes Ready      : $nodesReady"
Write-Host "authorized ranges: $($ranges -join ', ')"
if (-not $ok) { throw 'Verification failed; see above.' }
Write-Step 'Rolled back to the load balancer.'
