# Deploys the event's AI platform: a central Foundry run by a company platform team, published through an Azure AI
# Gateway, both instrumented, with read-only views for every participant. Called once per event by
# ..\global-event-deploy.ps1. Returns the values to publish as credentials; throws on failure.
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string[]]$Regions,

    [Parameter(Mandatory = $true)]
    [string[]]$ViewerObjectIds
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'ai-platform-names.ps1')

$catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ai-platform-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
$cognitiveApi = '2025-06-01'
$metricsPublisherRoleId = '3913510d-42f4-4e42-8a64-420c390055eb'
$monitoringReaderRoleId = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
$monitoringDataReaderRoleId = 'b0d8363b-8ddd-447d-831f-62ca05bff136'
$logAnalyticsReaderRoleId = '73c42c96-874c-492b-b04d-ab87d138a893'
# Published preview regions; used only when the provider can't be read.
$fallbackGatewayRegions = @('eastus2', 'swedencentral')

$viewerIds = @($ViewerObjectIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object {
    $id = [guid]::Empty
    if (-not [guid]::TryParse($_.Trim(), [ref]$id) -or $id -eq [guid]::Empty) { throw "'$_' is not an Entra object ID." }
    $id.ToString()
} | Select-Object -Unique)
if ($viewerIds.Count -eq 0) { throw 'No participant object IDs were supplied, so nobody could view the AI platform.' }

$eventName = Get-AiPlatformEventName
$names = Get-AiPlatformNames -SubscriptionId $SubscriptionId -EventName $eventName
$scope = "/subscriptions/$SubscriptionId/resourceGroups/$($names.ResourceGroupName)"
$stamp = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')

function Write-AiPlatformProgress([string]$Message) {
    Write-Information -MessageData "[ai-platform] $Message" -InformationAction Continue
}

function Invoke-AiPlatformArm {
    param([string]$Path, [string]$Method = 'GET', [int[]]$AcceptStatus = @())
    for ($attempt = 1; ; $attempt++) {
        $response = Invoke-AzRestMethod -Method $Method -Path $Path
        $status = [int]$response.StatusCode
        if (($status -ge 200 -and $status -lt 300) -or $status -in $AcceptStatus) { return $response }
        if (($status -eq 429 -or $status -ge 500) -and $attempt -lt 5) {
            Write-AiPlatformProgress "Azure Resource Manager $Method $Path returned HTTP $status on attempt $attempt; retrying in $(10 * $attempt) seconds."
            Start-Sleep -Seconds (10 * $attempt)
            continue
        }
        throw "Azure Resource Manager $Method $Path failed with HTTP $status. $($response.Content)"
    }
}

function Get-AiPlatformArmList([string]$Path) {
    $next = $Path
    while ($next) {
        $response = Invoke-AiPlatformArm -Path $next -AcceptStatus 404
        if ([int]$response.StatusCode -eq 404) { return }
        $page = $response.Content | ConvertFrom-Json -AsHashtable
        foreach ($item in @($page['value'])) { if ($null -ne $item) { $item } }
        $next = if ($page['nextLink']) { ([uri]$page['nextLink']).PathAndQuery } else { $null }
    }
}

function Register-AiPlatformProvider {
    $namespaces = @('Microsoft.ApiManagement', 'Microsoft.CognitiveServices', 'Microsoft.OperationalInsights', 'Microsoft.Insights')
    foreach ($namespace in $namespaces) {
        $state = @(Get-AzResourceProvider -ProviderNamespace $namespace)[0].RegistrationState
        if ($state -ne 'Registered') { $null = Register-AzResourceProvider -ProviderNamespace $namespace }
    }
    $deadline = [DateTime]::UtcNow.AddMinutes(15)
    while ($true) {
        $pending = @($namespaces | Where-Object { @(Get-AzResourceProvider -ProviderNamespace $_)[0].RegistrationState -ne 'Registered' })
        if ($pending.Count -eq 0) { return }
        if ([DateTime]::UtcNow -ge $deadline) { throw "Resource providers are still registering after 15 minutes: $($pending -join ', ')." }
        Start-Sleep -Seconds 20
        Update-MhhToken | Out-Null
    }
}

