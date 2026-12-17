param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('subscription', 'resourcegroup', 'resourcegroup-with-subscriptionowner')]
    [string]$DeploymentType,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [string]$ResourceGroupName = '',
    [string[]]$PreferredLocation = @(),
    [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# The platform can replace the shared content folder while participant jobs still run, so each job runs from a
# private, verified copy instead of reading lab files from that folder for its whole duration.
if (-not $env:BOOTCAMP_CONTENT_SNAPSHOT) {
    function Get-BootcampContentManifest([string]$Root) {
        $prefix = $Root.TrimEnd('\', '/').Length + 1
        @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force | ForEach-Object {
            "$($_.FullName.Substring($prefix).Replace('\', '/'))|$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)"
        } | Sort-Object -CaseSensitive) -join "`n"
    }
    $snapshot = $null
    for ($attempt = 1; -not $snapshot; $attempt++) {
        $candidate = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-content-$([guid]::NewGuid().ToString('N'))"
        try {
            Copy-Item -LiteralPath $PSScriptRoot -Destination $candidate -Recurse -Force -ErrorAction Stop
            if ((Get-BootcampContentManifest $candidate) -ceq (Get-BootcampContentManifest $PSScriptRoot)) {
                $snapshot = $candidate
            } else {
                throw 'the lab content changed while it was being copied'
            }
        } catch {
            Remove-Item -LiteralPath $candidate -Recurse -Force -ErrorAction SilentlyContinue
            if ($attempt -ge 3) { throw "The lab content could not be copied consistently: $_. No resources were changed." }
            Start-Sleep -Seconds 10
        }
    }
    $env:BOOTCAMP_CONTENT_SNAPSHOT = $snapshot
    $previousPath = $env:PATH
    $previousAzdConfigDir = $env:AZD_CONFIG_DIR
    $previousAzdTelemetry = $env:AZURE_DEV_COLLECT_TELEMETRY
    $previousTmpDir = $env:TMPDIR
    try {
        & (Join-Path $snapshot 'deploy-lab.ps1') @PSBoundParameters
    } finally {
        $env:BOOTCAMP_CONTENT_SNAPSHOT = $null
        $env:PATH = $previousPath
        $env:AZD_CONFIG_DIR = $previousAzdConfigDir
        $env:AZURE_DEV_COLLECT_TELEMETRY = $previousAzdTelemetry
        $env:TMPDIR = $previousTmpDir
        Remove-Item -LiteralPath $snapshot -Recurse -Force -ErrorAction SilentlyContinue
    }
    return
}

$regions = @($PreferredLocation | ForEach-Object { $_ -split ',' } |
    ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
if ($regions.Count -eq 0) {
    throw 'PreferredLocation must contain at least one platform-supplied region; no default region is defined.'
}
if ($AllowedEntraUserIds.Count -eq 0 -or @($AllowedEntraUserIds | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
    throw 'AllowedEntraUserIds must contain the participant Entra object IDs.'
}
$enableLab5 = $env:BOOTCAMP_SKIP_LAB5 -cne 'true'
$enableLab4 = $env:BOOTCAMP_SKIP_LAB4 -cne 'true'
if ($enableLab5) {
    $null = Get-Command az -ErrorAction Stop
    if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'dataset\lab5-assets-v1.zip') -PathType Leaf)) {
        throw 'The packaged lab5 dataset is missing. No resources were changed.'
    }
}
if ($enableLab4 -or $enableLab5) {
    . (Join-Path $PSScriptRoot 'azd-bootstrap.ps1')
    Initialize-BootcampAzd -RunDirectory $PSScriptRoot
}
if ($DeploymentType -eq 'subscription') {
    $stableHash = Get-MhhStableHash ($AllowedEntraUserIds | Sort-Object -Unique) -Length 24
    $ResourceGroupName = "lab-$stableHash"
} elseif ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
    throw "ResourceGroupName must be provided for DeploymentType '$DeploymentType'."
}

