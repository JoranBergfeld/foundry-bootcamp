# Bootcamp doctor, pre-event capacity preflight: READ-ONLY. GET calls only, one parallel worker per subscription.
# For every lab subscription and region, checks that labsPerSubscription labs fit:
#   - model quota (Microsoft.CognitiveServices usages) against labs x per-lab capacity from labautomation/lab-config.json
#   - AI Search service count for the SKU foundry-core.bicep creates (serverless by default)
#   - Container Apps: managedEnvironments offered in the region and ManagedEnvironmentCount quota
#   - role assignments in the subscription against the 4,000 limit
# Each region is checked as if all of the subscription's labs land there (deploy-lab.ps1 tries the first preferred region first).
# Regional Container Apps *capacity* (the #92 failure) is not exposed by any API; quota here is necessary, not sufficient.
# Prints one OK / AT-RISK row per subscription and region and exits 1 if any row is AT-RISK or could not be checked.
#
#   ./preflight-capacity.ps1 -Region swedencentral -SubscriptionId <id>,<id>
#   ./preflight-capacity.ps1 -Region swedencentral,eastus2 -ManagementGroup microhack-hub-dirty -LabsPerSubscription 12
param(
    [string[]]$SubscriptionId,
    [string]$ManagementGroup,
    [string[]]$Region,
    [int]$LabsPerSubscription,
    [string]$SearchSku = 'serverless',
    [int]$RoleAssignmentsPerLab = 60,
    [int]$RoleAssignmentLimit = 4000,
    [string]$TenantId,
    [string]$ConfigPath = (Join-Path $PSScriptRoot '../../../../labautomation/lab-config.json'),
    [int]$Throttle = 10
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

function Get-PreflightSubscription {
    <# List subscriptions across every descendants page. An empty scan cannot establish capacity. #>
    param([string]$ManagementGroup, [string]$Token)
    $uri = "https://management.azure.com/providers/Microsoft.Management/managementGroups/$ManagementGroup/descendants?api-version=2023-04-01"
    $ids = while ($uri) {
        $page = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = "Bearer $Token" }
        $page.value | Where-Object type -in 'Microsoft.Management/managementGroups/subscriptions', '/subscriptions' |
            ForEach-Object name | Where-Object { $_ }
        $uri = $page.nextLink
    }
    if (!$ids) { throw "No subscriptions discovered in $ManagementGroup." }
    $ids
}

function Get-PreflightRequirement {
    # Per-lab requirements from lab-config.json (the file foundry-core.bicep loads for its model deployments).
    param([Parameter(Mandatory)] $Config, [int]$LabsPerSubscription, [string]$SearchSku = 'serverless', [int]$RoleAssignmentsPerLab = 60, [int]$RoleAssignmentLimit = 4000)
    $labs = if ($LabsPerSubscription -gt 0) { $LabsPerSubscription } else { [int]$Config.labsPerSubscription }
    $models = foreach ($p in $Config.modelDeployments.PSObject.Properties) {
        [pscustomobject]@{ Deployment = $p.Value.name; Usage = "OpenAI.$($p.Value.sku).$($p.Value.model)"; Capacity = [int]$p.Value.capacity }
    }
    [pscustomobject]@{ Labs = $labs; Models = @($models); SearchSku = $SearchSku; RoleAssignmentsPerLab = $RoleAssignmentsPerLab; RoleAssignmentLimit = $RoleAssignmentLimit }
}