function Get-AiPlatformGatewayRegion {
    try {
        $locations = @(Get-AzResourceProvider -ProviderNamespace 'Microsoft.ApiManagement' |
            ForEach-Object { $_.ResourceTypes } | Where-Object { $_.ResourceTypeName -eq 'aigateways' } |
            ForEach-Object { $_.Locations } | ForEach-Object { ($_ -replace '\s', '').ToLowerInvariant() } |
            Where-Object { $_ } | Select-Object -Unique)
        if ($locations.Count -gt 0) { return $locations }
    } catch {
        Write-Warning "Azure AI Gateway regions could not be read: $($_.Exception.Message)"
    }
    Write-Warning "Using the published Azure AI Gateway preview regions: $($fallbackGatewayRegions -join ', ')."
    $fallbackGatewayRegions
}

function Get-AiPlatformMissingModel([string]$Region) {
    $available = @(Get-AiPlatformArmList "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region/models?api-version=$cognitiveApi")
    foreach ($model in $catalog.models) {
        $match = @($available | Where-Object {
            $_['model'] -and $_.model['name'] -eq $model.model -and $_.model['version'] -eq $model.version -and
            @($_.model['skus'] | Where-Object { $_ -and $_['name'] -eq 'GlobalStandard' }).Count -gt 0
        })
        if ($match.Count -eq 0) { "$($model.model) $($model.version)" }
    }
}

# Sizes each central deployment for the room within the quota left in the region. A rerun counts the platform's
# existing deployments as available, because updating them in place frees their own quota.
function Get-AiPlatformCapacityPlan([string]$Region, [hashtable]$ExistingCapacities) {
    $usages = @(Get-AiPlatformArmList "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Region/usages?api-version=$cognitiveApi")
    $capacities = @{}
    foreach ($model in $catalog.models) {
        $wanted = [Math]::Min([int]$model.maximumCapacity, [Math]::Max([int]$model.minimumCapacity, [int]$model.capacityPerParticipant * $viewerIds.Count))
        $usage = $usages | Where-Object { $_['name'] -and $_.name['value'] -eq "OpenAI.GlobalStandard.$($model.model)" } | Select-Object -First 1
        $requested = $wanted
        if ($usage) {
            $free = [int]$usage.limit - [int]$usage.currentValue + [int]($ExistingCapacities[$model.deployment] ?? 0)
            Write-AiPlatformProgress "In '$Region', $($model.model) quota: limit $($usage.limit), used $($usage.currentValue), this platform's existing $([int]($ExistingCapacities[$model.deployment] ?? 0)), free $free."
            if ($free -lt [int]$model.minimumCapacity) {
                return @{ Sufficient = $false; Reason = "$($model.model) has $free GlobalStandard capacity left, below the minimum $($model.minimumCapacity)" }
            }
            $wanted = [Math]::Min($wanted, $free)
        } else {
            Write-AiPlatformProgress "In '$Region', no GlobalStandard usage was reported for $($model.model); not capping it by quota."
        }
        Write-AiPlatformProgress "Sizing '$($model.deployment)' ($($model.model)) at $wanted capacity units: $($model.capacityPerParticipant) per participant x $($viewerIds.Count) = $requested after the $($model.minimumCapacity)-$($model.maximumCapacity) range."
        $capacities[$model.deployment] = $wanted
    }
    @{ Sufficient = $true; Capacities = $capacities }
}

# Frees the stable account name when an earlier platform was deleted but its Foundry account is still soft-deleted.
function Invoke-AiPlatformDeletedAccountPurge([string]$AccountName) {
    try {
        $deletedPath = "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/deletedAccounts?api-version=$cognitiveApi"
        $deleted = @(Get-AiPlatformArmList $deletedPath | Where-Object { $_['name'] -eq $AccountName })
        if ($deleted.Count -eq 0) { return }
        Write-Warning "Purging soft-deleted Foundry account '$AccountName' so the AI platform can reuse its name."
        $null = Invoke-AiPlatformArm -Method DELETE -Path "$($deleted[0].id)?api-version=$cognitiveApi" -AcceptStatus 404
        for ($attempt = 1; $attempt -le 20; $attempt++) {
            Start-Sleep -Seconds 15
            Update-MhhToken | Out-Null
            if (@(Get-AiPlatformArmList $deletedPath | Where-Object { $_['name'] -eq $AccountName }).Count -eq 0) { return }
        }
    } catch {
        Write-Warning "Soft-deleted Foundry accounts could not be checked or purged: $($_.Exception.Message)"
    }
}

