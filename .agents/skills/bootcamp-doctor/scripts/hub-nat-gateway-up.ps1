# Bootcamp doctor, hub egress (#120): moves the MicroHack hub AKS cluster's outbound traffic from the AKS-managed load
# balancer (1 public IP, a fixed 1,024 TCP SNAT ports per node) to a user-assigned Azure NAT Gateway (64,512 ports per
# public IP, shared dynamically by all nodes). Parallel lab provisioning pins one job-runner node at 1,024 used ports and
# connections fail; this removes that per-node ceiling without touching any provisioning script.
#
# Order matters, so outbound traffic always has a path that the API server accepts:
#   1. record the baseline (NAT gateway tags + a local JSON file) for hub-nat-gateway-down.ps1
#   2. create the public IP(s) and the NAT gateway
#   3. add the NAT IP(s) to the API server's authorized IP ranges (AKS only auto-allows the load balancer's own IP), then
#      wait for the change to propagate (up to 2 minutes, per Microsoft)
#   4. attach the NAT gateway to the node subnets (egress moves to the NAT gateway here)
#   5. az aks update --outbound-type userAssignedNATGateway (AKS drops its outbound rule and managed outbound IP)
#   6. verify, including that every node is still Ready (kubelet reaches the API server over the NAT gateway)
#
# Existing outbound connections drop once. Run it when no lab is provisioning. Rerunning is safe: finished steps are
# skipped. -WhatIf prints the plan only. Roll back with hub-nat-gateway-down.ps1. If an aks update left the cluster
# 'Failed', check 'az aks operation show-latest', then rerun (up or down) with -RecoverFromFailed.
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$SubscriptionId = 'a13dfd75-30fe-4197-bca1-7272eb4ab9a2',
    [string]$ResourceGroup = 'microhack-hub-neth-rg',
    [string]$ClusterName = 'microhack-hub-neth-aks-cluster',
    [string]$NatGatewayName = 'microhack-hub-neth-natgw',

    [ValidateRange(1, 16)]
    [int]$PublicIpCount = 1,

    # NAT gateway default. Shorter than the load balancer's 30 minutes, so idle flows release their port sooner.
    [ValidateRange(4, 120)]
    [int]$IdleTimeoutMinutes = 4,

    [string]$BaselinePath,

    # Authorized IP range changes take up to 2 minutes to reach the API server; wait this long before moving egress.
    [ValidateRange(0, 900)]
    [int]$PropagationSeconds = 150,

    # Continue from provisioningState 'Failed' (e.g. an earlier run's aks update failed). Check the cause first:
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

# Nodes stay Ready only while kubelet reaches the API server over the new egress path; the run-command pod also
# pulls its image through it.
function Test-NodesReady {
    $result = Invoke-Az aks command invoke @sub -g $ResourceGroup -n $ClusterName --command 'kubectl get nodes --no-headers'
    Write-Host $result.logs
    $lines = @("$($result.logs)" -split "`n" | Where-Object { $_.Trim() })
    $result.exitCode -eq 0 -and $lines.Count -and -not @($lines | Where-Object { ($_ -split '\s+')[1] -notmatch '^Ready' }).Count
}

$sub = @('--subscription', $SubscriptionId)
$tagPrefix = 'baseline-'

# --- 1. Current state and baseline
Write-Step "Reading $ClusterName in $ResourceGroup ($SubscriptionId)."
$aks = Invoke-Az aks show @sub -g $ResourceGroup -n $ClusterName
Assert-ClusterState $aks
$network = $aks.networkProfile
# A hub redeploy (upstream CD, Bicep) can detach the NAT gateway and overwrite the authorized ranges while AKS still
# says userAssignedNATGateway, leaving the nodes without egress. In that case rerun the steps to repair it.
$alreadyNat = $network.outboundType -eq 'userAssignedNATGateway'
if (-not $alreadyNat -and $network.outboundType -ne 'loadBalancer') { throw "Expected outboundType 'loadBalancer', found '$($network.outboundType)'. This script only migrates from the load balancer." }

if (@($aks.agentPoolProfiles | Where-Object { -not $_.vnetSubnetId }).Count) { throw 'userAssignedNATGateway needs every node pool in your own (BYO) virtual network subnet.' }
$subnetIds = @($aks.agentPoolProfiles.vnetSubnetId | Sort-Object -Unique)
$authorized = @(if ($aks.apiServerAccessProfile) { $aks.apiServerAccessProfile.authorizedIpRanges | Where-Object { $_ } })

