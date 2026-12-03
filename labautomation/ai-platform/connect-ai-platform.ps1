# Participant side of the optional AI platform, called at the end of ..\deploy-lab.ps1. It finds this event's
# platform and connects the participant's primary Foundry project to the gateway's models and tools:
#   1. connections in the participant's own project (ai-platform-connections.bicep);
#   2. runtime roles for the project's managed identity on the gateway, in the platform's resource group, usually in
#      another subscription (ai-platform-participant-access.bicep).
# Without a platform it does nothing. Transient Azure errors are retried and the credential is refreshed, because this
# runs last in a long lab job. While the platform is being deployed, it waits up to -WaitMinutes. Whenever the project
# ends up unconnected, it says so in a warning. Callers treat any error as a warning; the bootcamp labs never depend on it.
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupName,

    [Parameter(Mandatory = $true)]
    [string]$ProjectResourceId,

    # How long to wait for a platform deployment that is still running. 0 checks once.
    [ValidateRange(0, 240)]
    [int]$WaitMinutes = 30
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($env:BOOTCAMP_SKIP_AI_PLATFORM -ceq 'true') {
    Write-Information -MessageData '[ai-platform] BOOTCAMP_SKIP_AI_PLATFORM is true; not connecting the AI platform.' -InformationAction Continue
    return
}
# Outside the MicroHack platform there is no event, so there is no platform to find.
if (-not (Get-Command Get-MhhGroupName -ErrorAction SilentlyContinue)) { return }

. (Join-Path $PSScriptRoot 'ai-platform-names.ps1')

function Write-AiPlatformProgress([string]$Message) {
    Write-Information -MessageData "[ai-platform] $Message" -InformationAction Continue
}

function Write-AiPlatformSkipped([string]$Reason) {
    Write-Warning "[ai-platform] The AI platform was not connected to project '$projectName': $Reason Once the platform is ready, rerun this participant's lab deployment to connect it."
}

# The lab job may have outlived the credential it started with (AADSTS700024). Update-MhhToken does nothing until the
# token rotates; a failed refresh is only reported, because the next call shows whether the old credential still works.
function Update-AiPlatformToken {
    if (-not (Get-Command Update-MhhToken -ErrorAction SilentlyContinue)) { return }
    try { $null = Update-MhhToken } catch { Write-Warning "[ai-platform] The Azure credential could not be refreshed: $($_.Exception.Message)" }
}

# Retries failed requests, expired credentials, throttling and server errors; returns the response for 200 or an
# accepted status.
function Invoke-AiPlatformRest([string]$Method, [string]$Path, [string]$Payload, [int[]]$AcceptStatus = @()) {
    $request = @{ Method = $Method; Path = $Path }
    if ($Payload) { $request.Payload = $Payload }
    $maxAttempts = 5
    for ($attempt = 1; ; $attempt++) {
        try {
            $response = Invoke-AzRestMethod @request
            $status = [int]$response.StatusCode
            $failure = "HTTP $status. $($response.Content)"
        } catch {
            $status = 0
            $failure = $_.Exception.Message
        }
        if ($status -eq 200 -or $status -in $AcceptStatus) { return $response }
        $retryable = $status -in @(0, 401, 408, 429) -or $status -ge 500
        if (-not $retryable -or $attempt -ge $maxAttempts) { throw "$Method $Path failed after $attempt attempt(s): $failure" }
        Write-AiPlatformProgress "$Method $Path attempt $attempt of $maxAttempts failed ($failure); retrying in $(15 * $attempt) seconds."
        Start-Sleep -Seconds (15 * $attempt)
        Update-AiPlatformToken
    }
}

function Get-AiPlatformJson([string]$Path) {
    (Invoke-AiPlatformRest -Method GET -Path $Path).Content | ConvertFrom-Json -AsHashtable
}