function Get-AiPlatformDeploymentFailure([string]$ResourceGroupName, [string]$DeploymentName, [int]$Depth = 0) {
    try {
        $operations = @(Get-AzResourceGroupDeploymentOperation -ResourceGroupName $ResourceGroupName -DeploymentName $DeploymentName -ErrorAction Stop |
            Where-Object { $_.ProvisioningState -eq 'Failed' })
    } catch {
        return "Operations of '$DeploymentName' could not be read: $($_.Exception.Message)"
    }
    foreach ($operation in $operations) {
        if ($Depth -lt 3 -and $operation.TargetResource -match '/resourceGroups/([^/]+)/providers/Microsoft\.Resources/deployments/([^/]+)$') {
            Get-AiPlatformDeploymentFailure -ResourceGroupName $Matches[1] -DeploymentName $Matches[2] -Depth ($Depth + 1)
        }
        "$($operation.TargetResource): $($operation.StatusMessage)"
    }
}

function Test-AiPlatformSameDeployment($Deployment, $Previous) {
    if (-not $Previous) { return $false }
    $id = $Deployment.PSObject.Properties['CorrelationId']
    $previousId = $Previous.PSObject.Properties['CorrelationId']
    if ($id -and $previousId -and $id.Value -and $previousId.Value) { return $id.Value -eq $previousId.Value }
    $Deployment.Timestamp -eq $Previous.Timestamp
}

# Reader and viewer roles can't restrict a participant who can already write to the platform's subscription: they
# could change the gateway or grant themselves inference on the central Foundry. Such a platform isn't offered, and
# an existing one is tagged rejected so participant hooks stop connecting to it until a rerun passes this check.
function Assert-AiPlatformParticipantsCannotWrite($Group) {
    $subscriptionScope = "/subscriptions/$SubscriptionId"
    $writerRoleIds = @(
        '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'  # Owner
        'b24988ac-6180-42a0-ab88-20f7382dd24c'  # Contributor
        '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9'  # User Access Administrator
        'f58310d9-a9f6-439a-9e8d-f62e7b41a168'  # Role Based Access Control Administrator
    )
    $writers = @(Get-AzRoleAssignment -Scope $subscriptionScope | Where-Object {
        $_.ObjectId -in $viewerIds -and ($_.RoleDefinitionId -split '/')[-1] -in $writerRoleIds -and (
            $_.Scope -eq $subscriptionScope -or $_.Scope -notlike '/subscriptions/*' -or
            $_.Scope -eq $scope -or $_.Scope -like "$scope/*")
    } | ForEach-Object { $_.ObjectId } | Select-Object -Unique)
    if ($writers.Count -gt 0) {
        if ($Group) { $null = Update-AzTag -ResourceId $Group.ResourceId -Tag @{ $script:AiPlatformStateTag = 'rejected' } -Operation Merge }
        throw "Participants $($writers -join ', ') can write to subscription $SubscriptionId, for example as subscription owners, so the platform's read-only views can't be enforced. Run the event with DeploymentType 'resourcegroup' or 'subscription', or switch the AI platform off."
    }
}

