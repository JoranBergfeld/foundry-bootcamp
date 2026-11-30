<#
.SYNOPSIS
Deploys the event-wide governance hub and the team projects for Lab 06 (Govern it).
.DESCRIPTION
Only global-event-deploy.ps1 runs this script: once per event, in the event's lowest-GUID subscription, with the
object IDs of every event participant. It builds the platform team's hub (Azure AI Gateway, central Foundry models
and guardrail, a synthetic support cases MCP server) and one Support and one Engineering spoke project per
participant. Participants get Reader on the hub and on their spoke account, and Foundry User on their own two
projects only. The script probes regions, models and quota before it deploys anything, never deletes resources and
converges on rerun. It throws on any failure, which global-event-deploy.ps1 turns into a warning, so Lab 06 can
never stop Labs 01-05 from deploying.
#>
param(
    [string]$SubscriptionId,
    [string[]]$PreferredLocation = @(),
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'govern-names.ps1')

# Azure AI Gateway regions at general availability, used only if the resource provider can't be read.
$fallbackGatewayRegions = @(
    'australiaeast', 'canadaeast', 'centralus', 'eastus', 'eastus2', 'francecentral', 'japaneast', 'northcentralus',
    'northeurope', 'southcentralus', 'southeastasia', 'swedencentral', 'uksouth', 'westeurope', 'westus', 'westus2'
)
$requiredProviders = @('Microsoft.ApiManagement', 'Microsoft.CognitiveServices', 'Microsoft.App',
    'Microsoft.OperationalInsights', 'Microsoft.Insights')
$readerRoleId = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
$metricsPublisherRoleId = '3913510d-42f4-4e42-8a64-420c390055eb'
$cognitiveApi = '2025-06-01'
$catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'govern-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
$pii = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'govern-pii.json') -Raw | ConvertFrom-Json -AsHashtable

$regions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } |
    Where-Object { $_ } | Select-Object -Unique)
if ($regions.Count -eq 0) {
    throw 'PreferredLocation must contain at least one platform-supplied region; no default region is defined.'
}
$participantIds = @($AllowedEntraUserIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
    ForEach-Object { ConvertTo-GovernObjectId $_ } | Select-Object -Unique)
if ($participantIds.Count -eq 0) {
    throw 'AllowedEntraUserIds must contain the Entra object IDs of the event participants.'
}

Update-MhhToken | Out-Null
$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw 'The authenticated subscription must match SubscriptionId. MicroHack must supply the authenticated context.'
}

# Team projects are named after each participant's lab user (support-labuser-0015), so every name must resolve, and be
# unique, before anything is deployed. deploy-lab.ps1 derives the same names for its own participant.
$participants = [ordered]@{}
foreach ($id in $participantIds) {
    try {
        $participants[$id] = Resolve-GovernParticipant -ObjectId $id
    } catch {
        throw "The lab user name of participant $id could not be resolved, so their Govern it project names can't be derived: $($_.Exception.Message)"
    }
}
$clashes = @($participants.Values | Group-Object { @($_.Projects.Values) -join ', ' } | Where-Object Count -gt 1 | ForEach-Object {
    "$($_.Name) for $(($_.Group | ForEach-Object { "$($_.LabUserName) ($($_.ObjectId))" }) -join ' and ')"
})
if ($clashes.Count -gt 0) {
    throw "Every participant needs their own Govern it projects, but these lab users would share them: $($clashes -join '; '). Give them distinct lab user names."
}
$names = Get-GovernHubName -SubscriptionId $SubscriptionId
$stamp = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')

function Write-GovernProgress([string]$Message) {
    Write-Information -MessageData $Message -InformationAction Continue
}

