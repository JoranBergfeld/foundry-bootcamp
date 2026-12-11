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
    try {
        & (Join-Path $snapshot 'deploy-lab.ps1') @PSBoundParameters
    } finally {
        $env:BOOTCAMP_CONTENT_SNAPSHOT = $null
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
    Initialize-BootcampAzd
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
$existingFunctionAppTags = @{}
foreach ($resource in $resources) {
    if ($resource.ResourceType -eq 'Microsoft.Web/sites') {
        $existingFunctionAppTags[$resource.Name] = $(if ($null -ne $resource.Tags) { $resource.Tags } else { @{} })
    }
    if ($resource.ResourceType -eq 'Microsoft.Search/searchServices') {
        if ([string]::IsNullOrWhiteSpace($resource.Name)) {
            throw 'Search service inventory contains a resource without a name.'
        }
        $path = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Search/searchServices/$($resource.Name)?api-version=2026-11-01"
        $search = (Invoke-AzRestMethod -Method GET -Path $path).Content |
            ConvertFrom-Json -AsHashtable -ErrorAction Stop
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
$template = Join-Path $PSScriptRoot 'foundry-core.bicep'
$parameters = @{
    participantObjectIds = $AllowedEntraUserIds
    provisionerObjectId = $provisionerId.ToString()
    existingStorageAccountTags = $existingStorageAccountTags
    existingSearchServiceSkus = $existingSearchServiceSkus
    enableLab5 = $enableLab5
    enableLab4 = $enableLab4
    existingFunctionAppTags = $existingFunctionAppTags
}
# Reuse a replacement Search service created under another name (see labautomation/README.md, AI Search).
if ($existingSearchServiceSkus.Count -eq 1) {
    $parameters.searchServiceName = @($existingSearchServiceSkus.Keys)[0]
} elseif ($existingSearchServiceSkus.Count -gt 1) {
    throw "Resource group '$ResourceGroupName' holds more than one Search service; keep exactly one before provisioning."
}

# Resume (#106): each finished step is recorded as a resource-free deployment 'bootcamp-step-<step>' holding a
# fingerprint of the step's own files and inputs, plus the values it publishes. A rerun skips a step whose record
# matches, so a lab that failed in lab5 doesn't redo core, indexing and lab3. If core runs, every later step runs too.
# BOOTCAMP_FORCE_STEPS ('all' or e.g. 'lab3,lab5') reruns steps regardless of their record.
$stepFiles = @{
    core = @('foundry-core.bicep', 'lab-config.json', 'mcp-time', 'lab5\pii-filter-names.json')
    baseline = @('provision-baseline.ps1', 'provision-articles.ps1', 'provisioning-http.ps1',
        'dataset\synthetic-it-support-tickets-v1.zip', 'dataset\it-support-articles.zip')
    lab3 = @('provision-evals.ps1', 'provisioning-http.ps1', 'dataset\support-evals-v2.zip')
    lab4 = @('lab4', 'provisioning-http.ps1', 'azd-bootstrap.ps1')
    lab5 = @('lab5', 'provisioning-http.ps1', 'azd-bootstrap.ps1', 'dataset\lab5-assets-v1.zip')
}
$forcedSteps = @("$env:BOOTCAMP_FORCE_STEPS" -split ',' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$resumable = [bool]$group -and $resources.Count -gt 0
$coreRan = $false
$stepFingerprints = @{}
$skippedSteps = @{}
function Get-ResourceIdOf($Resource) {
    if ($Resource -is [Collections.IDictionary]) { return $Resource['ResourceId'] }
    if ($Resource -and $Resource.PSObject.Properties['ResourceId']) { return $Resource.ResourceId }
}
function ConvertTo-PlainHashtable($Value) {
    $copy = @{}
    foreach ($key in $Value.Keys) { $copy[$key] = $Value[$key] }
    $copy
}
function Get-LabStepFingerprint([string]$Step, [hashtable]$Inputs) {
    $root = $PSScriptRoot.TrimEnd('\', '/')
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('bootcamp-step-v1')
    foreach ($path in $stepFiles[$Step]) {
        foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $root $path) -Recurse -File -Force | Sort-Object FullName)) {
            $lines.Add("$($file.FullName.Substring($root.Length).Replace('\', '/'))|$((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash)")
        }
    }
    foreach ($key in ($Inputs.Keys | Sort-Object -CaseSensitive)) { $lines.Add("$key=$(@($Inputs[$key]) -join ',')") }
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($lines -join "`n"))
    [Convert]::ToHexString($hash)
}
# Returns the record of a completed step when it may be skipped; $null when the step must run.
function Get-LabStepResume([string]$Step, [hashtable]$Inputs) {
    $stepFingerprints[$Step] = Get-LabStepFingerprint $Step $Inputs
    if (-not $resumable -or $coreRan -or 'all' -in $forcedSteps -or $Step -in $forcedSteps) { return $null }
    try {
        $deployment = @(Get-AzResourceGroupDeployment -ResourceGroupName $ResourceGroupName -Name "bootcamp-step-$Step" -ErrorAction Stop |
            Where-Object { $_ -and $_.DeploymentName -eq "bootcamp-step-$Step" -and $_.ProvisioningState -eq 'Succeeded' }) |
            Select-Object -First 1
        if (-not $deployment -or -not $deployment.Outputs -or -not $deployment.Outputs.ContainsKey('record')) { return $null }
        $record = [string]$deployment.Outputs['record'].Value | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    } catch {
        return $null
    }
    if ($record -isnot [Collections.IDictionary] -or $record['step'] -cne $Step -or
        $record['fingerprint'] -cne $stepFingerprints[$Step] -or $record['values'] -isnot [Collections.IDictionary]) {
        return $null
    }
    $record
}
$recordTemplate = @{
    '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
    contentVersion = '1.0.0.0'
    parameters = @{ record = @{ type = 'string' } }
    resources = @()
    outputs = @{ record = @{ type = 'string'; value = "[parameters('record')]" } }
}
# Best effort, like the step tags: a lab whose record can't be written still completes; a rerun just redoes the step.
function Save-LabStepRecord([string]$Step, [hashtable]$Values, [hashtable]$Extra = @{}) {
    if ($skippedSteps.ContainsKey($Step)) { return }
    $record = @{ step = $Step; fingerprint = $stepFingerprints[$Step]; at = [DateTime]::UtcNow.ToString('o'); values = $Values }
    foreach ($key in $Extra.Keys) { $record[$key] = $Extra[$key] }
    try {
        $body = @{ properties = @{
            mode = 'Incremental'
            template = $recordTemplate
            parameters = @{ record = @{ value = ($record | ConvertTo-Json -Depth 10 -Compress) } }
        } } | ConvertTo-Json -Depth 20 -Compress
        # Fire and forget: ARM runs the empty template on its own, so the hook neither polls nor holds a connection.
        $response = Invoke-AzRestMethod -Method PUT -Payload $body `
            -Path "/subscriptions/$SubscriptionId/resourcegroups/$ResourceGroupName/providers/Microsoft.Resources/deployments/bootcamp-step-$Step`?api-version=2024-03-01"
        if ($response.StatusCode -ge 300) { throw "HTTP $($response.StatusCode): $($response.Content)" }
    } catch {
        Write-Warning "Could not record lab step '$Step' for resume: $($_.Exception.Message)"
    }
}
$coreInputs = @{
    participantObjectIds = @($AllowedEntraUserIds | Sort-Object -Unique)
    provisionerObjectId = $provisionerId.ToString()
    enableLab4 = $enableLab4
    enableLab5 = $enableLab5
}
$stepFingerprints['core'] = Get-LabStepFingerprint 'core' $coreInputs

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
    $coreRan = $true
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
    $coreRecord = Get-LabStepResume 'core' $coreInputs
    if ($coreRecord) {
        # Skip only when every resource core left behind still exists and the region is unchanged.
        $present = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($resource in $resources) { if ($id = Get-ResourceIdOf $resource) { $null = $present.Add($id) } }
        $recordedIds = @($coreRecord['resourceIds'] | Where-Object { $_ })
        if ($recordedIds.Count -eq 0 -or @($recordedIds | Where-Object { -not $present.Contains($_) }).Count -gt 0 -or
            $coreRecord['location'] -cne $group.Location -or $coreRecord['values'] -isnot [Collections.IDictionary]) {
            $coreRecord = $null
        }
    }
    if ($coreRecord) {
        Write-Host "Resume: step 'core' already completed at $($coreRecord['at']); its deployment was skipped."
        $skippedSteps['core'] = $true
        $coreDeployment = @{ LocationUsed = $group.Location; Outputs = ConvertTo-PlainHashtable $coreRecord['values'] }
    } else {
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
        $coreRan = $true
    }
}