# Submits a long deployment in the background and polls it, refreshing credentials between polls. Preflight runs
# first, so a rejected template fails with Azure's reasons instead of an empty background job.
function Invoke-AiPlatformDeployment {
    param([string]$Name, [string]$TemplateFile, [hashtable]$Parameters, [int]$TimeoutMinutes)
    $resourceGroupName = $names.ResourceGroupName
    Update-MhhToken | Out-Null
    $validation = @(Test-AzResourceGroupDeployment -ResourceGroupName $resourceGroupName -TemplateFile $TemplateFile `
        -TemplateParameterObject $Parameters -Mode Incremental | ForEach-Object { $_ })
    $problems = @($validation | Where-Object { $_ } | ForEach-Object { "$($_.Code): $($_.Message)".Trim() })
    if ($problems.Count -gt 0) {
        throw "Deployment '$Name' failed preflight validation: $($problems -join ' | ')"
    }
    # A rerun reuses the name; until this submission replaces it, the record is the earlier run's result.
    $previous = Get-AzResourceGroupDeployment -ResourceGroupName $resourceGroupName -Name $Name -ErrorAction SilentlyContinue
    Write-AiPlatformProgress "Submitting deployment '$Name' to resource group $resourceGroupName (timeout $TimeoutMinutes minutes)$(if ($previous) { "; replacing an earlier run that ended as $($previous.ProvisioningState)" })."
    $job = New-AzResourceGroupDeployment -Name $Name -ResourceGroupName $resourceGroupName -TemplateFile $TemplateFile `
        -TemplateParameterObject $Parameters -Mode Incremental -AsJob
    $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
    while ($true) {
        Start-Sleep -Seconds 30
        Update-MhhToken | Out-Null
        try {
            $deployment = Get-AzResourceGroupDeployment -ResourceGroupName $resourceGroupName -Name $Name -ErrorAction Stop
        } catch {
            $deployment = $null
        }
        if ($deployment -and (Test-AiPlatformSameDeployment $deployment $previous)) { $deployment = $null }
        $state = if ($deployment) { $deployment.ProvisioningState } else { 'NotStarted' }
        if ($state -in @('Succeeded', 'Failed', 'Canceled')) { break }
        if (-not $deployment -and $job.State -in @('Failed', 'Stopped', 'Completed')) {
            $reasons = @($job.ChildJobs + $job | ForEach-Object { $_.Error } | Where-Object { $_ } | ForEach-Object { "$($_.Exception.Message)" })
            throw "Deployment '$Name' was not accepted: $(if ($reasons) { $reasons -join ' | ' } else { "the job ended as $($job.State)" })"
        }
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Timed out after $TimeoutMinutes minutes waiting for deployment '$Name'. It continues in Azure; rerun the hook to reconcile."
        }
        Write-AiPlatformProgress "Waiting for deployment '$Name' ($state)..."
    }
    if ($state -ne 'Succeeded') {
        $failures = @(Get-AiPlatformDeploymentFailure -ResourceGroupName $resourceGroupName -DeploymentName $Name)
        throw "Deployment '$Name' ended as $state. $($failures -join ' | ')"
    }
    $correlation = $deployment.PSObject.Properties['CorrelationId']
    Write-AiPlatformProgress "Deployment '$Name' succeeded$(if ($correlation -and $correlation.Value) { " (correlation ID $($correlation.Value))" })."
    $outputs = @{}
    if ($deployment.Outputs) {
        foreach ($key in $deployment.Outputs.Keys) { $outputs[$key] = $deployment.Outputs[$key].Value }
    }
    $outputs
}

function Grant-AiPlatformRole([string]$ObjectId, [string]$RoleId, [string]$Scope, [string]$ObjectType) {
    $granted = @(Get-AzRoleAssignment -ObjectId $ObjectId -Scope $Scope | Where-Object {
        $_.Scope -eq $Scope -and ($_.RoleDefinitionId -split '/')[-1] -eq $RoleId
    })
    if ($granted.Count -eq 0) {
        $null = New-AzRoleAssignment -ObjectId $ObjectId -RoleDefinitionId $RoleId -Scope $Scope -ObjectType $ObjectType
    }
}

