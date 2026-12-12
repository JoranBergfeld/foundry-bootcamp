# Bootcamp doctor, hub egress report (#120): read-only. Shows how the MicroHack hub AKS cluster reaches the internet
# and whether outbound connections ran out of SNAT ports in a time window. Use it before and after
# hub-nat-gateway-up.ps1, and after a parallel provisioning stress test.
#
#   Load balancer (outboundType loadBalancer): failed SNAT connections, and nodes at their fixed port allocation.
#   NAT gateway (userAssignedNATGateway): SNAT connections by state, busiest interval, dropped packets.
#
# Calls Azure Monitor over REST with an az token: az rest URLs that contain '&' break through az.cmd on Windows.
param(
    [string]$SubscriptionId = 'a13dfd75-30fe-4197-bca1-7272eb4ab9a2',
    [string]$ResourceGroup = 'microhack-hub-neth-rg',
    [string]$ClusterName = 'microhack-hub-neth-aks-cluster',
    [string]$NatGatewayName = 'microhack-hub-neth-natgw',

    # Window to report, ending now (or at -End).
    [ValidateRange(1, 720)]
    [int]$Hours = 24,
    [datetime]$End = (Get-Date)
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Invoke-Az {
    $out = & az @args --only-show-errors -o json
    if ($LASTEXITCODE) { throw "az $($args -join ' ') failed (exit $LASTEXITCODE)." }
    if ($out) { ($out -join "`n") | ConvertFrom-Json }
}

$sub = @('--subscription', $SubscriptionId)
$token = (Invoke-Az account get-access-token @sub --resource https://management.azure.com/).accessToken
$endUtc = $End.ToUniversalTime()
$startUtc = $endUtc.AddHours(-$Hours)
$timespan = "$($startUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'))/$($endUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'))"
$interval = if ($Hours -le 6) { 'PT5M' } elseif ($Hours -le 48) { 'PT15M' } else { 'PT1H' }

function Get-Metric([string]$ResourceId, [string]$Metric, [string]$Aggregation, [string]$Filter) {
    $uri = "https://management.azure.com$ResourceId/providers/Microsoft.Insights/metrics?api-version=2023-10-01" +
        "&metricnames=$Metric&aggregation=$Aggregation&interval=$interval&timespan=$timespan"
    if ($Filter) { $uri += "&`$filter=$([uri]::EscapeDataString($Filter))" }
    $response = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = "Bearer $token" }
    foreach ($series in @($response.value | ForEach-Object { $_.timeseries })) {
        $dims = @($series.metadatavalues | ForEach-Object { $_.value }) -join '/'
        foreach ($point in @($series.data)) {
            $value = $point.PSObject.Properties[$Aggregation.ToLower()]
            if ($value -and $null -ne $value.Value) { [pscustomobject]@{ Time = ([datetime]$point.timeStamp).ToUniversalTime(); Dims = $dims; Value = [double]$value.Value } }
        }
    }
}

function Show-Section([string]$Title) { Write-Host ''; Write-Host "== $Title" -ForegroundColor Cyan }

function Get-Sum($Points) { $p = @($Points | Where-Object { $_ }); if (-not $p.Count) { return [double]0 }; [double]($p | Measure-Object Value -Sum).Sum }

function Show-SnatState($Points) {
    if (-not @($Points).Count) { Write-Host 'No metric data in the window (missing telemetry is not proof of health).' -ForegroundColor Yellow; return [double]0 }
    $Points | Group-Object Dims | ForEach-Object { '{0,-12} {1,10:N0}' -f $_.Name, (Get-Sum $_.Group) } | Write-Host
    $failed = @($Points | Where-Object { $_.Dims -eq 'Failed' -and $_.Value -gt 0 })
    if ($failed) {
        Write-Host 'Failed SNAT connections per interval:' -ForegroundColor Yellow
        $failed | Sort-Object Time | ForEach-Object { '  {0:yyyy-MM-dd HH:mm}Z  {1,8:N0}' -f $_.Time, $_.Value } | Write-Host
    }
    Get-Sum $failed
}

$aks = Invoke-Az aks show @sub -g $ResourceGroup -n $ClusterName
$network = $aks.networkProfile
Write-Host "Cluster : $ClusterName ($($network.outboundType))"
Write-Host "Window  : $($startUtc.ToString('yyyy-MM-dd HH:mm'))Z .. $($endUtc.ToString('yyyy-MM-dd HH:mm'))Z, interval $interval"
Write-Host "Nodes   : $(($aks.agentPoolProfiles | ForEach-Object { "$($_.name)=$($_.count)" }) -join ', ')"

$failedTotal = 0

# --- Load balancer: AKS keeps it for Services after the switch, and its history covers the time before it.
$lb = @(Invoke-Az network lb list @sub -g $aks.nodeResourceGroup --query "[?name=='kubernetes']") | Select-Object -First 1
if ($lb) {
    Show-Section 'Load balancer SNAT (kubernetes)'
    $lbIps = @(if ($network.loadBalancerProfile -and $network.loadBalancerProfile.effectiveOutboundIPs) { $network.loadBalancerProfile.effectiveOutboundIPs | ForEach-Object { (Invoke-Az network public-ip show --ids $_.id).ipAddress } })
    Write-Host "Outbound IP(s): $(if ($lbIps) { $lbIps -join ', ' } else { 'none (not used for egress)' })"
    $failedTotal += Show-SnatState @(Get-Metric $lb.id 'SnatConnectionCount' 'Total' "ConnectionState eq '*'")
    $used = @(Get-Metric $lb.id 'UsedSnatPorts' 'Maximum' "BackendIPAddress eq '*' and ProtocolType eq '*'")
    $allocated = @(Get-Metric $lb.id 'AllocatedSnatPorts' 'Maximum' "BackendIPAddress eq '*' and ProtocolType eq '*'")
    $limit = @{}
    foreach ($point in $allocated) { if (-not $limit.ContainsKey($point.Dims) -or $point.Value -gt $limit[$point.Dims]) { $limit[$point.Dims] = $point.Value } }
    $peaks = @($used | Group-Object Dims | ForEach-Object {
            $peak = $_.Group | Sort-Object Value -Descending | Select-Object -First 1
            [pscustomobject]@{ Node = $_.Name; Used = $peak.Value; Allocated = $limit[$_.Name]; At = $peak.Time }
        } | Where-Object Used -gt 0 | Sort-Object Used -Descending)
    if ($peaks) {
        Write-Host 'Peak used SNAT ports per node (allocation is fixed per node; 1,024 TCP by default):'
        foreach ($p in $peaks) {
            $alloc = if ($p.Allocated) { '{0,6:N0}' -f $p.Allocated } else { '     ?' }
            $flag = if (($p.Allocated -and $p.Used -ge $p.Allocated) -or (-not $p.Allocated -and $p.Used -ge 1024)) { ' EXHAUSTED' } else { '' }
            Write-Host ('  {0,-22} {1,6:N0} / {2}  {3:yyyy-MM-dd HH:mm}Z{4}' -f $p.Node, $p.Used, $alloc, $p.At, $flag)
        }
    }
}

# --- NAT gateway
$nat = @(Invoke-Az network nat gateway list @sub -g $ResourceGroup --query "[?name=='$NatGatewayName']") | Select-Object -First 1
if ($nat) {
    Show-Section "NAT gateway SNAT ($NatGatewayName)"
    $natIps = @($nat.publicIpAddresses | ForEach-Object { (Invoke-Az network public-ip show --ids $_.id).ipAddress })
    Write-Host "Public IP(s): $($natIps -join ', ') ($(64512 * [math]::Max(1, $natIps.Count)) SNAT ports per destination, shared by all nodes); idle timeout $($nat.idleTimeoutInMinutes) min"
    Write-Host "Subnets     : $(if ($nat.PSObject.Properties['subnets'] -and $nat.subnets) { ($nat.subnets.id | ForEach-Object { ($_ -split '/')[-1] }) -join ', ' } else { 'none attached' })"
    $failedTotal += Show-SnatState @(Get-Metric $nat.id 'SNATConnectionCount' 'Total' "ConnectionState eq '*'")
    $connections = @(Get-Metric $nat.id 'TotalConnectionCount' 'Total' '') | Sort-Object Value -Descending | Select-Object -First 1
    if ($connections) { Write-Host ('Busiest interval: {0:N0} active connections at {1:yyyy-MM-dd HH:mm}Z' -f $connections.Value, $connections.Time) }
    Write-Host ('Dropped packets: {0:N0}' -f (Get-Sum (Get-Metric $nat.id 'PacketDropCount' 'Total' '')))
}

Show-Section 'Verdict'
if ($failedTotal -gt 0) { Write-Host ('{0:N0} failed SNAT connections in the window.' -f $failedTotal) -ForegroundColor Yellow }
else { Write-Host 'No failed SNAT connections in the window.' -ForegroundColor Green }