function Invoke-GovernArm {
    param([string]$Path, [string]$Method = 'GET', [int[]]$AcceptStatus = @())
    for ($attempt = 1; ; $attempt++) {
        $response = Invoke-AzRestMethod -Method $Method -Path $Path
        $status = [int]$response.StatusCode
        if (($status -ge 200 -and $status -lt 300) -or $status -in $AcceptStatus) { return $response }
        if (($status -eq 429 -or $status -ge 500) -and $attempt -lt 5) {
            Start-Sleep -Seconds (10 * $attempt)
            continue
        }
        throw "Azure Resource Manager $Method $Path failed with HTTP $status. $($response.Content)"
    }
}

function Get-GovernArmList([string]$Path) {
    $next = $Path
    while ($next) {
        $response = Invoke-GovernArm -Path $next -AcceptStatus 404
        if ([int]$response.StatusCode -eq 404) { return }
        $page = $response.Content | ConvertFrom-Json -AsHashtable
        foreach ($item in @($page['value'])) { if ($null -ne $item) { $item } }
        $next = if ($page['nextLink']) { ([uri]$page['nextLink']).PathAndQuery } else { $null }
    }
}

function Register-GovernResourceProvider {
    $pending = [Collections.Generic.List[string]]::new()
    foreach ($namespace in $requiredProviders) {
        if (@(Get-AzResourceProvider -ProviderNamespace $namespace)[0].RegistrationState -ne 'Registered') {
            $null = Register-AzResourceProvider -ProviderNamespace $namespace
            $pending.Add($namespace)
        }
    }
    # Microsoft.Monitor only backs telemetry, which is optional; don't wait for it or fail on it.
    try {
        if (@(Get-AzResourceProvider -ProviderNamespace 'Microsoft.Monitor')[0].RegistrationState -ne 'Registered') {
            $null = Register-AzResourceProvider -ProviderNamespace 'Microsoft.Monitor'
        }
    } catch {
        Write-Warning "Microsoft.Monitor could not be registered, so gateway telemetry may fail: $($_.Exception.Message)"
    }
    $deadline = [DateTime]::UtcNow.AddMinutes(15)
    while ($pending.Count -gt 0) {
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Resource providers did not finish registering within 15 minutes: $($pending -join ', ')."
        }
        Start-Sleep -Seconds 15
        Update-MhhToken | Out-Null
        $pending = [Collections.Generic.List[string]]@($pending | Where-Object {
            @(Get-AzResourceProvider -ProviderNamespace $_)[0].RegistrationState -ne 'Registered'
        })
    }
}

function Get-GovernGatewayRegion {
    try {
        $locations = @(Get-AzResourceProvider -ProviderNamespace 'Microsoft.ApiManagement' |
            ForEach-Object { $_.ResourceTypes } | Where-Object { $_.ResourceTypeName -eq 'aigateways' } |
            ForEach-Object { $_.Locations } | ForEach-Object { ($_ -replace '\s', '').ToLowerInvariant() } |
            Where-Object { $_ } | Select-Object -Unique)
        if ($locations.Count -gt 0) { return $locations }
    } catch {
        Write-Warning "Azure AI Gateway regions could not be read from Microsoft.ApiManagement: $($_.Exception.Message)"
    }
    Write-Warning 'Using the Azure AI Gateway regions published at general availability.'
    $fallbackGatewayRegions
}

function Get-GovernMissingModel([string]$Region) {
    $available = @(Get-GovernArmList "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region/models?api-version=$cognitiveApi")
    foreach ($model in $catalog.models) {
        $match = @($available | Where-Object {
            $_['model'] -and $_.model['name'] -eq $model.model -and $_.model['version'] -eq $model.version -and
            @($_.model['skus'] | Where-Object { $_ -and $_['name'] -eq 'GlobalStandard' }).Count -gt 0
        })
        if ($match.Count -eq 0) { "$($model.model) $($model.version)" }
    }
}