# Optional: without it the platform works, but the AI Gateway portal's Monitoring pages stay empty.
function Connect-AiPlatformTelemetry([hashtable]$Platform) {
    try {
        $component = $null
        for ($attempt = 1; $attempt -le 40; $attempt++) {
            Update-MhhToken | Out-Null
            $candidate = (Invoke-AiPlatformArm -Path "$($Platform.appInsightsId)?api-version=2020-02-02").Content | ConvertFrom-Json -AsHashtable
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
        Grant-AiPlatformRole -ObjectId $Platform.gatewayPrincipalId -RoleId $metricsPublisherRoleId -Scope $dcr -ObjectType 'ServicePrincipal'
        $parameters = @{
            gatewayName = $Platform.gatewayName
            metricsEndpoint = $component.properties.OTLPMetricsEndpoint
            logsEndpoint = $component.properties.OTLPLogsEndpoint
            tracesEndpoint = $component.properties.OTLPTracesEndpoint
        }
        for ($attempt = 1; ; $attempt++) {
            try {
                $null = Invoke-AiPlatformDeployment -Name "ai-platform-telemetry-$stamp-$attempt" -Parameters $parameters `
                    -TemplateFile (Join-Path $PSScriptRoot 'ai-platform-telemetry.bicep') -TimeoutMinutes 15
                break
            } catch {
                if ($attempt -ge 6) { throw }
                Write-Warning "Telemetry exporter attempt $attempt failed, typically while the role assignment propagates: $($_.Exception.Message)"
                Start-Sleep -Seconds 30
            }
        }
        # The gateway dashboards read the OTLP data in the component's managed resource group.
        $managedGroup = ($dcr -split '/providers/')[0]
        # One listing instead of one lookup per viewer and role keeps a rerun for hundreds of participants fast.
        $granted = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($assignment in @(Get-AzRoleAssignment -Scope $managedGroup | Where-Object { $_.Scope -eq $managedGroup })) {
            $null = $granted.Add("$($assignment.ObjectId)|$(($assignment.RoleDefinitionId -split '/')[-1])")
        }
        foreach ($viewer in $viewerIds) {
            foreach ($role in @($monitoringReaderRoleId, $monitoringDataReaderRoleId, $logAnalyticsReaderRoleId)) {
                if ($granted.Contains("$viewer|$role")) { continue }
                try {
                    $null = New-AzRoleAssignment -ObjectId $viewer -RoleDefinitionId $role -Scope $managedGroup -ObjectType 'User'
                } catch {
                    Write-Warning "Viewer $viewer did not get role $role on the gateway telemetry: $($_.Exception.Message)"
                }
            }
        }
        $true
    } catch {
        Write-Warning "AI Gateway telemetry was not configured: $($_.Exception.Message) The platform still works. Rerun the hook, or select Monitoring > Configure in the AI Gateway portal."
        $false
    }
}

Update-MhhToken | Out-Null
$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw 'The authenticated subscription must match SubscriptionId. MicroHack must supply the authenticated context.'
}
Write-AiPlatformProgress "Preparing the AI platform of event '$eventName' for $($viewerIds.Count) participants in subscription $SubscriptionId..."

# Once participants are known not to write to its subscription, the platform is marked deploying. Participant hooks
# (connect-ai-platform.ps1) keep using the last succeeded deployment until this run replaces it, wait while it runs,
# and never connect to a platform that has not deployed once.
$group = Get-AzResourceGroup | Where-Object { $_.ResourceGroupName -eq $names.ResourceGroupName }
Assert-AiPlatformParticipantsCannotWrite $group
if ($group) {
    $null = Update-AzTag -ResourceId $group.ResourceId -Tag @{ $script:AiPlatformEventTag = $eventName; $script:AiPlatformStateTag = 'deploying' } -Operation Merge
}
Register-AiPlatformProvider
$gatewayRegions = @(Get-AiPlatformGatewayRegion)

# Platform resources never move: the gateway URL is in every participant connection.
$candidates = $Regions
$existingCapacities = @{}
$placed = @(if ($group) {
    Get-AzResource -ResourceGroupName $names.ResourceGroupName | Where-Object { $_.Location -and $_.Location -ne 'global' } |
        Sort-Object { $_.ResourceType -ne 'Microsoft.ApiManagement/aigateways' } | Select-Object -First 1
})
if ($placed.Count -gt 0) {
    $candidates = @(($placed[0].Location -replace '\s', '').ToLowerInvariant())
    foreach ($deployment in Get-AiPlatformArmList "$scope/providers/Microsoft.CognitiveServices/accounts/$($names.FoundryAccountName)/deployments?api-version=$cognitiveApi") {
        if ($deployment['sku']) { $existingCapacities[$deployment.name] = [int]$deployment.sku.capacity }
    }
    Write-AiPlatformProgress "Existing platform found in '$($candidates[0])'; keeping that region. Existing model capacities: $(if ($existingCapacities.Count) { ($existingCapacities.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ' } else { 'none' })."
}
Write-AiPlatformProgress "Candidate regions: $($candidates -join ', '). Azure AI Gateway regions: $($gatewayRegions -join ', ')."

$selection = $null
$skipped = [Collections.Generic.List[string]]::new()
foreach ($region in $candidates) {
    $reason = $null
    if ($region -notin $gatewayRegions) {
        $reason = "Azure AI Gateway isn't available in '$region'"
    } else {
        try {
            $missing = @(Get-AiPlatformMissingModel $region)
            if ($missing.Count -gt 0) {
                $reason = "'$region' doesn't offer $($missing -join ', ') as GlobalStandard"
            } else {
                $plan = Get-AiPlatformCapacityPlan -Region $region -ExistingCapacities $existingCapacities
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
    Write-Warning "Skipping region for the AI platform: $reason."
    $skipped.Add($reason)
}
if (-not $selection) {
    throw "No supplied region can host the AI platform: $($skipped -join '; '). Supply a region where Azure AI Gateway runs and ai-platform-catalog.json's models have GlobalStandard quota, such as swedencentral."
}
Write-AiPlatformProgress "Region: $($selection.Region). Capacities: $(($selection.Capacities.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ')."

Invoke-AiPlatformDeletedAccountPurge -AccountName $names.FoundryAccountName
if (-not $group) {
    $group = New-AzResourceGroup -Name $names.ResourceGroupName -Location $selection.Region `
        -Tag @{ workload = 'ai-platform'; $script:AiPlatformEventTag = $eventName; $script:AiPlatformStateTag = 'deploying' }
}

$role = New-AzDeployment -Name "ai-platform-viewer-role-$stamp" -Location $selection.Region `
    -TemplateFile (Join-Path $PSScriptRoot 'ai-platform-viewer-role.bicep') `
    -TemplateParameterObject @{ resourceGroupName = $names.ResourceGroupName }
if ($role.ProvisioningState -ne 'Succeeded') { throw 'The AI Platform Foundry Viewer role could not be created.' }
$roleDefinitionId = $role.Outputs['roleDefinitionId'].Value
# A new custom role can take minutes to replicate, and assigning it earlier fails the whole platform deployment.
for ($attempt = 1; -not (Get-AzRoleDefinition -Id ($roleDefinitionId -split '/')[-1] -Scope $scope -ErrorAction SilentlyContinue); $attempt++) {
    if ($attempt -gt 20) { throw 'The AI Platform Foundry Viewer role did not become available within 10 minutes.' }
    Start-Sleep -Seconds 30
    Update-MhhToken | Out-Null
}

$platform = Invoke-AiPlatformDeployment -Name $script:AiPlatformDeploymentName `
    -TemplateFile (Join-Path $PSScriptRoot 'ai-platform.bicep') -TimeoutMinutes 90 -Parameters @{
        location = $selection.Region
        foundryAccountName = $names.FoundryAccountName
        gatewayName = $names.GatewayName
        logAnalyticsName = $names.LogAnalyticsName
        appInsightsName = $names.AppInsightsName
        capacities = $selection.Capacities
        viewers = @($viewerIds | ForEach-Object { @{ principalId = $_; principalType = 'User' } })
        foundryViewerRoleId = $roleDefinitionId
    }
foreach ($key in @('gatewayName', 'gatewayId', 'gatewayUrl', 'gatewayPrincipalId', 'foundryAccountName',
    'foundryProjectName', 'foundryProjectEndpoint', 'appInsightsId')) {
    if (-not $platform.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($platform[$key])) {
        throw "The AI platform deployment is missing output '$key'."
    }
}

$telemetry = Connect-AiPlatformTelemetry -Platform $platform
$readyTags = @{ $script:AiPlatformEventTag = $eventName; $script:AiPlatformStateTag = 'ready'; 'ai-platform-telemetry' = $(if ($telemetry) { 'enabled' } else { 'failed' }) }
$null = Update-AzTag -ResourceId $group.ResourceId -Tag $readyTags -Operation Merge
Write-AiPlatformProgress "Resource group $($names.ResourceGroupName) tagged '$($script:AiPlatformStateTag)=ready'; participant hooks can now connect."
Write-AiPlatformProgress "Ready: gateway $($platform.gatewayName), Foundry $($platform.foundryAccountName)."

[ordered]@{
    AiPlatformSubscriptionId = $SubscriptionId
    AiPlatformResourceGroup = $names.ResourceGroupName
    AiPlatformRegion = $selection.Region
    AiPlatformFoundryName = $platform.foundryAccountName
    AiPlatformFoundryProjectEndpoint = $platform.foundryProjectEndpoint
    AiPlatformGatewayName = $platform.gatewayName
    AiPlatformGatewayUrl = $platform.gatewayUrl
    AiPlatformModelsEndpoint = "$($platform.gatewayUrl)/default/models/openai/v1"
    AiPlatformModelsConnection = $catalog.connections.models
    AiPlatformLearnMcpEndpoint = "$($platform.gatewayUrl)/default/toolservers/learn/mcp"
}