function Measure-PreflightCapacity {
    # Pure: turns one subscription/region snapshot of GET results into per-check verdicts. A $null usage list means the call failed.
    param([Parameter(Mandatory)] $Snapshot, [Parameter(Mandatory)] $Requirement)
    $labs = $Requirement.Labs
    $checks = [Collections.Generic.List[object]]::new()
    function Add-Check([string]$Area, [string]$Item, $Need, $Free, [string]$Note = '') {
        $status = if ($null -eq $Free) { 'UNKNOWN' } elseif ($Free -lt $Need) { 'AT-RISK' } else { 'OK' }
        $checks.Add([pscustomobject]@{ Area = $Area; Item = $Item; Need = $Need; Free = $Free; Status = $status; Note = $Note })
    }
    function Get-Free($Usages, [string]$Name) {
        if ($null -eq $Usages) { return $null }
        $u = @($Usages | Where-Object { $_.name.value -eq $Name })[0]
        if (-not $u) { return 0 }
        [Math]::Max(0, [double]$u.limit - [double]$u.currentValue)
    }

    foreach ($m in $Requirement.Models) {
        $free = Get-Free $Snapshot.ModelUsages $m.Usage
        $note = if ($null -ne $Snapshot.ModelUsages -and -not @($Snapshot.ModelUsages | Where-Object { $_.name.value -eq $m.Usage })) { 'model/SKU not offered in region' } else { '' }
        Add-Check 'Models' "$($m.Deployment) ($($m.Usage))" ($labs * $m.Capacity) $free $note
    }
    Add-Check 'Search' "$($Requirement.SearchSku) services" $labs (Get-Free $Snapshot.SearchUsages $Requirement.SearchSku)
    if ($null -eq $Snapshot.AcaRegionAvailable) { Add-Check 'ContainerApps' 'managedEnvironments in region' 1 $null }
    else { Add-Check 'ContainerApps' 'managedEnvironments in region' 1 ([int][bool]$Snapshot.AcaRegionAvailable) $(if (-not $Snapshot.AcaRegionAvailable) { 'not offered in region' } else { '' }) }
    Add-Check 'ContainerApps' 'ManagedEnvironmentCount' $labs (Get-Free $Snapshot.AppUsages 'ManagedEnvironmentCount')
    $raFree = if ($null -eq $Snapshot.RoleAssignmentCount) { $null } else { [Math]::Max(0, $Requirement.RoleAssignmentLimit - [int]$Snapshot.RoleAssignmentCount) }
    Add-Check 'RoleAssignments' "subscription (limit $($Requirement.RoleAssignmentLimit))" ($labs * $Requirement.RoleAssignmentsPerLab) $raFree

    $statuses = @($checks.Status) + @(if ($Snapshot.Errors) { 'UNKNOWN' })
    $overall = if ('AT-RISK' -in $statuses) { 'AT-RISK' } elseif ('UNKNOWN' -in $statuses) { 'UNKNOWN' } else { 'OK' }
    $area = { param($a) $s = @($checks | Where-Object Area -eq $a | ForEach-Object Status); if ('AT-RISK' -in $s) { 'AT-RISK' } elseif ('UNKNOWN' -in $s) { 'UNKNOWN' } else { 'OK' } }
    $risks = @($checks | Where-Object Status -ne 'OK' | ForEach-Object { "$($_.Area) $($_.Item): need $($_.Need), free $(if ($null -eq $_.Free) { '?' } else { $_.Free })$(if ($_.Note) { " ($($_.Note))" })" }) + @($Snapshot.Errors)
    [pscustomobject]@{
        Subscription = $Snapshot.Subscription; Region = $Snapshot.Region; Status = $overall
        Models = & $area 'Models'; Search = & $area 'Search'; ContainerApps = & $area 'ContainerApps'; RoleAssignments = & $area 'RoleAssignments'
        Details = ($risks -join '; '); Checks = @($checks)
    }
}

# Dot-sourcing (tests) only loads the functions above.
if ($MyInvocation.InvocationName -eq '.') { return }