# Sizes each central deployment for the room, within the quota left in the region. A rerun counts the hub's
# own deployments as available. Other models' quota, including the base labs' models, is never touched.
function Get-GovernCapacityPlan([string]$Region, [hashtable]$ExistingCapacities) {
    $usages = @{}
    try {
        foreach ($usage in Get-GovernArmList "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region/usages?api-version=$cognitiveApi") {
            if ($usage['name'] -and $usage.name['value']) { $usages[$usage.name.value] = $usage }
        }
    } catch {
        Write-Warning "Quota usage in '$Region' could not be read: $($_.Exception.Message). Requesting minimum capacities."
        $usages = $null
    }
    $capacities = [ordered]@{}
    foreach ($model in $catalog.models) {
        $desired = [Math]::Min($model.maximumCapacity, [Math]::Max($model.minimumCapacity, $model.capacityPerParticipant * $participants.Count))
        $existing = if ($ExistingCapacities.ContainsKey($model.deployment)) { [int]$ExistingCapacities[$model.deployment] } else { 0 }
        $usage = if ($null -ne $usages) { $usages["OpenAI.GlobalStandard.$($model.model)"] } else { $null }
        if ($null -eq $usage) {
            if ($null -ne $usages) { Write-Warning "No GlobalStandard quota entry for $($model.model) in '$Region'. Requesting its minimum capacity." }
            $capacity = [Math]::Max($existing, $model.minimumCapacity)
        } else {
            $capacity = [int][Math]::Min($desired, [double]$usage.limit - [double]$usage.currentValue + $existing)
        }
        if ($capacity -lt $model.minimumCapacity) {
            return @{ Sufficient = $false; Reason = "$($model.model) has quota for $capacity of at least $($model.minimumCapacity) capacity units" }
        }
        if ($capacity -lt $desired) {
            Write-Warning "$($model.model) in '$Region' gets $capacity capacity units instead of $desired for $($participants.Count) participants; request more GlobalStandard quota for heavy use."
        }
        $capacities[$model.deployment] = [int]$capacity
    }
    @{ Sufficient = $true; Capacities = $capacities }
}

# Frees our deterministic names when an earlier hub was deleted but its Foundry accounts are still soft-deleted.
function Invoke-GovernDeletedAccountPurge([string[]]$AccountNames) {
    try {
        $purged = [Collections.Generic.List[string]]::new()
        foreach ($deleted in Get-GovernArmList "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/deletedAccounts?api-version=$cognitiveApi") {
            if ($deleted['name'] -notin $AccountNames) { continue }
            Write-Warning "Purging soft-deleted Foundry account '$($deleted.name)' so the Govern it hub can reuse its name."
            $null = Invoke-GovernArm -Method DELETE -Path "$($deleted.id)?api-version=$cognitiveApi" -AcceptStatus 404
            $purged.Add($deleted.name)
        }
        for ($attempt = 1; $purged.Count -gt 0 -and $attempt -le 20; $attempt++) {
            Start-Sleep -Seconds 15
            Update-MhhToken | Out-Null
            $remaining = @(Get-GovernArmList "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/deletedAccounts?api-version=$cognitiveApi" |
                Where-Object { $_['name'] -in $purged })
            if ($remaining.Count -eq 0) { break }
        }
    } catch {
        Write-Warning "Soft-deleted Foundry accounts could not be checked or purged: $($_.Exception.Message)"
    }
}

function Get-GovernDeploymentFailure([string]$ResourceGroupName, [string]$DeploymentName, [int]$Depth = 0) {
    try {
        $operations = @(Get-AzResourceGroupDeploymentOperation -ResourceGroupName $ResourceGroupName -DeploymentName $DeploymentName -ErrorAction Stop |
            Where-Object { $_.ProvisioningState -eq 'Failed' })
    } catch {
        return "Operations of '$DeploymentName' could not be read: $($_.Exception.Message)"
    }
    foreach ($operation in $operations) {
        if ($Depth -lt 3 -and $operation.TargetResource -match "/resourceGroups/([^/]+)/providers/Microsoft\.Resources/deployments/([^/]+)$") {
            Get-GovernDeploymentFailure -ResourceGroupName $Matches[1] -DeploymentName $Matches[2] -Depth ($Depth + 1)
        }
        "$($operation.TargetResource): $($operation.StatusMessage)"
    }
}