# A platform is usable once its deployment has succeeded. A rerun marks it 'deploying' before it replaces that
# deployment, and a rerun that fails before then leaves the mark behind, so the earlier deployment is still used. A
# rerun that finds participants able to write to the platform's subscription marks it 'rejected', which is never used.
function Get-AiPlatformStatus([string]$PlatformSubscriptionId) {
    $scope = "/subscriptions/$PlatformSubscriptionId/resourceGroups/$($script:AiPlatformResourceGroupName)"
    # The tag is re-read from Resource Manager, because Resource Graph can lag behind it.
    $groupResponse = Invoke-AiPlatformRest -Method GET -Path "$($scope)?api-version=2021-04-01" -AcceptStatus 404
    $state = $null
    if ([int]$groupResponse.StatusCode -eq 200) {
        $group = $groupResponse.Content | ConvertFrom-Json -AsHashtable
        if ($group['tags']) { $state = $group.tags[$script:AiPlatformStateTag] }
    }
    $deployment = $null
    $provisioningState = $null
    if ($state) {
        $deploymentResponse = Invoke-AiPlatformRest -Method GET -AcceptStatus 404 `
            -Path "$scope/providers/Microsoft.Resources/deployments/$($script:AiPlatformDeploymentName)?api-version=2021-04-01"
        if ([int]$deploymentResponse.StatusCode -eq 200) {
            $deployment = $deploymentResponse.Content | ConvertFrom-Json -AsHashtable
            if ($deployment['properties']) { $provisioningState = $deployment.properties['provisioningState'] }
        }
    }
    [pscustomobject]@{
        SubscriptionId = $PlatformSubscriptionId
        Scope = $scope
        State = $state
        Deployment = $deployment
        Usable = $provisioningState -eq 'Succeeded' -and $state -in @('ready', 'deploying')
        Running = $state -ne 'rejected' -and [bool]$provisioningState -and $provisioningState -notin @('Succeeded', 'Failed', 'Canceled')
        Summary = "subscription $PlatformSubscriptionId is '$(if ($state) { $state } else { 'untagged' })', deployment '$($script:AiPlatformDeploymentName)' is '$(if ($provisioningState) { $provisioningState } else { 'missing' })'"
    }
}

# Retries a deployment that fails, for example on a conflicting operation or an expired credential.
function New-AiPlatformDeployment([string]$Name, [string]$TemplateFile, [hashtable]$Parameters) {
    $maxAttempts = 3
    for ($attempt = 1; ; $attempt++) {
        Write-AiPlatformProgress "Deploying '$Name' ($TemplateFile) to resource group $ResourceGroupName, attempt $attempt of $maxAttempts..."
        $started = [DateTime]::UtcNow
        try {
            $result = New-AzResourceGroupDeployment -Name $Name -ResourceGroupName $ResourceGroupName `
                -TemplateFile (Join-Path $PSScriptRoot $TemplateFile) -Mode Incremental -TemplateParameterObject $Parameters
            if ($result -and $result.ProvisioningState -eq 'Succeeded') {
                $correlation = $result.PSObject.Properties['CorrelationId']
                Write-AiPlatformProgress "Deployment '$Name' succeeded in $([int]([DateTime]::UtcNow - $started).TotalSeconds) seconds$(if ($correlation -and $correlation.Value) { " (correlation ID $($correlation.Value))" })."
                return $result
            }
            $failure = "it ended as $(if ($result) { $result.ProvisioningState } else { 'nothing' })"
        } catch {
            $failure = $_.Exception.Message
        }
        if ($attempt -ge $maxAttempts) { throw "Deployment '$Name' failed: $failure" }
        Write-AiPlatformProgress "Deployment '$Name' failed ($failure); retrying."
        Start-Sleep -Seconds (30 * $attempt)
        Update-AiPlatformToken
    }
}

if ($ProjectResourceId -notmatch '^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$') {
    throw "'$ProjectResourceId' is not a Foundry project resource ID."
}
$accountName = $Matches[1]
$projectName = $Matches[2]
$eventName = Get-AiPlatformEventName
Write-AiPlatformProgress "Connecting project '$projectName' (account '$accountName', resource group $ResourceGroupName, subscription $SubscriptionId) for event '$eventName'; waiting up to $WaitMinutes minutes for the platform."
Update-AiPlatformToken

# Resource Graph sees only subscriptions this identity can read, so a missing platform can also mean missing access.
$query = @"
resourcecontainers
| where type =~ 'microsoft.resources/subscriptions/resourcegroups'
| where name =~ '$($script:AiPlatformResourceGroupName)'
| where tostring(tags['$($script:AiPlatformEventTag)']) == '$($eventName -replace "'", "''")'
| project subscriptionId
| order by subscriptionId asc
"@
$search = Invoke-AiPlatformRest -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' `
    -Payload (@{ query = $query; options = @{ resultFormat = 'objectArray' } } | ConvertTo-Json -Depth 4)
$found = @(($search.Content | ConvertFrom-Json -AsHashtable)['data'] | Where-Object { $_ -and $_['subscriptionId'] } |
    ForEach-Object { $_['subscriptionId'] } | Select-Object -Unique)