$ErrorActionPreference = 'Stop'
if (-not $Region) { throw 'Pass -Region: the event''s preferred regions (deploy-lab.ps1 has no default region).' }
if (-not $SubscriptionId -and -not $ManagementGroup) { throw 'Pass -SubscriptionId or -ManagementGroup.' }
$Region = @($Region | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$req = Get-PreflightRequirement -Config (Get-Content -Raw $ConfigPath | ConvertFrom-Json) -LabsPerSubscription $LabsPerSubscription `
    -SearchSku $SearchSku -RoleAssignmentsPerLab $RoleAssignmentsPerLab -RoleAssignmentLimit $RoleAssignmentLimit

$tokenArgs = @('account', 'get-access-token', '--resource', 'https://management.azure.com/', '-o', 'json')
if (-not $TenantId -and $SubscriptionId) { $TenantId = (az account show -s ($SubscriptionId -split ',')[0] -o json | ConvertFrom-Json).tenantId }
if ($TenantId) { $tokenArgs += @('--tenant', $TenantId) }
$token = (az @tokenArgs | ConvertFrom-Json).accessToken
if (-not $token) { throw 'No ARM token; run az login (see preflight-auth.ps1).' }

$subs = @($SubscriptionId | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if ($ManagementGroup) {
    $subs += @(Get-PreflightSubscription -ManagementGroup $ManagementGroup -Token $token)
}
$subs = @($subs | Sort-Object -Unique)
if (!$subs.Count) { throw 'No subscriptions to check.' }
Write-Host "Subscriptions: $($subs.Count); regions: $($Region -join ', '); labs per subscription: $($req.Labs)"

$snapshots = $subs | ForEach-Object -ThrottleLimit $Throttle -Parallel {
    $sub = $_; $token = $using:token; $regions = $using:Region
    $errors = [Collections.Generic.List[string]]::new()
    function Get([string]$Path) {
        $uri = if ($Path.StartsWith('https://')) { $Path } else { "https://management.azure.com$Path" }
        for ($i = 1; ; $i++) {
            try { $r = Invoke-WebRequest -Method Get -Uri $uri -Headers @{ Authorization = "Bearer $token" } -SkipHttpErrorCheck -TimeoutSec 60; $s = [int]$r.StatusCode; $c = "$($r.Content)" } catch { $s = 0; $c = $_.Exception.Message }
            if (($s -in 0, 429 -or $s -ge 500) -and $i -lt 4) { Start-Sleep -Seconds (3 * $i); continue }
            if ($s -eq 200) { return ($c | ConvertFrom-Json -Depth 30) }
            $errors.Add("GET $($uri -replace '^https://management.azure.com/subscriptions/[^/]+', '' -replace '\?.*$', '') HTTP $s"); return $null
        }
    }
    function Get-All([string]$Path) {
        $items = @(); $next = $Path
        while ($next) { $page = Get $next; if (-not $page) { return $null }; $items += @($page.value); $next = $page.nextLink }
        , $items
    }
    $raCount = $null; $ra = Get-All "/subscriptions/$sub/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01"
    if ($null -ne $ra) { $raCount = @($ra).Count }
    $app = Get "/subscriptions/$sub/providers/Microsoft.App?api-version=2021-04-01"
    $acaLocations = if ($app) { @(($app.resourceTypes | Where-Object resourceType -eq 'managedEnvironments').locations | ForEach-Object { ($_ -replace '\s', '').ToLowerInvariant() }) }
    $subErrors = @($errors)
    foreach ($region in $regions) {
        $errors.Clear(); $errors.AddRange([string[]]$subErrors)
        $cs = Get-All "/subscriptions/$sub/providers/Microsoft.CognitiveServices/locations/$region/usages?api-version=2024-10-01"
        $srch = Get-All "/subscriptions/$sub/providers/Microsoft.Search/locations/$region/usages?api-version=2025-05-01"
        $aca = Get-All "/subscriptions/$sub/providers/Microsoft.App/locations/$region/usages?api-version=2024-03-01"
        [pscustomobject]@{
            Subscription = $sub; Region = $region; ModelUsages = $cs; SearchUsages = $srch; AppUsages = $aca
            AcaRegionAvailable = if ($app) { $region -in $acaLocations } else { $null }
            RoleAssignmentCount = $raCount; Errors = @($errors)
        }
    }
}

$names = @{}; foreach ($a in (az account list --all -o json | ConvertFrom-Json)) { $names[$a.id] = $a.name }
$rows = @($snapshots | ForEach-Object { Measure-PreflightCapacity -Snapshot $_ -Requirement $req } |
    ForEach-Object { $_ | Add-Member -NotePropertyName Name -NotePropertyValue ($names[$_.Subscription] ?? $_.Subscription) -PassThru } |
    Sort-Object Name, Region)
$rows | Format-Table Name, Region, Status, Models, Search, ContainerApps, RoleAssignments, Details -AutoSize -Wrap | Out-Host

$bad = @($rows | Where-Object Status -ne 'OK')
Write-Host ("{0} OK, {1} AT-RISK, {2} UNKNOWN of {3} subscription-region rows." -f @($rows | Where-Object Status -eq 'OK').Count, @($bad | Where-Object Status -eq 'AT-RISK').Count, @($bad | Where-Object Status -eq 'UNKNOWN').Count, $rows.Count)
Write-Host 'Container Apps regional capacity itself is not queryable; quota OK does not rule out a #92-style capacity failure.'
if ($bad) { exit 1 }