# Reads a property of an Az object, a test double or a hashtable without tripping strict mode on absent members.
function Get-GovernMember($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [Collections.IDictionary]) { return $Object[$Name] }
    $member = $Object.PSObject.Properties[$Name]
    if ($member) { $member.Value }
}

# Flattens Azure Resource Manager errors (Code, Message, Target, nested Details) depth first, one line per error.
function Format-GovernArmError($Errors, [int]$Depth = 0) {
    foreach ($item in @($Errors)) {
        if ($null -eq $item) { continue }
        if ($item -is [Collections.IEnumerable] -and $item -isnot [string] -and $item -isnot [Collections.IDictionary]) {
            Format-GovernArmError $item $Depth
            continue
        }
        $code = Get-GovernMember $item 'Code'
        $text = "$(if ($code) { "$($code): " })$(Get-GovernMember $item 'Message')".Trim()
        $target = Get-GovernMember $item 'Target'
        if ($target) { $text += " (target: $target)" }
        if ($text) { ('> ' * $Depth) + $text }
        Format-GovernArmError (Get-GovernMember $item 'Details') ($Depth + 1)
    }
}

# New-AzResourceGroupDeployment -AsJob reports a rejected submission only in the job's error stream: the job has no
# child jobs and sets no state reason. Child jobs and reasons are still read, in case a later Az version uses them.
function Get-GovernJobError($Job) {
    foreach ($candidate in @($Job) + @(Get-GovernMember $Job 'ChildJobs')) {
        if ($null -eq $candidate) { continue }
        $reason = Get-GovernMember (Get-GovernMember $candidate 'JobStateInfo') 'Reason'
        if ($reason) { "$(Get-GovernMember $reason 'Message')".Trim() }
        foreach ($record in @(Get-GovernMember $candidate 'Error')) {
            if ($null -eq $record) { continue }
            $exception = Get-GovernMember $record 'Exception'
            "$(if ($exception) { Get-GovernMember $exception 'Message' } else { $record })".Trim()
        }
    }
}

# Submits a long deployment in the background and polls it, refreshing credentials between polls.
function Invoke-GovernDeployment {
    param([string]$ResourceGroupName, [string]$Name, [string]$TemplateFile, [hashtable]$Parameters, [int]$TimeoutMinutes)
    Update-MhhToken | Out-Null
    # Preflight first, so a rejected template fails with Azure's full reasons instead of an empty background job.
    # The cmdlet writes its errors as one list, so they're flattened before formatting.
    $validation = @(Test-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -TemplateFile $TemplateFile `
        -TemplateParameterObject $Parameters -Mode Incremental | ForEach-Object { $_ })
    $problems = @(Format-GovernArmError $validation | Where-Object { $_ })
    if ($problems.Count -gt 0) {
        throw "Deployment '$Name' in '$ResourceGroupName' failed preflight validation: $($problems -join ' | ')"
    }
    $job = New-AzResourceGroupDeployment -Name $Name -ResourceGroupName $ResourceGroupName -TemplateFile $TemplateFile `
        -TemplateParameterObject $Parameters -Mode Incremental -AsJob
    $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
    while ($true) {
        Start-Sleep -Seconds 30
        Update-MhhToken | Out-Null
        try {
            $deployment = Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -Name $Name -ErrorAction Stop
        } catch {
            # Not found until the job's PUT is accepted.
            $deployment = $null
        }
        $state = if ($deployment) { $deployment.ProvisioningState } else { 'NotStarted' }
        if ($state -in @('Succeeded', 'Failed', 'Canceled')) { break }
        if (-not $deployment -and $job.State -in @('Failed', 'Stopped', 'Completed')) {
            $reasons = @(Get-GovernJobError $job | Where-Object { $_ } | Select-Object -Unique)
            if ($reasons.Count -eq 0) { $reasons = @("the job ended as $($job.State) without an error; check the resource group's deployment history") }
            throw "Deployment '$Name' in '$ResourceGroupName' was not accepted: $($reasons -join ' | ')"
        }
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Timed out after $TimeoutMinutes minutes waiting for deployment '$Name' in '$ResourceGroupName'. It continues in Azure; rerun the hook to reconcile."
        }
        Write-GovernProgress "Waiting for deployment '$Name' ($state)..."
    }
    if ($state -ne 'Succeeded') {
        $failures = @(Get-GovernDeploymentFailure -ResourceGroupName $ResourceGroupName -DeploymentName $Name)
        throw "Deployment '$Name' in '$ResourceGroupName' ended as $state. $($failures -join ' | ')"
    }
    $outputs = @{}
    if ($deployment.Outputs) {
        foreach ($key in $deployment.Outputs.Keys) { $outputs[$key] = $deployment.Outputs[$key].Value }
    }
    $outputs
}