if ($found.Count -eq 0) {
    Write-AiPlatformSkipped "no AI platform for event '$eventName' is visible to this provisioner."
    return
}
Write-AiPlatformProgress "Found the AI platform resource group '$($script:AiPlatformResourceGroupName)' for event '$eventName' in subscription(s): $($found -join ', ')."

$maxChecks = [Math]::Max(1, [int][Math]::Ceiling($WaitMinutes * 2))
for ($check = 1; ; $check++) {
    $statuses = @($found | ForEach-Object { Get-AiPlatformStatus $_ })
    $platform = $statuses | Where-Object Usable | Select-Object -First 1
    if ($platform) { break }
    $summary = ($statuses | ForEach-Object Summary) -join '; '
    if (-not ($statuses | Where-Object Running)) {
        if ($statuses | Where-Object State -eq 'rejected') {
            Write-AiPlatformSkipped "the event hook rejected it because participants can write to its subscription ($summary)."
        } else {
            Write-AiPlatformSkipped "it has no successful deployment ($summary)."
        }
        return
    }
    if ($check -ge $maxChecks) {
        Write-AiPlatformSkipped "it was still deploying after $WaitMinutes minutes ($summary)."
        return
    }
    if ($check -eq 1) {
        Write-AiPlatformProgress "Waiting up to $WaitMinutes minutes for the AI platform to finish deploying ($summary)..."
    } elseif ($check % 10 -eq 0) {
        Write-AiPlatformProgress "Still waiting for the AI platform after $([int]($check / 2)) minutes ($summary)..."
    }
    Start-Sleep -Seconds 30
    Update-AiPlatformToken
}
if ($platform.State -ne 'ready') {
    Write-AiPlatformProgress "The AI platform in subscription $($platform.SubscriptionId) is marked '$($platform.State)', but its last deployment succeeded; connecting to it."
} else {
    Write-AiPlatformProgress "Using the AI platform in subscription $($platform.SubscriptionId) ($($platform.Summary))."
}

$outputs = @{}
foreach ($key in @($platform.Deployment.properties['outputs'].Keys)) { $outputs[$key] = $platform.Deployment.properties.outputs[$key].value }
foreach ($key in @('gatewayName', 'gatewayId', 'gatewayUrl', 'gatewayLocation')) {
    if (-not $outputs.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($outputs[$key])) {
        throw "The AI platform deployment has no output '$key'."
    }
}
$project = Get-AiPlatformJson "$($ProjectResourceId)?api-version=2025-06-01"
$principalId = if ($project['identity']) { $project.identity['principalId'] } else { $null }
if ([string]::IsNullOrWhiteSpace($principalId)) { throw "Project '$projectName' has no managed identity." }
Write-AiPlatformProgress "Project '$projectName' has managed identity $principalId."

Write-AiPlatformProgress "Connecting project '$projectName' to AI Gateway $($outputs.gatewayName) at $($outputs.gatewayUrl) ($($outputs.gatewayLocation))..."
$null = New-AiPlatformDeployment -Name 'ai-platform-connections' -TemplateFile 'ai-platform-connections.bicep' -Parameters @{
    accountName = $accountName
    projectName = $projectName
    gatewayName = $outputs.gatewayName
    gatewayId = $outputs.gatewayId
    gatewayUrl = $outputs.gatewayUrl
    gatewayLocation = $outputs.gatewayLocation
}
Write-AiPlatformProgress "Project '$projectName' has its AI platform connections. Granting its managed identity gateway access in subscription $($platform.SubscriptionId)..."

# This succeeds only if the provisioner may write role assignments in the platform subscription. Without it, the
# connections exist but the gateway rejects the project's identity.
try {
    $null = New-AiPlatformDeployment -Name 'ai-platform-access' -TemplateFile 'ai-platform-participant-access.bicep' -Parameters @{
        platformSubscriptionId = $platform.SubscriptionId
        platformResourceGroupName = $script:AiPlatformResourceGroupName
        gatewayName = $outputs.gatewayName
        principalId = $principalId
    }
    Write-AiPlatformProgress "Project '$projectName' may call the gateway's models and tools with its managed identity."
} catch {
    Write-Warning "AI platform evidence: the project identity could not be granted gateway access in subscription $($platform.SubscriptionId) ($($_.Exception.Message)). Gateway models and tools are unavailable to this project. Rerun this participant's lab deployment to retry."
}