# Record each finished step on the lab resource group as soon as it finishes, so a lab that stops partway shows
# where in one Resource Graph query (#106). Best effort: a tagging failure never fails the lab.
$completedSteps = [Collections.Generic.List[string]]::new()
function Add-LabStep([string]$Step) {
    $completedSteps.Add($Step)
    try {
        $null = Update-AzTag -ResourceId "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName" -Operation Merge `
            -Tag @{ 'lab-steps' = ($completedSteps -join ','); 'lab-steps-at' = [DateTime]::UtcNow.ToString('o') }
    } catch {
        Write-Warning "Could not record lab step '$Step': $($_.Exception.Message)"
    }
}
Add-LabStep 'core'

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
if ($coreRan) {
    # Core is skippable on a rerun only while every resource it left behind still exists.
    $coreResourceIds = @(try {
        Get-AzResource -ResourceGroupName $ResourceGroupName | ForEach-Object { Get-ResourceIdOf $_ } | Where-Object { $_ }
    } catch {
        Write-Warning "Could not list core resources for resume: $($_.Exception.Message)"
    })
    if ($coreResourceIds.Count -gt 0) {
        Save-LabStepRecord 'core' $coreDeployment.Outputs @{ location = $coreDeployment.LocationUsed; resourceIds = $coreResourceIds }
    }
}
$dataStepInputs = @{ Region = $coreDeployment.LocationUsed }
foreach ($key in $coreDeployment.Outputs.Keys) { $dataStepInputs["output.$key"] = $coreDeployment.Outputs[$key] }
function Resume-LabStep([string]$Step, [hashtable]$Extra = @{}) {
    $inputs = $dataStepInputs.Clone()
    foreach ($key in $Extra.Keys) { $inputs[$key] = $Extra[$key] }
    $record = Get-LabStepResume $Step $inputs
    if (-not $record) { return $null }
    Write-Host "Resume: step '$Step' already completed at $($record['at']); skipped."
    $skippedSteps[$Step] = $true
    ConvertTo-PlainHashtable $record['values']
}

$baselineValues = Resume-LabStep 'baseline'
if ($null -eq $baselineValues) {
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
    $baselineValues = @{ BaselineIndexName = $baselineIndexName }
}
$baselineIndexName = $baselineValues['BaselineIndexName']
if ([string]::IsNullOrWhiteSpace($baselineIndexName)) {
    throw 'Baseline indexing did not return an index name. No credentials were published.'
}
Save-LabStepRecord 'baseline' $baselineValues
Add-LabStep 'baseline'

$evals = Resume-LabStep 'lab3'
if ($null -eq $evals) {
    $evals = & (Join-Path $PSScriptRoot 'provision-evals.ps1') `
        -ProjectEndpoint $coreDeployment.Outputs.Lab3ProjectEndpoint `
        -ProjectResourceId $coreDeployment.Outputs.Lab3ProjectResourceId `
        -ChatDeploymentName $coreDeployment.Outputs.ChatDeploymentName `
        -StorageAccountName $coreDeployment.Outputs.StorageAccountName `
        -ContainerName $coreDeployment.Outputs.StorageEvalsContainerName
}
if ($evals -isnot [hashtable]) { throw 'Evaluation provisioning did not return its prepared assets. No credentials were published.' }
foreach ($key in @('EvalsDatasetName', 'EvalsDatasetVersion', 'EvalsVectorStoreId', 'EvalsToolboxName',
    'EvalsToolboxVersion', 'EvalsAgentName', 'EvalsAgentVersion')) {
    if (-not $evals.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($evals[$key])) {
        throw "Evaluation provisioning is missing '$key'. No credentials were published."
    }
}
Save-LabStepRecord 'lab3' $evals
Add-LabStep 'lab3'

$lab4Values = @{}
if ($enableLab4) {
    $lab4Values = Resume-LabStep 'lab4'
    if ($null -eq $lab4Values) {
        $lab4Outputs = $coreDeployment.Outputs.Clone()
        $lab4Outputs.Region = $coreDeployment.LocationUsed
        $lab4Values = & (Join-Path $PSScriptRoot 'lab4\provision-lab4.ps1') `
            -Outputs $lab4Outputs -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
    }
    if ($lab4Values -isnot [hashtable]) { throw 'Lab4 provisioning returned no verified outputs. No credentials were published.' }
    foreach ($key in @('Lab4DevProjectEndpoint', 'Lab4DevProjectResourceId', 'Lab4DevAgentName', 'Lab4DevBaselineVersion',
        'Lab4ProdProjectEndpoint', 'Lab4ProdProjectResourceId', 'Lab4ProdAgentName', 'Lab4ProdBaselineVersion')) {
        if (-not $lab4Values.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($lab4Values[$key])) {
            throw "Lab4 provisioning is missing '$key'. No credentials were published."
        }
    }
    Save-LabStepRecord 'lab4' $lab4Values
    Add-LabStep 'lab4'
}

$lab5Values = @{}
if ($enableLab5) {
    $lab5Values = Resume-LabStep 'lab5' @{ verifyLab5 = $env:BOOTCAMP_VERIFY_LAB5 -ceq 'true' }
    if ($null -eq $lab5Values) {
        $lab5Outputs = $coreDeployment.Outputs.Clone()
        $lab5Outputs.Region = $coreDeployment.LocationUsed
        $lab5Values = & (Join-Path $PSScriptRoot 'lab5\provision-lab5.ps1') `
            -Outputs $lab5Outputs -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
    }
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
    Save-LabStepRecord 'lab5' $lab5Values
    Add-LabStep 'lab5'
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
Add-LabStep 'credentials'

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