$nat = @(Invoke-Az network nat gateway list @sub -g $ResourceGroup --query "[?name=='$NatGatewayName']") | Select-Object -First 1
$baseline = $null
$baselineTags = @()
if ($nat) {
    $natTags = $nat.PSObject.Properties['tags']
    if (-not ($natTags -and $natTags.Value -and $natTags.Value.PSObject.Properties["${tagPrefix}outbound-type"])) {
        throw "NAT gateway $NatGatewayName exists but carries no baseline tags, so this script didn't create it. Stop."
    }
    # Resumed run: the first run already recorded the real baseline; don't overwrite it with a half-migrated state.
    Write-Step "NAT gateway $NatGatewayName exists from an earlier run; keeping its recorded baseline."
    # Changing the IPs of a gateway that already carries traffic would move egress to IPs the API server doesn't allow yet.
    $currentPips = @($nat.publicIpAddresses | ForEach-Object { ($_.id -split '/')[-1] } | Sort-Object)
    $wantedPips = @(1..$PublicIpCount | ForEach-Object { "$NatGatewayName-pip-$_" } | Sort-Object)
    $natInUse = @($subnetIds | Where-Object { (Get-SubnetNatId (Invoke-Az network vnet subnet show --ids $_)) -eq $nat.id }).Count
    if ($natInUse -and ($currentPips -join ',') -ne ($wantedPips -join ',')) {
        throw "NAT gateway $NatGatewayName already carries traffic with public IP(s) $($currentPips -join ', '). Rerun with -PublicIpCount $($currentPips.Count), finish the migration, then add IPs separately."
    }
    if ($alreadyNat) {
        $currentNatCidrs = @($nat.publicIpAddresses | ForEach-Object { "$((Invoke-Az network public-ip show --ids $_.id).ipAddress)/32" })
        $rangesOk = -not $authorized -or -not @($currentNatCidrs | Where-Object { $_ -notin $authorized }).Count
        if ($natInUse -eq $subnetIds.Count -and $rangesOk) { Write-Step 'Already on the NAT gateway: subnets attached and its IP(s) authorized; nothing to do.'; return }
        Write-Step "outboundType is userAssignedNATGateway but $($subnetIds.Count - $natInUse) subnet(s) are detached or the NAT IP(s) aren't authorized (e.g. after a hub redeploy); repairing."
    }
} elseif ($alreadyNat) {
    throw "Cluster is on userAssignedNATGateway but NAT gateway $NatGatewayName doesn't exist in $ResourceGroup. Investigate by hand."
} else {
    $lbProfile = $network.loadBalancerProfile
    if (-not $lbProfile -or -not $lbProfile.managedOutboundIPs -or $lbProfile.outboundIPs -or $lbProfile.outboundIpPrefixes) {
        throw 'The load balancer does not use AKS-managed outbound IPs only; hub-nat-gateway-down.ps1 could not restore it. Stop.'
    }
    $baseline = [ordered]@{
        capturedAt             = (Get-Date).ToString('o')
        subscriptionId         = $SubscriptionId
        resourceGroup          = $ResourceGroup
        clusterName            = $ClusterName
        outboundType           = $network.outboundType
        managedOutboundIpCount = [int]$lbProfile.managedOutboundIPs.count
        idleTimeoutInMinutes   = $lbProfile.idleTimeoutInMinutes
        allocatedOutboundPorts = $lbProfile.allocatedOutboundPorts
        authorizedIpRanges     = $authorized
        egressIps              = @($lbProfile.effectiveOutboundIPs | ForEach-Object { (Invoke-Az network public-ip show --ids $_.id).ipAddress })
        subnetIds              = $subnetIds
    }
    # The NAT gateway carries the baseline too, so the rollback works from any machine.
    $baselineTags = @(
        'managed-by=bootcamp-doctor', 'issue=120',
        "${tagPrefix}outbound-type=loadBalancer",
        "${tagPrefix}lb-managed-ip-count=$($baseline.managedOutboundIpCount)",
        "${tagPrefix}lb-idle-timeout=$($baseline.idleTimeoutInMinutes)",
        "${tagPrefix}lb-allocated-ports=$($baseline.allocatedOutboundPorts)",
        "${tagPrefix}authorized-ip-ranges=$($baseline.authorizedIpRanges -join ';')",
        "${tagPrefix}egress-ips=$($baseline.egressIps -join ';')"
    )
}

$pipNames = @(1..$PublicIpCount | ForEach-Object { "$NatGatewayName-pip-$_" })
Write-Host ''
Write-Host 'Plan:'
Write-Host "  - public IP(s)  : $($pipNames -join ', ') (Standard, static, IPv4, $($aks.location))"
Write-Host "  - NAT gateway   : $NatGatewayName (Standard, idle timeout $IdleTimeoutMinutes min)"
Write-Host "  - authorized IPs: $(if ($authorized) { "$($authorized -join ', ') + NAT IP(s)/32, then wait $PropagationSeconds s" } else { 'none set; unchanged' })"
Write-Host "  - subnets       : $(($subnetIds | ForEach-Object { ($_ -split '/')[-1] }) -join ', ')"
Write-Host "  - outbound type : $(if ($alreadyNat) { 'userAssignedNATGateway (already)' } else { 'loadBalancer -> userAssignedNATGateway' })"
if ($baseline) { Write-Host "  - baseline      : LB managed IPs $($baseline.managedOutboundIpCount), egress $($baseline.egressIps -join ', '), authorized $($authorized -join ', ')" }
Write-Host ''
if (-not $PSCmdlet.ShouldProcess($ClusterName, 'Move cluster egress to a NAT gateway (existing outbound connections drop once)')) { return }