$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw 'The authenticated subscription must match SubscriptionId. MicroHack must supply the authenticated context.'
}

$armToken = (Get-AzAccessToken -ResourceUrl 'https://management.azure.com/').Token
$tokenText = if ($armToken -is [securestring]) {
    [System.Net.NetworkCredential]::new('', $armToken).Password
} elseif ($armToken -is [string]) {
    $armToken
} else {
    throw 'The authenticated provisioner token is unavailable.'
}
$parts = $tokenText -split '\.'
if ($parts.Count -ne 3 -or $parts[1] -notmatch '^[A-Za-z0-9_-]+$') {
    throw 'The authenticated provisioner token does not contain a valid object ID.'
}
try {
    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    $payload += '=' * ((4 - $payload.Length % 4) % 4)
    $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) |
        ConvertFrom-Json -AsHashtable -ErrorAction Stop
    $provisionerId = [guid]::Empty
    if (-not $claims.ContainsKey('oid') -or -not [guid]::TryParse($claims.oid, [ref]$provisionerId) -or
        $provisionerId -eq [guid]::Empty) {
        throw 'Missing object ID.'
    }
} catch {
    throw 'The authenticated provisioner token does not contain a valid object ID.'
} finally {
    Remove-Variable armToken, tokenText, parts -ErrorAction SilentlyContinue
}

