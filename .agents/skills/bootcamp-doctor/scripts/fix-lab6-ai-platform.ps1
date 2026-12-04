# Bootcamp doctor, Lab 6: finds and fixes what the MicroHack platform didn't deploy for the event's AI platform.
#   1. Platform    rg-ai-platform: central Foundry and its catalog models, AI Gateway, telemetry (deploy-ai-platform.ps1, as a background job).
#   2. Viewers     each participant's read-only roles on the platform (ai-platform-viewers.bicep, batches of 100).
#   3. Labs        each lab6 project's gateway connections (ai-platform-connections.bicep) and its managed identity's
#                  gateway roles (ai-platform-participant-access.bicep), submitted in parallel.
# Without -Fix it only reports. Every fix is an incremental, idempotent deployment of the repository's own templates,
# so rerunning is safe and only fills gaps.
param(
    [switch]$Fix,

    # Defaults to the 'ai-platform-event' tag of the existing rg-ai-platform.
    [string]$EventName,

    # Defaults to the subscription that holds rg-ai-platform.
    [string]$PlatformSubscriptionId,

    # Candidate regions for a new platform: Azure AI Gateway (preview) runs in eastus2 and swedencentral.
    [string[]]$Regions = @('swedencentral', 'eastus2'),

    # Limit lab fixes to these participant resource groups, for example rg-labuser-0075.
    [string[]]$ResourceGroup,

    [ValidateRange(1, 64)]
    [int]$ThrottleLimit = 24,

    [ValidateRange(10, 240)]
    [int]$PlatformTimeoutMinutes = 120,

    [string]$ReportPath = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-lab6-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss')).json")
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path
$platformDir = Join-Path $repo 'labautomation\ai-platform'
$catalog = Get-Content -LiteralPath (Join-Path $platformDir 'ai-platform-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
$connectionNames = @($catalog.connections.models) + @($catalog.toolServers | ForEach-Object { "$($catalog.connections.toolPrefix)$($_.name)" })
$expectedProjectRoles = @($catalog.aliases).Count + @($catalog.toolServers).Count
$expectedViewerRoles = 4
$platformGroup = 'rg-ai-platform'
$roleIds = @{
    owner = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
    reader = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
    logAnalyticsReader = '73c42c96-874c-492b-b04d-ab87d138a893'
    aiGatewayDeveloper = 'e71899cc-9858-44a9-a0e3-7b95f671540f'
    modelsUser = 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea'
    toolsUser = 'dce03f8d-857f-4e40-a90d-67770fa6ecd2'
}

function Write-Step([string]$Message) { Write-Host "[doctor] $Message" -ForegroundColor Cyan }

$script:Token = $null
$script:TokenAt = [DateTime]::MinValue
function Get-ArmToken {
    if (([DateTime]::UtcNow - $script:TokenAt).TotalMinutes -ge 10) {
        $script:Token = (az account get-access-token --resource https://management.azure.com/ -o json | ConvertFrom-Json).accessToken
        if (-not $script:Token) { throw 'az CLI returned no token. Run az login.' }
        $script:TokenAt = [DateTime]::UtcNow
    }
    $script:Token
}

# Plain HTTPS against Resource Manager: no Az context, safe in parallel runspaces. Retries throttling and server errors.
function Invoke-Arm {
    param([string]$Method = 'GET', [string]$Path, [string]$Body, [string]$Token)
    $request = @{
        Method = $Method
        Uri = $(if ($Path -like 'https://*') { $Path } else { "https://management.azure.com$Path" })
        Headers = @{ Authorization = "Bearer $Token" }
        ContentType = 'application/json'
        SkipHttpErrorCheck = $true
    }
    if ($Body) { $request.Body = $Body }
    for ($attempt = 1; ; $attempt++) {
        try {
            $response = Invoke-WebRequest @request
            $status = [int]$response.StatusCode
            $content = "$($response.Content)"
        } catch {
            $status = 0
            $content = $_.Exception.Message
        }
        if (($status -in @(0, 408, 429) -or $status -ge 500) -and $attempt -lt 6) {
            Start-Sleep -Seconds (5 * $attempt)
            continue
        }
        $json = $null
        if ($content.TrimStart().StartsWith('{')) { try { $json = $content | ConvertFrom-Json -AsHashtable } catch { } }
        return [pscustomobject]@{ Status = $status; Json = $json; Content = $content }
    }
}
$invokeArmText = ${function:Invoke-Arm}.ToString()

function Invoke-Graph([string]$Query) {
    $rows = [Collections.Generic.List[object]]::new()
    $skipToken = $null
    do {
        $options = @{ resultFormat = 'objectArray'; '$top' = 1000 }
        if ($skipToken) { $options['$skipToken'] = $skipToken }
        $response = Invoke-Arm -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' `
            -Body (@{ query = $Query; options = $options } | ConvertTo-Json -Depth 5) -Token (Get-ArmToken)
        if ($response.Status -ne 200) { throw "Resource Graph query failed: HTTP $($response.Status) $($response.Content)" }
        foreach ($row in @($response.Json['data'])) { if ($null -ne $row) { $rows.Add([pscustomobject]$row) } }
        $skipToken = $response.Json['$skipToken']
    } while ($skipToken)
    $rows.ToArray()
}

# Runs one ARM request per item in parallel; $Items need Key, Method, Path and optionally Body.
function Invoke-ArmParallel([object[]]$Items) {
    if (-not $Items -or $Items.Count -eq 0) { return @() }
    $token = Get-ArmToken
    @($Items | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
        ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
        $response = Invoke-Arm -Method $_.Method -Path $_.Path -Body $_.Body -Token $using:token
        [pscustomobject]@{ Key = $_.Key; Path = $_.Path; Status = $response.Status; Json = $response.Json; Content = $response.Content }
    })
}

function Get-DeploymentBody([string]$TemplateJson, [hashtable]$Parameters) {
    $values = @{}
    foreach ($key in $Parameters.Keys) { $values[$key] = @{ value = $Parameters[$key] } }
    '{"properties":{"mode":"Incremental","template":' + $TemplateJson + ',"parameters":' + ($values | ConvertTo-Json -Depth 10 -Compress) + '}}'
}

function Get-CompiledTemplate([string]$Name) {
    $json = az bicep build --file (Join-Path $platformDir "$Name.bicep") --stdout --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "Bicep compilation of $Name failed." }
    ($json -join "`n")
}

function Get-PlatformDeployment([string]$SubscriptionId) {
    $response = Invoke-Arm -Path "/subscriptions/$SubscriptionId/resourceGroups/$platformGroup/providers/Microsoft.Resources/deployments/ai-platform?api-version=2021-04-01" -Token (Get-ArmToken)
    if ($response.Status -eq 200) { $response.Json } else { $null }
}

# ---------------------------------------------------------------------------------------------------------------
Write-Step 'Discovering Foundry labs, participants and the AI platform...'
$allLabs = @(Invoke-Graph @"
resources
| where type =~ 'microsoft.cognitiveservices/accounts/projects' and name startswith 'foundry-bootcamp-' and name endswith '/lab6'
| where resourceGroup startswith 'rg-labuser'
| project id, subscriptionId, resourceGroup = tolower(resourceGroup), account = tostring(split(name, '/')[0]),
    projectPrincipalId = tostring(identity.principalId)
"@)
$owners = @(Invoke-Graph @"
authorizationresources
| where type =~ 'microsoft.authorization/roleassignments'
| extend scope = tolower(tostring(properties.scope))
| where tostring(properties.principalType) == 'User' and tostring(split(properties.roleDefinitionId, '/')[-1]) == '$($roleIds.owner)'
| where scope matches regex '^/subscriptions/[^/]+/resourcegroups/rg-labuser[^/]*$'
| project key = strcat(subscriptionId, '/', tostring(split(scope, '/')[4])), principalId = tostring(properties.principalId)
"@)
$ownerByLab = @{}
foreach ($owner in $owners) { $ownerByLab[$owner.key] = @(@($ownerByLab[$owner.key]) + $owner.principalId | Where-Object { $_ }) }
foreach ($lab in $allLabs) { $lab | Add-Member -NotePropertyName participants -NotePropertyValue @($ownerByLab["$($lab.subscriptionId)/$($lab.resourceGroup)"] | Where-Object { $_ }) }
$allViewers = @($allLabs | ForEach-Object { $_.participants } | Where-Object { $_ } | Sort-Object -Unique)
$labs = @(if ($ResourceGroup) { $allLabs | Where-Object { $_.resourceGroup -in @($ResourceGroup | ForEach-Object { $_.ToLowerInvariant() }) } } else { $allLabs })
Write-Step "Foundry labs: $($allLabs.Count) ($($labs.Count) in scope); participants: $($allViewers.Count); labs without a participant: $(@($allLabs | Where-Object { $_.participants.Count -eq 0 }).Count)."
if ($labs.Count -eq 0) { throw 'No Foundry bootcamp lab6 projects in scope.' }

$groups = @(Invoke-Graph @"
resourcecontainers
| where type =~ 'microsoft.resources/subscriptions/resourcegroups' and name =~ '$platformGroup'
| project subscriptionId, event = tostring(tags['ai-platform-event']), state = tostring(tags['ai-platform-state'])
"@)
$group = $null
if ($PlatformSubscriptionId) { $group = $groups | Where-Object subscriptionId -eq $PlatformSubscriptionId | Select-Object -First 1 }
elseif ($EventName) { $group = $groups | Where-Object event -eq $EventName | Select-Object -First 1 }
elseif ($groups.Count -eq 1) { $group = $groups[0] }
elseif ($groups.Count -gt 1) { throw "Several $platformGroup groups exist ($(($groups | ForEach-Object { "$($_.subscriptionId)=$($_.event)" }) -join ', ')); pass -PlatformSubscriptionId." }
if (-not $PlatformSubscriptionId) { $PlatformSubscriptionId = if ($group) { $group.subscriptionId } else { $null } }
if (-not $EventName -and $group) { $EventName = $group.event }
if (-not $PlatformSubscriptionId -or -not $EventName) {
    throw "No $platformGroup found: the event hook never ran. Pass -PlatformSubscriptionId (a subscription participants can't write to) and -EventName (the MicroHack event/group name)."
}
$platformScope = "/subscriptions/$PlatformSubscriptionId/resourceGroups/$platformGroup"
function Get-PlatformResources {
    $response = Invoke-Arm -Path "$platformScope/resources?api-version=2021-04-01" -Token (Get-ArmToken)
    @(if ($response.Status -eq 200) { $response.Json['value'] | Where-Object { $_ } })
}
$platformResources = @(Get-PlatformResources)
$suffix = @($platformResources | ForEach-Object { if ($_['name'] -match '^aigw-platform-([a-z0-9]{8})$') { $Matches[1] } }) | Select-Object -First 1
$deployment = Get-PlatformDeployment $PlatformSubscriptionId
$deploymentState = if ($deployment) { $deployment.properties.provisioningState } else { 'missing' }
$platformUsable = $deploymentState -eq 'Succeeded'
Write-Step "Platform: subscription $PlatformSubscriptionId, event '$EventName', tag '$(if ($group) { $group.state } else { 'none' })', deployment 'ai-platform' $deploymentState, $($platformResources.Count) resources."

# Central models: every catalog deployment on the platform Foundry, with its model and version, Succeeded, at least the minimum capacity.
function Get-PlatformModelGap {
    $account = @($platformResources | Where-Object { $_['type'] -eq 'Microsoft.CognitiveServices/accounts' }) | Select-Object -First 1
    if (-not $account) { return 'central Foundry account missing' }
    $response = Invoke-Arm -Path "$($account['id'])/deployments?api-version=2025-06-01" -Token (Get-ArmToken)
    $deployed = @(if ($response.Status -eq 200) { $response.Json['value'] | Where-Object { $_ } })
    foreach ($model in $catalog.models) {
        $d = $deployed | Where-Object { $_['name'] -eq $model.deployment } | Select-Object -First 1
        if (-not $d) { "$($model.deployment) missing"; continue }
        $actual = "$($d.properties.model.name) $($d.properties.model.version) $($d.sku.name) $($d.sku.capacity) $($d.properties.provisioningState)"
        Write-Step "Central model $($model.deployment): $actual."
        if ($d.properties.model.name -ne $model.model -or $d.properties.model.version -ne $model.version -or $d.sku.name -ne 'GlobalStandard' -or
            [int]$d.sku.capacity -lt [int]$model.minimumCapacity -or $d.properties.provisioningState -ne 'Succeeded') {
            "$($model.deployment) is $actual; expected $($model.model) $($model.version) GlobalStandard, capacity >= $($model.minimumCapacity), Succeeded"
        }
    }
}
if ($platformUsable) {
    $modelGaps = @(Get-PlatformModelGap)
    foreach ($gap in $modelGaps) { Write-Warning "Central model: $gap" }
    if ($modelGaps.Count -gt 0) {
        # Redeploying the platform is incremental and keeps the name suffix and the existing capacity.
        $platformUsable = $false
        Write-Step 'Central models differ from the catalog; -Fix redeploys the platform.'
    }
}

function Get-PlatformOutputs($Deployment) {
    $outputs = @{}
    foreach ($key in @($Deployment.properties['outputs'].Keys)) { $outputs[$key] = $Deployment.properties.outputs[$key].value }
    $outputs
}

# Per-lab state: lab6 connections (ARM), project identity roles and participant viewer roles (Resource Graph).
function Get-LabState([hashtable]$Outputs) {
    $state = @{}
    foreach ($lab in $labs) {
        $state[$lab.id] = [ordered]@{
            ResourceGroup = $lab.resourceGroup; SubscriptionId = $lab.subscriptionId; Account = $lab.account
            Participants = $lab.participants; ProjectPrincipalId = $lab.projectPrincipalId
            MissingConnections = $connectionNames; ProjectRoles = 0; ViewerRolesMissing = @($lab.participants)
        }
    }
    $checks = foreach ($lab in $labs) {
        foreach ($name in $connectionNames) {
            [pscustomobject]@{ Key = "$($lab.id)|$name"; Method = 'GET'; Path = "$($lab.id)/connections/$($name)?api-version=2025-06-01" }
        }
    }
    $present = @(Invoke-ArmParallel @($checks) | Where-Object Status -eq 200 | ForEach-Object Key)
    foreach ($lab in $labs) {
        $state[$lab.id].MissingConnections = @($connectionNames | Where-Object { "$($lab.id)|$_" -notin $present })
    }
    if (-not $Outputs) { return $state }

    $gatewayId = $Outputs.gatewayId.ToLowerInvariant()
    $projectRoles = @{}
    Invoke-Graph @"
authorizationresources
| where type =~ 'microsoft.authorization/roleassignments'
| extend scope = tolower(tostring(properties.scope)), role = tostring(split(properties.roleDefinitionId, '/')[-1])
| where scope startswith '$gatewayId' and role in ('$($roleIds.modelsUser)', '$($roleIds.toolsUser)')
| summarize n = dcount(strcat(scope, role)) by principalId = tostring(properties.principalId)
"@ | ForEach-Object { $projectRoles[$_.principalId] = [int]$_.n }
    $viewerRoles = @{}
    Invoke-Graph @"
authorizationresources
| where type =~ 'microsoft.authorization/roleassignments'
| extend scope = tolower(tostring(properties.scope)), role = tostring(split(properties.roleDefinitionId, '/')[-1])
| where (scope == '$($platformScope.ToLowerInvariant())' or scope startswith '$($platformScope.ToLowerInvariant())/') and tostring(properties.principalType) == 'User'
| where role in ('$($roleIds.reader)', '$($roleIds.aiGatewayDeveloper)', '$($roleIds.logAnalyticsReader)', '$($script:ViewerRoleGuid)')
| summarize n = dcount(strcat(scope, role)) by principalId = tostring(properties.principalId)
"@ | ForEach-Object { $viewerRoles[$_.principalId] = [int]$_.n }
    foreach ($lab in $labs) {
        $entry = $state[$lab.id]
        $entry.ProjectRoles = [int]$projectRoles["$($lab.projectPrincipalId)"]
        $entry.ViewerRolesMissing = @($lab.participants | Where-Object { [int]$viewerRoles[$_] -lt $expectedViewerRoles })
    }
    $state
}

function Write-LabSummary($State, [string]$Title) {
    $rows = @($State.Values)
    $connections = @($rows | Where-Object { $_.MissingConnections.Count -gt 0 }).Count
    $roles = @($rows | Where-Object { $_.ProjectRoles -lt $expectedProjectRoles }).Count
    $viewers = @($rows | Where-Object { $_.ViewerRolesMissing.Count -gt 0 }).Count
    $healthy = @($rows | Where-Object { $_.MissingConnections.Count -eq 0 -and $_.ProjectRoles -ge $expectedProjectRoles -and $_.ViewerRolesMissing.Count -eq 0 }).Count
    Write-Step "$($Title): $healthy/$($rows.Count) labs healthy; missing connections: $connections; missing project gateway roles: $roles; participants missing platform viewer roles: $viewers."
}

$script:ViewerRoleGuid = '00000000-0000-0000-0000-000000000000'
$viewerRoleName = "AI Platform Foundry Viewer ($PlatformSubscriptionId)"
function Update-ViewerRole {
    $filter = [uri]::EscapeDataString("roleName eq '$viewerRoleName'")
    $response = Invoke-Arm -Path "/subscriptions/$PlatformSubscriptionId/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01&`$filter=$filter" -Token (Get-ArmToken)
    $role = @(if ($response.Json) { $response.Json['value'] }) | Where-Object { $_ } | Select-Object -First 1
    if ($role) { $script:ViewerRoleGuid = $role['name']; return $role['id'] }
    $null
}
$viewerRoleId = Update-ViewerRole

$outputs = if ($platformUsable) { Get-PlatformOutputs $deployment } else { $null }
$state = Get-LabState $outputs
Write-LabSummary $state 'Before'

if (-not $Fix) {
    $state.Values | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ReportPath
    Write-Step "Report-only run (no -Fix). Report: $ReportPath"
    if (-not $platformUsable) { Write-Step "The platform itself must be deployed first; -Fix does that ($($allViewers.Count) viewers, regions $($Regions -join ', '))." }
    return
}

# --- 1. Platform -----------------------------------------------------------------------------------------------
$platformJob = $null
if (-not $platformUsable) {
    $started = [DateTime]::UtcNow
    Write-Step "Deploying the AI platform in the background (typically 15-40 minutes)$(if ($suffix) { ", reusing suffix $suffix" })..."
    $platformJob = Start-Job -Name 'bootcamp-doctor-ai-platform' -ScriptBlock { param($Script, $Arguments) & $Script @Arguments } -ArgumentList @(
        (Join-Path $PSScriptRoot 'invoke-ai-platform-deploy.ps1'),
        @{ SubscriptionId = $PlatformSubscriptionId; EventName = $EventName; Regions = $Regions; ViewerObjectIds = $allViewers; NameSuffix = "$suffix" })
    $deadline = $started.AddMinutes($PlatformTimeoutMinutes)
    while ($true) {
        Start-Sleep -Seconds 30
        $platformJob | Receive-Job 6>&1 3>&1 2>&1 | ForEach-Object { Write-Host "  [platform] $_" }
        $deployment = Get-PlatformDeployment $PlatformSubscriptionId
        $fresh = $deployment -and ([DateTimeOffset]$deployment.properties.timestamp).UtcDateTime -ge $started
        $deploymentState = if ($fresh) { $deployment.properties.provisioningState } else { 'NotStarted' }
        if ($deploymentState -eq 'Succeeded') { break }
        if ($deploymentState -in @('Failed', 'Canceled')) { throw "Platform deployment ended as $deploymentState. $($deployment.properties.error | ConvertTo-Json -Depth 8 -Compress)" }
        if ($platformJob.State -in @('Failed', 'Completed', 'Stopped')) { throw "The platform job ended ($($platformJob.State)) before deployment 'ai-platform' succeeded; see the [platform] lines above." }
        if ([DateTime]::UtcNow -ge $deadline) { throw "The platform was not ready within $PlatformTimeoutMinutes minutes. Rerun the doctor to continue." }
        Write-Step "Platform deployment: $deploymentState ($([int]([DateTime]::UtcNow - $started).TotalMinutes) min)."
    }
    Write-Step 'Platform deployment succeeded; fixing labs while the job finishes telemetry.'
    $outputs = Get-PlatformOutputs $deployment
    $viewerRoleId = Update-ViewerRole
    $platformResources = @(Get-PlatformResources)
    $state = Get-LabState $outputs
}

# --- 2. Viewers and 3. labs, submitted together ----------------------------------------------------------------
$submissions = [Collections.Generic.List[object]]::new()
$rows = @($state.Values)
$labsNeedingConnections = @($rows | Where-Object { $_.MissingConnections.Count -gt 0 })
$labsNeedingRoles = @($rows | Where-Object { $_.ProjectRoles -lt $expectedProjectRoles -and $_.ProjectPrincipalId })
$viewersMissing = @($rows | ForEach-Object { $_.ViewerRolesMissing } | Where-Object { $_ } | Sort-Object -Unique)

if ($labsNeedingConnections.Count -gt 0) {
    $template = Get-CompiledTemplate 'ai-platform-connections'
    foreach ($lab in $labsNeedingConnections) {
        $submissions.Add([pscustomobject]@{
            Key = "$($lab.ResourceGroup) connections"; Method = 'PUT'
            Path = "/subscriptions/$($lab.SubscriptionId)/resourceGroups/$($lab.ResourceGroup)/providers/Microsoft.Resources/deployments/ai-platform-connections?api-version=2021-04-01"
            Body = Get-DeploymentBody $template @{
                accountName = $lab.Account; projectName = 'lab6'; gatewayName = $outputs.gatewayName; gatewayId = $outputs.gatewayId
                gatewayUrl = $outputs.gatewayUrl; gatewayLocation = $outputs.gatewayLocation
            }
        })
    }
}
if ($labsNeedingRoles.Count -gt 0) {
    $template = Get-CompiledTemplate 'ai-platform-participant-access'
    foreach ($lab in $labsNeedingRoles) {
        $submissions.Add([pscustomobject]@{
            Key = "$($lab.ResourceGroup) access"; Method = 'PUT'
            Path = "/subscriptions/$($lab.SubscriptionId)/resourceGroups/$($lab.ResourceGroup)/providers/Microsoft.Resources/deployments/ai-platform-access?api-version=2021-04-01"
            Body = Get-DeploymentBody $template @{
                platformSubscriptionId = $PlatformSubscriptionId; platformResourceGroupName = $platformGroup
                gatewayName = $outputs.gatewayName; principalId = $lab.ProjectPrincipalId
            }
        })
    }
}
if ($viewersMissing.Count -gt 0) {
    $logs = @($platformResources | Where-Object { $_['type'] -eq 'Microsoft.OperationalInsights/workspaces' }) | Select-Object -First 1
    if (-not $viewerRoleId -or -not $logs) {
        Write-Warning "Cannot fix viewer roles: the viewer role or Log Analytics workspace is missing from $platformGroup."
    } else {
        $template = Get-CompiledTemplate 'ai-platform-viewers'
        $batchStamp = [DateTime]::UtcNow.ToString('MMddHHmmss')
        for ($i = 0; $i -lt $viewersMissing.Count; $i += 100) {
            $batch = @($viewersMissing[$i..([Math]::Min($i + 99, $viewersMissing.Count - 1))])
            $submissions.Add([pscustomobject]@{
                Key = "viewers batch $($i / 100) ($($batch.Count))"; Method = 'PUT'
                Path = "$platformScope/providers/Microsoft.Resources/deployments/ai-platform-viewers-doctor-$batchStamp-$($i / 100)?api-version=2021-04-01"
                Body = Get-DeploymentBody $template @{
                    foundryAccountName = $outputs.foundryAccountName; gatewayName = $outputs.gatewayName
                    logAnalyticsName = $logs['name']
                    foundryViewerRoleId = $viewerRoleId
                    viewers = @($batch | ForEach-Object { @{ principalId = $_; principalType = 'User' } })
                }
            })
        }
    }
}
foreach ($lab in @($rows | Where-Object { -not $_.ProjectPrincipalId })) { Write-Warning "$($lab.ResourceGroup): lab6 has no managed identity; rerun that participant's lab deployment." }

if ($submissions.Count -gt 0) {
    Write-Step "Submitting $($submissions.Count) deployments ($($labsNeedingConnections.Count) connection, $($labsNeedingRoles.Count) access, $([Math]::Ceiling($viewersMissing.Count / 100)) viewer batch) with $ThrottleLimit in parallel..."
    $accepted = @(Invoke-ArmParallel $submissions.ToArray())
    # A retried PUT whose first attempt ARM already accepted returns 409 DeploymentActive; poll it like an accepted one.
    $isAccepted = { $_.Status -in @(200, 201) -or ($_.Status -eq 409 -and $_.Content -match '"DeploymentActive"') }
    $rejected = @($accepted | Where-Object { -not (& $isAccepted) })
    foreach ($r in $rejected) { Write-Warning "$($r.Key): HTTP $($r.Status) $($r.Content)" }
    $pending = @($accepted | Where-Object $isAccepted | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Method = 'GET'; Path = $_.Path } })
    $failed = [Collections.Generic.List[string]]::new()
    $deadline = [DateTime]::UtcNow.AddMinutes(30)
    while ($pending.Count -gt 0 -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Seconds 20
        $polled = @(Invoke-ArmParallel $pending)
        $done = @($polled | Where-Object { $_.Json -and $_.Json.properties.provisioningState -in @('Succeeded', 'Failed', 'Canceled') })
        foreach ($d in $done | Where-Object { $_.Json.properties.provisioningState -ne 'Succeeded' }) {
            $failed.Add("$($d.Key): $($d.Json.properties.provisioningState) $($d.Json.properties.error | ConvertTo-Json -Depth 8 -Compress)")
        }
        $pending = @($pending | Where-Object { $_.Key -notin @($done.Key) })
        Write-Step "Deployments: $($accepted.Count - $rejected.Count - $pending.Count) finished, $($pending.Count) running, $($failed.Count) failed."
    }
    foreach ($f in $failed) { Write-Warning $f }
    if ($pending.Count -gt 0) { Write-Warning "$($pending.Count) deployments still running after 30 minutes; rerun the doctor to check them." }
} else {
    Write-Step 'Nothing to fix for the labs.'
}

# --- Verify ----------------------------------------------------------------------------------------------------
Write-Step 'Verifying (Resource Graph can lag role assignments by a few minutes)...'
$state = Get-LabState $outputs
Write-LabSummary $state 'After'
if ($platformJob) { foreach ($gap in @(Get-PlatformModelGap)) { Write-Warning "Central model after redeploy: $gap" } }
$state.Values | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ReportPath
Write-Step "Report: $ReportPath"

# Track what the doctor repaired: tag DoctorFixed=<fix>, appended to earlier fixes (for example 'lab5,lab6').
$fixedScopes = [Collections.Generic.List[string]]::new()
$fixedLabs = @($labsNeedingConnections + $labsNeedingRoles + @($rows | Where-Object { $_.ViewerRolesMissing.Count -gt 0 }))
foreach ($group in @($fixedLabs | ForEach-Object { "$($_.SubscriptionId)|$($_.ResourceGroup)" } | Sort-Object -Unique)) {
    $sub, $name = $group -split '\|'
    $after = $state.Values | Where-Object { $_.ResourceGroup -eq $name } | Select-Object -First 1
    if ($after -and $after.MissingConnections.Count -eq 0 -and $after.ProjectRoles -ge $expectedProjectRoles -and $after.ViewerRolesMissing.Count -eq 0) {
        $fixedScopes.Add("/subscriptions/$sub/resourceGroups/$name")
    }
}
if ($platformJob -or $viewersMissing.Count -gt 0) { $fixedScopes.Add($platformScope) }
if ($fixedScopes.Count -gt 0) {
    $tagPath = '/providers/Microsoft.Resources/tags/default?api-version=2021-04-01'
    $current = @(Invoke-ArmParallel @($fixedScopes | ForEach-Object { [pscustomobject]@{ Key = $_; Method = 'GET'; Path = "$_$tagPath" } }))
    $patches = foreach ($c in $current) {
        $tags = if ($c.Json -and $c.Json.properties -and $c.Json.properties.PSObject.Properties['tags']) { $c.Json.properties.tags } else { $null }
        $existing = if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { "$($tags.DoctorFixed)" } else { '' }
        $value = (@($existing -split ',' | Where-Object { $_ }) + 'lab6' | Sort-Object -Unique) -join ','
        [pscustomobject]@{ Key = $c.Key; Method = 'PATCH'; Path = "$($c.Key)$tagPath"
            Body = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 4 -Compress }
    }
    $tagged = @(Invoke-ArmParallel @($patches))
    foreach ($t in $tagged | Where-Object { $_.Status -ne 200 }) { Write-Warning "$($t.Key): DoctorFixed tag failed, HTTP $($t.Status) $($t.Content)" }
    Write-Step "Tagged $(@($tagged | Where-Object Status -eq 200).Count) resource groups DoctorFixed=lab6."
}

if ($platformJob) {
    Write-Step 'Waiting for the platform job to finish telemetry and tag the platform ready...'
    $values = $null
    try {
        $platformJob | Wait-Job | Out-Null
        $values = $platformJob | Receive-Job 6>&1 3>&1 2>&1 | ForEach-Object {
            if ($_ -is [Collections.IDictionary]) { $_ } else { Write-Host "  [platform] $_"; $null }
        } | Where-Object { $_ } | Select-Object -Last 1
    } finally {
        $platformJob | Remove-Job -Force
    }
    if ($values) {
        Write-Step 'Platform values to share with participants (MicroHack would have published these as credentials):'
        $values.GetEnumerator() | ForEach-Object { Write-Host "  $($_.Key) = $($_.Value)" }
    }
}