if ($baseline) {
    if (-not $BaselinePath) {
        $dir = Join-Path ([IO.Path]::GetTempPath()) 'hub-nat-gateway'
        $null = New-Item -ItemType Directory -Force -Path $dir
        $BaselinePath = Join-Path $dir "$ClusterName-baseline-$(Get-Date -Format 'yyyyMMdd-HHmmss').json"
    }
    $baseline | ConvertTo-Json -Depth 4 | Set-Content -Path $BaselinePath -Encoding utf8
    Write-Step "Baseline saved to $BaselinePath (also in the NAT gateway's baseline-* tags)."
}

# --- 2. Public IP(s) and NAT gateway
foreach ($pipName in $pipNames) {
    if (@(Invoke-Az network public-ip list @sub -g $ResourceGroup --query "[?name=='$pipName']").Count) { Write-Step "Public IP $pipName exists."; continue }
    Write-Step "Creating public IP $pipName."
    $null = Invoke-Az network public-ip create @sub -g $ResourceGroup -n $pipName -l $aks.location --sku Standard --allocation-method Static --version IPv4 --tags managed-by=bootcamp-doctor issue=120
}
if (-not $nat) {
    Write-Step "Creating NAT gateway $NatGatewayName."
    $null = Invoke-Az network nat gateway create @sub -g $ResourceGroup -n $NatGatewayName -l $aks.location --public-ip-addresses @pipNames --idle-timeout $IdleTimeoutMinutes --tags @baselineTags
} else {
    $null = Invoke-Az network nat gateway update @sub -g $ResourceGroup -n $NatGatewayName --public-ip-addresses @pipNames --idle-timeout $IdleTimeoutMinutes
}
$nat = Invoke-Az network nat gateway show @sub -g $ResourceGroup -n $NatGatewayName
$natIps = @($nat.publicIpAddresses | ForEach-Object { (Invoke-Az network public-ip show --ids $_.id).ipAddress })
Write-Step "NAT gateway egress IP(s): $($natIps -join ', ')"

# --- 3. API server authorized IP ranges (keep whatever is allowed now; add the NAT IPs)
if ($authorized) {
    $wanted = @(@($authorized) + @($natIps | ForEach-Object { "$_/32" }) | Sort-Object -Unique)
    $missing = @($wanted | Where-Object { $_ -notin $authorized })
    if ($missing) {
        Write-Step "Adding $($missing -join ', ') to the API server's authorized IP ranges (a few minutes)."
        $null = Invoke-Az aks update @sub -g $ResourceGroup -n $ClusterName --yes --api-server-authorized-ip-ranges ($wanted -join ',')
        Write-Step "Waiting $PropagationSeconds s for the new ranges to reach the API server."
        Start-Sleep -Seconds $PropagationSeconds
    }
}

# --- 4. Attach the NAT gateway to the node subnets (egress switches here)
foreach ($subnetId in $subnetIds) {
    $subnet = Invoke-Az network vnet subnet show --ids $subnetId
    $currentNat = Get-SubnetNatId $subnet
    if ($currentNat -eq $nat.id) { Write-Step "Subnet $($subnet.name) already uses the NAT gateway."; continue }
    if ($currentNat) { throw "Subnet $($subnet.name) already uses another NAT gateway: $currentNat." }
    Write-Step "Attaching the NAT gateway to subnet $($subnet.name)."
    $null = Invoke-Az network vnet subnet update --ids $subnetId --nat-gateway $nat.id
}

# --- 5. Tell AKS
if (-not $alreadyNat) {
    Write-Step 'Switching the outbound type to userAssignedNATGateway (a few minutes).'
    $null = Invoke-Az aks update @sub -g $ResourceGroup -n $ClusterName --yes --outbound-type userAssignedNATGateway
}

# --- Verify
$aks = Invoke-Az aks show @sub -g $ResourceGroup -n $ClusterName
$attached = @($subnetIds | Where-Object { (Get-SubnetNatId (Invoke-Az network vnet subnet show --ids $_)) -eq $nat.id })
Write-Step 'Checking that every node still reaches the API server over the NAT gateway.'
$nodesReady = Test-NodesReady
$ok = $aks.provisioningState -eq 'Succeeded' -and $aks.networkProfile.outboundType -eq 'userAssignedNATGateway' -and $attached.Count -eq $subnetIds.Count -and $nodesReady
Write-Host ''
Write-Host "outboundType     : $($aks.networkProfile.outboundType)"
Write-Host "subnets attached : $($attached.Count)/$($subnetIds.Count)"
Write-Host "nodes Ready      : $nodesReady"
Write-Host "egress IP(s)     : $($natIps -join ', ')"
Write-Host "authorized ranges: $((@(if ($aks.apiServerAccessProfile) { $aks.apiServerAccessProfile.authorizedIpRanges }) | Where-Object { $_ }) -join ', ')"
if (-not $ok) { throw 'Verification failed; see above. hub-nat-gateway-down.ps1 restores the baseline.' }
Write-Step 'Done. Run the stress test, then check with hub-egress-report.ps1.'