$group = Get-AzResourceGroup | Where-Object { $_.ResourceGroupName -eq $ResourceGroupName }
$resources = @(if ($group) { Get-AzResource -ResourceGroupName $ResourceGroupName })
$existingStorageAccountTags = @{}
$existingSearchServiceSkus = @{}
$existingSearchServiceNames = @()
$ownedSearchServiceNames = @()
$existingFunctionAppTags = @{}
$previousCoreDeployment = Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName `
    -Name 'bootcamp-core' -ErrorAction SilentlyContinue
$previousSearchEndpoint = ''
$previousDeploymentOutputs = if ($previousCoreDeployment -and $previousCoreDeployment.PSObject.Properties['Outputs']) {
    $previousCoreDeployment.Outputs
} elseif ($previousCoreDeployment -is [System.Collections.IDictionary] -and $previousCoreDeployment.Contains('Outputs')) {
    $previousCoreDeployment['Outputs']
} else {
    $null
}
if ($previousDeploymentOutputs -and $previousDeploymentOutputs.SearchEndpoint) {
    $previousSearchEndpoint = [string]$previousDeploymentOutputs.SearchEndpoint.Value
}
foreach ($resource in $resources) {
    if ($resource.ResourceType -eq 'Microsoft.Web/sites') {
        $existingFunctionAppTags[$resource.Name] = $(if ($null -ne $resource.Tags) { $resource.Tags } else { @{} })
    }
    if ($resource.ResourceType -eq 'Microsoft.Search/searchServices') {
        if ([string]::IsNullOrWhiteSpace($resource.Name)) {
            throw 'Search service inventory contains a resource without a name.'
        }
        $existingSearchServiceNames += $resource.Name
        $path = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Search/searchServices/$($resource.Name)?api-version=2026-11-01"
        $search = (Invoke-AzRestMethod -Method GET -Path $path).Content |
            ConvertFrom-Json -AsHashtable -ErrorAction Stop
        $searchEndpoint = "https://$($resource.Name).search.windows.net"
        $resourceTags = @{}
        if ($resource -is [System.Collections.IDictionary] -and $resource.Contains('Tags')) {
            $resourceTags = $resource['Tags']
        } elseif ($resource.PSObject.Properties['Tags']) {
            $resourceTags = $resource.Tags
        }
        $isBootcampSearch = ($resourceTags -and $resourceTags['bootcamp-managed'] -ceq 'foundry-bootcamp') -or
            ($previousSearchEndpoint -and $previousSearchEndpoint.TrimEnd('/') -ieq $searchEndpoint)
        if (-not $isBootcampSearch) { continue }
        $ownedSearchServiceNames += $resource.Name
        if (-not $search -or -not $search.ContainsKey('sku') -or -not $search.sku -or
            -not $search.sku.ContainsKey('name') -or [string]::IsNullOrWhiteSpace($search.sku.name)) {
            throw "Existing Search service '$($resource.Name)' has no readable SKU. No tier change was attempted."
        }
        $existingSearchServiceSkus[$resource.Name.ToLowerInvariant()] = $search.sku.name.ToLowerInvariant()
    }
    if ($resource.ResourceType -ne 'Microsoft.Storage/storageAccounts') { continue }
    $tags = @{}
    if ($null -ne $resource.Tags) {
        foreach ($name in $resource.Tags.Keys) {
            if ($name -ine 'SecurityControl') { $tags[$name] = $resource.Tags[$name] }
        }
    }
    $existingStorageAccountTags[$resource.Name] = $tags
}
$eventId = if ($env:MHH_EVENTID) { $env:MHH_EVENTID.Trim() } else { '' }
$managedSearchServiceNames = @($ownedSearchServiceNames | Where-Object { $_ -match '^srch-[a-z0-9]{13}$' })
if ([string]::IsNullOrWhiteSpace($eventId) -and $managedSearchServiceNames.Count -gt 1) {
    throw "Resource group '$ResourceGroupName' contains multiple bootcamp Search services, but MHH_EVENTID is unavailable to select one safely."
}
if ([string]::IsNullOrWhiteSpace($eventId) -and $managedSearchServiceNames.Count -eq 0) {
    throw 'MHH_EVENTID is required to name a new Azure AI Search service. No resources were changed.'
}
$preservedSearchServiceName = if ([string]::IsNullOrWhiteSpace($eventId)) { $managedSearchServiceNames[0] } else { '' }
$template = Join-Path $PSScriptRoot 'foundry-core.bicep'
$parameters = @{
    participantObjectIds = $AllowedEntraUserIds
    eventId = $eventId
    existingSearchServiceNames = $existingSearchServiceNames
    ownedSearchServiceNames = $ownedSearchServiceNames
    preservedSearchServiceName = $preservedSearchServiceName
    provisionerObjectId = $provisionerId.ToString()
    existingStorageAccountTags = $existingStorageAccountTags
    existingSearchServiceSkus = $existingSearchServiceSkus
    enableLab5 = $enableLab5
    enableLab4 = $enableLab4
    existingFunctionAppTags = $existingFunctionAppTags
}

# The MicroHack helper can delete the entire RG on recycle, including same-region retries.
if ($env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING -ceq 'true' -and $resources.Count -eq 0) {
    if ($group) {
        if (-not $group.Tags -or $group.Tags['bootcamp-disposable-initial-scope'] -cne 'true') {
            throw 'Initial resource group is not explicitly marked disposable. Retain the scope and use incremental provisioning.'
        }
        if ($group.Tags.Count -ne 1 -or $group.ProvisioningState -ne 'Succeeded') {
            throw 'Initial resource group is not disposable: existing metadata or an active lifecycle operation must be preserved.'
        }
        $locks = @(Get-AzResourceLock -ResourceGroupName $ResourceGroupName)
        $history = @(Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName)
        $extraAccess = @(Get-AzRoleAssignment -Scope $group.ResourceId | Where-Object {
            $_.Scope -eq $group.ResourceId -and (
                $_.ObjectId -notin $AllowedEntraUserIds -or
                ($_.RoleDefinitionId -split '/')[-1] -ne '8e3af657-a8ff-443c-a75c-2fe8c4bcb635' -or
                -not [string]::IsNullOrWhiteSpace($_.Condition)
            )
        })
        if ($locks.Count -gt 0 -or $history.Count -gt 0 -or $extraAccess.Count -gt 0) {
            throw 'Initial resource group is not disposable: locks, deployment history or additional RG access grants must be preserved.'
        }
    }
    # Its reuse phase otherwise tries an existing RG's region before the first preference.
    if ($group -and $group.Location -ne $regions[0]) {
        $teardown = Remove-MhhResourceGroup -ResourceGroupName $ResourceGroupName
        if (-not $teardown.ManifestCaptured -or $teardown.Errors.Count -gt 0 -or $teardown.SoftDeletedResidual.Count -gt 0) {
            throw "Empty initial scope cleanup was incomplete: $($teardown.Errors -join '; '); residuals: $($teardown.SoftDeletedResidual -join ', ')."
        }
    }
    $coreDeployment = Invoke-MhhDeploymentWithRegionFallback `
        -PreferredLocations $regions `
        -ResourceGroupName $ResourceGroupName `
        -RgOwnerEntraObjectIds $AllowedEntraUserIds `
        -TemplateFile $template `
        -TemplateParameterObject $parameters `
        -DeploymentNamePrefix 'bootcamp-core'
    if (-not $coreDeployment.Success) {
        throw 'Foundry core deployment did not succeed.'
    }
} else {
    if ($group) {
        if ($group.Location -notin $regions) {
            throw "Participant resource group '$ResourceGroupName' is in '$($group.Location)', which is not among the supplied regions ($($regions -join ', ')). It was not moved or deleted; supply its region or have an organizer resolve the allocation."
        }
    } else {
        # Standard first run: create in the first platform preference only. No fallback or deletion.
        $group = New-AzResourceGroup -Name $ResourceGroupName -Location $regions[0]
    }
    $ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
    $groupScope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
    $existingOwners = @(Get-AzRoleAssignment -Scope $groupScope | Where-Object {
        $_.Scope -eq $groupScope -and ($_.RoleDefinitionId -split '/')[-1] -eq $ownerRoleId -and
        [string]::IsNullOrWhiteSpace($_.Condition)
    } | ForEach-Object { $_.ObjectId })
    # Mirrors the MicroHack helper's participant RG Owner grant; existing grants are never removed.
    foreach ($participantId in ($AllowedEntraUserIds | Select-Object -Unique)) {
        if ($participantId -notin $existingOwners) {
            $null = New-AzRoleAssignment -ObjectId $participantId -RoleDefinitionId $ownerRoleId -Scope $groupScope
        }
    }
    $parameters.location = $group.Location
    $deployment = New-AzResourceGroupDeployment `
        -Name 'bootcamp-core' `
        -ResourceGroupName $ResourceGroupName `
        -TemplateFile $template `
        -TemplateParameterObject $parameters `
        -Mode Incremental
    if ($deployment.ProvisioningState -ne 'Succeeded') {
        throw 'Foundry core deployment did not succeed.'
    }
    $outputs = @{}
    foreach ($key in $deployment.Outputs.Keys) {
        $outputs[$key] = $deployment.Outputs[$key].Value
    }
    $coreDeployment = @{ LocationUsed = $group.Location; Outputs = $outputs }
}