# Optional: without it the lab still works, but the AI Gateway portal's Monitoring page stays empty.
function Connect-GovernTelemetry([hashtable]$Hub) {
    try {
        $component = $null
        for ($attempt = 1; $attempt -le 40; $attempt++) {
            Update-MhhToken | Out-Null
            $candidate = (Invoke-GovernArm -Path "$($Hub.appInsightsId)?api-version=2020-02-02").Content | ConvertFrom-Json -AsHashtable
            $properties = $candidate['properties']
            if ($properties -and $properties['OTLPMetricsEndpoint'] -and $properties['OTLPLogsEndpoint'] -and
                $properties['OTLPTracesEndpoint'] -and $properties['DataCollectionRuleResourceId']) {
                $component = $candidate
                break
            }
            Start-Sleep -Seconds 15
        }
        if (-not $component) { throw 'Application Insights reported no OTLP endpoints within 10 minutes.' }
        # The rule lives in a managed resource group whose deny assignment blocks template deployments.
        $dcr = $component.properties.DataCollectionRuleResourceId
        $granted = @(Get-AzRoleAssignment -ObjectId $Hub.gatewayPrincipalId -Scope $dcr | Where-Object {
            ($_.RoleDefinitionId -split '/')[-1] -eq $metricsPublisherRoleId
        })
        if ($granted.Count -eq 0) {
            $null = New-AzRoleAssignment -ObjectId $Hub.gatewayPrincipalId -RoleDefinitionId $metricsPublisherRoleId -Scope $dcr
        }
        $parameters = @{
            gatewayName = $Hub.gatewayName
            metricsEndpoint = $component.properties.OTLPMetricsEndpoint
            logsEndpoint = $component.properties.OTLPLogsEndpoint
            tracesEndpoint = $component.properties.OTLPTracesEndpoint
        }
        for ($attempt = 1; ; $attempt++) {
            try {
                $null = Invoke-GovernDeployment -ResourceGroupName $names.HubResourceGroupName -Name "govern-telemetry-$stamp-$attempt" `
                    -TemplateFile (Join-Path $PSScriptRoot 'govern-telemetry.bicep') -Parameters $parameters -TimeoutMinutes 15
                return $true
            } catch {
                if ($attempt -ge 6) { throw }
                Write-Warning "Telemetry exporter attempt $attempt failed, typically while the role assignment propagates: $($_.Exception.Message)"
                Start-Sleep -Seconds 30
            }
        }
    } catch {
        Write-Warning "AI Gateway telemetry was not configured: $($_.Exception.Message) The lab still works. Rerun this hook, or select Monitoring > Configure in the AI Gateway portal."
        return $false
    }
}

Write-GovernProgress "Preparing the Govern it hub for $($participants.Count) participants in subscription $SubscriptionId..."
Register-GovernResourceProvider
$gatewayRegions = @(Get-GovernGatewayRegion)

$hubGroup = Get-AzResourceGroup | Where-Object { $_.ResourceGroupName -eq $names.HubResourceGroupName }
$existingCapacities = @{}
$candidates = $regions
$placed = $null
if ($hubGroup) {
    # Hub resources never move: the gateway URL is in every spoke connection. A group that an earlier failed run
    # left empty doesn't pin the region, because a resource group's location is only metadata.
    $placed = @(Get-AzResource -ResourceGroupName $names.HubResourceGroupName |
        Where-Object { $_.Location -and $_.Location -ne 'global' } |
        Sort-Object { $_.ResourceType -ne 'Microsoft.ApiManagement/aigateways' } | Select-Object -First 1)
}
if ($placed) {
    $hubRegion = ($placed[0].Location -replace '\s', '').ToLowerInvariant()
    $candidates = @($hubRegion)
    if ($hubRegion -notin $regions) {
        Write-Warning "The Govern it hub stays in its existing region '$hubRegion', which isn't among the supplied regions ($($regions -join ', '))."
    }
    foreach ($deployment in Get-GovernArmList "/subscriptions/$SubscriptionId/resourceGroups/$($names.HubResourceGroupName)/providers/Microsoft.CognitiveServices/accounts/$($names.HubAccountName)/deployments?api-version=$cognitiveApi") {
        if ($deployment['sku']) { $existingCapacities[$deployment.name] = [int]$deployment.sku.capacity }
    }
}

$selection = $null
$skipped = [Collections.Generic.List[string]]::new()
foreach ($region in $candidates) {
    $reason = $null
    if ($region -notin $gatewayRegions) {
        $reason = "Azure AI Gateway isn't available in '$region'"
    } else {
        try {
            $missing = @(Get-GovernMissingModel $region)
            if ($missing.Count -gt 0) {
                $reason = "'$region' doesn't offer $($missing -join ', ') as GlobalStandard"
            } else {
                $plan = Get-GovernCapacityPlan -Region $region -ExistingCapacities $existingCapacities
                if ($plan.Sufficient) {
                    $selection = @{ Region = $region; Capacities = $plan.Capacities }
                    break
                }
                $reason = "In '$region', $($plan.Reason)"
            }
        } catch {
            $reason = "'$region' could not be checked: $($_.Exception.Message)"
        }
    }
    Write-Warning "Skipping region for the Govern it hub: $reason."
    $skipped.Add($reason)
}
if (-not $selection) {
    throw "No supplied region can host the Govern it hub: $($skipped -join '; '). Supply a region where Azure AI Gateway runs and the govern-catalog.json models have GlobalStandard quota, such as swedencentral."
}
Write-GovernProgress "Govern it hub region: $($selection.Region)."

Invoke-GovernDeletedAccountPurge -AccountNames (@($names.HubAccountName) + @(0..($GovernMaxSpokeAccounts - 1) | ForEach-Object {
    Get-GovernSpokeAccountName -Suffix $names.Suffix -Index $_
}))

if (-not $hubGroup) {
    $null = New-AzResourceGroup -Name $names.HubResourceGroupName -Location $selection.Region -Tag @{ workload = 'govern-it' }
}
$hubScope = "/subscriptions/$SubscriptionId/resourceGroups/$($names.HubResourceGroupName)"
# Reader grants that already exist, ours or anyone's, are left alone so a rerun can't collide with them.
$existingReaders = @(Get-AzRoleAssignment -Scope $hubScope | Where-Object {
    $_.Scope -eq $hubScope -and ($_.RoleDefinitionId -split '/')[-1] -eq $readerRoleId -and [string]::IsNullOrWhiteSpace($_.Condition)
} | ForEach-Object { "$($_.ObjectId)".ToLowerInvariant() })
# The key is a plain string: Az.Resources serializes -TemplateParameterObject to JSON and rejects every SecureString
# ("Unable to serialize secure string value"). The template's @secure() parameter keeps it out of deployment
# history and outputs, and the hook never writes it out.
try {
    $supportCasesKey = New-MhhStablePassword -Purpose 'govern-support-cases-gateway' -Length 32
} catch {
    Write-Warning 'A stable support cases key is unavailable; this run uses a new random key for the gateway and the backend.'
    $keyBytes = [byte[]]::new(24)
    [Security.Cryptography.RandomNumberGenerator]::Fill($keyBytes)
    $supportCasesKey = [Convert]::ToHexString($keyBytes)
}
$hubParameters = @{
    location = $selection.Region
    gatewayName = $names.GatewayName
    hubAccountName = $names.HubAccountName
    logAnalyticsName = $names.LogAnalyticsName
    appInsightsName = $names.AppInsightsName
    containerEnvironmentName = $names.ContainerEnvironmentName
    supportCasesAppName = $names.SupportCasesAppName
    readerObjectIds = @($participants.Keys | Where-Object { $_ -notin $existingReaders })
    capacities = $selection.Capacities
    supportCasesGatewayKey = $supportCasesKey
}
# Preflight rejects a guardrail that references a blocklist that doesn't exist yet, even when the same deployment
# creates the blocklist first. Until the blocklist exists, the hub deploys once without the reference, then again
# with it. Once it exists (404 covers a missing account or resource group too), one deployment converges. With the
# PII guardrail switched off in govern-pii.json, the hub deploys once, without the blocklist.
$blocklistReady = $false
if ($pii.enabled) {
    $blocklistPath = "$hubScope/providers/Microsoft.CognitiveServices/accounts/$($names.HubAccountName)/raiBlocklists/$($pii.blocklistName)?api-version=$cognitiveApi"
    $blocklistReady = [int](Invoke-GovernArm -Path $blocklistPath -AcceptStatus 404).StatusCode -eq 200
}
$hubParameters.attachPiiBlocklist = $blocklistReady
$hub = Invoke-GovernDeployment -ResourceGroupName $names.HubResourceGroupName -Name "govern-hub-$stamp" `
    -TemplateFile (Join-Path $PSScriptRoot 'govern-hub.bicep') -TimeoutMinutes 90 -Parameters $hubParameters
if ($pii.enabled -and -not $blocklistReady) {
    Write-GovernProgress 'Attaching the PII blocklist to the central guardrail, now that the blocklist exists...'
    $attachParameters = $hubParameters.Clone()
    $attachParameters.attachPiiBlocklist = $true
    $hub = Invoke-GovernDeployment -ResourceGroupName $names.HubResourceGroupName -Name "govern-hub-$stamp-pii" `
        -TemplateFile (Join-Path $PSScriptRoot 'govern-hub.bicep') -TimeoutMinutes 90 -Parameters $attachParameters
}
foreach ($key in @('gatewayName', 'gatewayId', 'gatewayLocation', 'gatewayUrl', 'gatewayPrincipalId', 'hubAccountName', 'appInsightsId')) {
    if (-not $hub.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($hub[$key])) {
        throw "The Govern it hub deployment is missing output '$key'. No credentials were published."
    }
}

# The account count is fixed on first run and kept in a tag, so later runs never move a participant's projects.
$spokesGroup = Get-AzResourceGroup | Where-Object { $_.ResourceGroupName -eq $names.SpokesResourceGroupName }
$accountCount = 0
if ($spokesGroup -and $spokesGroup.Tags -and $spokesGroup.Tags.ContainsKey('govern-spoke-accounts')) {
    $null = [int]::TryParse("$($spokesGroup.Tags['govern-spoke-accounts'])", [ref]$accountCount)
}
if ($accountCount -lt 1 -or $accountCount -gt $GovernMaxSpokeAccounts) {
    $accountCount = Get-GovernSpokeAccountCount $participants.Count
    if ($spokesGroup) {
        $indexes = @(Get-AzResource -ResourceGroupName $names.SpokesResourceGroupName | ForEach-Object {
            if ($_.ResourceType -eq 'Microsoft.CognitiveServices/accounts' -and $_.Name -match "^govern-spoke-(\d{2})-$($names.Suffix)$") {
                [int]$Matches[1]
            }
        })
        if ($indexes.Count -gt 0) { $accountCount = ($indexes | Measure-Object -Maximum).Maximum + 1 }
    }
}
if (-not $spokesGroup) {
    $null = New-AzResourceGroup -Name $names.SpokesResourceGroupName -Location $selection.Region `
        -Tag @{ workload = 'govern-it'; 'govern-spoke-accounts' = "$accountCount" }
} elseif (-not $spokesGroup.Tags -or -not $spokesGroup.Tags.ContainsKey('govern-spoke-accounts') -or
    $spokesGroup.Tags['govern-spoke-accounts'] -ne "$accountCount") {
    $null = Update-AzTag -ResourceId $spokesGroup.ResourceId -Tag @{ 'govern-spoke-accounts' = "$accountCount" } -Operation Merge
}

$buckets = [Collections.Generic.List[object]]::new()
for ($i = 0; $i -lt $accountCount; $i++) { $buckets.Add([Collections.Generic.List[object]]::new()) }
foreach ($participant in $participants.Values) {
    $buckets[[int]($participant.BucketSeed % $accountCount)].Add(@{
        objectId = $participant.ObjectId
        labUserName = $participant.LabUserName
        projects = $participant.Projects
    })
}
# 250 projects per Foundry resource: two per participant, with headroom for organizer demo projects.
$largest = ($buckets | ForEach-Object { $_.Count } | Measure-Object -Maximum).Maximum
if ($largest -gt 120) {
    throw "A spoke account would hold $largest participants; at most 120 fit. Remove the 'govern-spoke-accounts' tag and the empty spoke resource group, or split the event."
}
$null = Invoke-GovernDeployment -ResourceGroupName $names.SpokesResourceGroupName -Name "govern-spokes-$stamp" `
    -TemplateFile (Join-Path $PSScriptRoot 'govern-spokes.bicep') -TimeoutMinutes 240 -Parameters @{
        location = $selection.Region
        hubResourceGroupName = $names.HubResourceGroupName
        gatewayName = $hub.gatewayName
        gatewayId = $hub.gatewayId
        gatewayUrl = $hub.gatewayUrl
        gatewayLocation = $hub.gatewayLocation
        accountNames = [object[]]@(for ($i = 0; $i -lt $accountCount; $i++) { Get-GovernSpokeAccountName -Suffix $names.Suffix -Index $i })
        buckets = [object[]]@(foreach ($bucket in $buckets) { , [object[]]$bucket.ToArray() })
    }

if (Connect-GovernTelemetry -Hub $hub) { Write-GovernProgress 'The AI Gateway exports metrics, logs and traces to the hub Application Insights.' }
Write-GovernProgress "Govern it hub ready: $($hub.gatewayName) with $($participants.Count) participants in $accountCount spoke accounts."

$credentials = [ordered]@{
    GovernGatewayName = @($hub.gatewayName, 'Lab 06: the event-wide Azure AI Gateway. Select it in the gateway switcher at https://ai.gateway.azure.com.')
    GovernGatewayUrl = @($hub.gatewayUrl, 'Lab 06: runtime URL that your projects'' connections call. You never need a key.')
    GovernHubSubscriptionId = @($SubscriptionId, 'Lab 06: subscription of the governance hub. You have Reader on its hub resource group.')
    GovernHubResourceGroup = @($names.HubResourceGroupName, 'Lab 06: the platform team''s hub resources, read-only for you.')
    GovernCentralFoundryName = @($hub.hubAccountName, 'Lab 06: central Foundry account with the models and the guardrail behind the gateway.')
    GovernRegion = @($selection.Region, 'Lab 06: region of the governance hub and the team projects.')
}
foreach ($name in $credentials.Keys) {
    @{ HackboxCredential = @{ name = $name; value = $credentials[$name][0]; note = $credentials[$name][1] } }
}