$requiredOutputs = @(
    'Lab1ProjectEndpoint', 'Lab2ProjectEndpoint', 'Lab3ProjectEndpoint', 'Lab3ProjectResourceId',
    'Lab6ProjectEndpoint', 'Lab6ProjectResourceId', 'ChatDeploymentName', 'EmbeddingDeploymentName',
    'SearchEndpoint', 'StorageAccountName', 'StorageBaselineContainerName',
    'StorageArticlesContainerName', 'StorageEvalsContainerName', 'McpServerUrl', 'McpConnectionName',
    'JudgeDeploymentName'
)
if ($enableLab5) {
    $requiredOutputs += @('Lab5ProjectEndpoint', 'Lab5ProjectResourceId', 'Lab5FunctionAppName',
        'Lab5FunctionAppResourceId', 'Lab5CallsMcpEndpoint', 'Lab5KnowledgeMcpEndpoint',
        'FoundryAccountName', 'StorageAccountResourceId', 'Lab5CopilotChatDeploymentName')
}
if ($enableLab4) {
    $requiredOutputs += @('Lab4DevProjectEndpoint', 'Lab4DevProjectResourceId', 'Lab4ProdProjectEndpoint',
        'Lab4ProdProjectResourceId', 'FoundryAccountName')
}
foreach ($key in $requiredOutputs) {
    if (-not $coreDeployment.Outputs.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($coreDeployment.Outputs[$key])) {
        throw "Foundry core deployment is missing required output '$key'. No credentials were published."
    }
}
if ([string]::IsNullOrWhiteSpace($coreDeployment.LocationUsed)) {
    throw 'Foundry core deployment is missing required output Region. No credentials were published.'
}
if ($DeploymentType -eq 'resourcegroup') {
    $subscriptionScope = "/subscriptions/$SubscriptionId"
    $readerRoleId = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
    $participantReaderAssignments = @(Get-AzRoleAssignment -Scope $subscriptionScope | Where-Object {
        $_.Scope -eq $subscriptionScope -and $_.ObjectId -in $AllowedEntraUserIds -and
        ($_.RoleDefinitionId -split '/')[-1] -eq $readerRoleId
    })
    foreach ($assignment in $participantReaderAssignments) {
        $null = Remove-AzRoleAssignment -ObjectId $assignment.ObjectId `
            -RoleDefinitionId $readerRoleId -Scope $subscriptionScope
    }
}

$baselineIndexName = & (Join-Path $PSScriptRoot 'provision-baseline.ps1') `
    -StorageAccountName $coreDeployment.Outputs.StorageAccountName `
    -ContainerName $coreDeployment.Outputs.StorageBaselineContainerName `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName `
    -SearchEndpoint $coreDeployment.Outputs.SearchEndpoint
if ([string]::IsNullOrWhiteSpace($baselineIndexName)) {
    throw 'Baseline indexing did not return an index name. No credentials were published.'
}

& (Join-Path $PSScriptRoot 'provision-articles.ps1') `
    -StorageAccountName $coreDeployment.Outputs.StorageAccountName `
    -ContainerName $coreDeployment.Outputs.StorageArticlesContainerName

$evals = & (Join-Path $PSScriptRoot 'provision-evals.ps1') `
    -ProjectEndpoint $coreDeployment.Outputs.Lab3ProjectEndpoint `
    -ProjectResourceId $coreDeployment.Outputs.Lab3ProjectResourceId `
    -ChatDeploymentName $coreDeployment.Outputs.ChatDeploymentName `
    -StorageAccountName $coreDeployment.Outputs.StorageAccountName `
    -ContainerName $coreDeployment.Outputs.StorageEvalsContainerName
if ($evals -isnot [hashtable]) { throw 'Evaluation provisioning did not return its prepared assets. No credentials were published.' }
foreach ($key in @('EvalsDatasetName', 'EvalsDatasetVersion', 'EvalsVectorStoreId', 'EvalsToolboxName',
    'EvalsToolboxVersion', 'EvalsAgentName', 'EvalsAgentVersion')) {
    if (-not $evals.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($evals[$key])) {
        throw "Evaluation provisioning is missing '$key'. No credentials were published."
    }
}

$lab4Values = @{}
if ($enableLab4) {
    $lab4Outputs = $coreDeployment.Outputs.Clone()
    $lab4Outputs.Region = $coreDeployment.LocationUsed
    $lab4Values = & (Join-Path $PSScriptRoot 'lab4\provision-lab4.ps1') `
        -Outputs $lab4Outputs -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
    if ($lab4Values -isnot [hashtable]) { throw 'Lab4 provisioning returned no verified outputs. No credentials were published.' }
    foreach ($key in @('Lab4DevProjectEndpoint', 'Lab4DevProjectResourceId', 'Lab4DevAgentName', 'Lab4DevBaselineVersion',
        'Lab4ProdProjectEndpoint', 'Lab4ProdProjectResourceId', 'Lab4ProdAgentName', 'Lab4ProdBaselineVersion')) {
        if (-not $lab4Values.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($lab4Values[$key])) {
            throw "Lab4 provisioning is missing '$key'. No credentials were published."
        }
    }
}

$lab5Values = @{}
if ($enableLab5) {
    $lab5Outputs = $coreDeployment.Outputs.Clone()
    $lab5Outputs.Region = $coreDeployment.LocationUsed
    $lab5Values = & (Join-Path $PSScriptRoot 'lab5\provision-lab5.ps1') `
        -Outputs $lab5Outputs -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
    if ($lab5Values -isnot [hashtable]) { throw 'Lab5 provisioning returned no verified outputs. No credentials were published.' }
    foreach ($key in @('Lab5SupportAgentName', 'Lab5SupportAgentVersion', 'Lab5CopilotAgentName',
        'Lab5CopilotAgentVersion', 'Lab5CopilotChatDeploymentName',
        'Lab5HostedAgentName', 'Lab5HostedAgentVersion', 'Lab5HostedToolboxMcpEndpoint',
        'Lab5ToolboxName', 'Lab5ToolboxVersion',
        'Lab5ToolboxMcpEndpoint', 'Lab5KbIndexName', 'Lab5PolicyIndexName',
        'Lab5FunctionAppName', 'Lab5KnowledgeMcpEndpoint', 'Lab5CallsMcpEndpoint',
        'Lab5SupportEvaluationId', 'Lab5SupportEvaluationRuleId',
        'Lab5CopilotEvaluationStatus', 'Lab5EvaluationJudgeDeploymentName',
        'Lab5EvaluationDatasetName', 'Lab5EvaluationDatasetVersion')) {
        if (-not $lab5Values.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($lab5Values[$key])) {
            throw "Lab5 provisioning is missing '$key'. No credentials were published."
        }
    }
}

$credentialValues = [ordered]@{
    ResourceGroupName = $ResourceGroupName
    Region = $coreDeployment.LocationUsed
    Lab1ProjectEndpoint = $coreDeployment.Outputs.Lab1ProjectEndpoint
    Lab2ProjectEndpoint = $coreDeployment.Outputs.Lab2ProjectEndpoint
    Lab3ProjectEndpoint = $coreDeployment.Outputs.Lab3ProjectEndpoint
    Lab6ProjectEndpoint = $coreDeployment.Outputs.Lab6ProjectEndpoint
    ChatDeploymentName = $coreDeployment.Outputs.ChatDeploymentName
    JudgeDeploymentName = $coreDeployment.Outputs.JudgeDeploymentName
    EmbeddingDeploymentName = $coreDeployment.Outputs.EmbeddingDeploymentName
    McpServerUrl = $coreDeployment.Outputs.McpServerUrl
    McpConnectionName = $coreDeployment.Outputs.McpConnectionName
    SearchEndpoint = $coreDeployment.Outputs.SearchEndpoint
    StorageAccountName = $coreDeployment.Outputs.StorageAccountName
    StorageBaselineContainerName = $coreDeployment.Outputs.StorageBaselineContainerName
    BaselineIndexName = $baselineIndexName
}
foreach ($key in $evals.Keys) { $credentialValues[$key] = $evals[$key] }
foreach ($key in ($lab4Values.Keys | Sort-Object)) { $credentialValues[$key] = $lab4Values[$key] }
foreach ($key in $lab5Values.Keys) { $credentialValues[$key] = $lab5Values[$key] }
foreach ($name in $credentialValues.Keys) {
    @{ HackboxCredential = @{ name = $name; value = $credentialValues[$name] } }
}

# Optional event-level AI platform (ai-platform\README.md), connected to the lab6 project only. It publishes no credentials, and its failure never fails
# this lab, which is already complete at this point.
$aiPlatformHook = Join-Path $PSScriptRoot 'ai-platform\connect-ai-platform.ps1'
if (Test-Path -LiteralPath $aiPlatformHook -PathType Leaf) {
    try {
        $null = & $aiPlatformHook -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName `
            -ProjectResourceId $coreDeployment.Outputs.Lab6ProjectResourceId
    } catch {
        Write-Warning "The optional AI platform was not connected: $($_.Exception.Message)"
    }
}
