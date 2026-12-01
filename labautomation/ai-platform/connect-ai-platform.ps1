# Participant side of the optional AI platform, called at the end of ..\deploy-lab.ps1. It finds this event's ready
# platform and connects the participant's primary Foundry project to the gateway's models and tools:
#   1. connections in the participant's own project (ai-platform-connections.bicep);
#   2. runtime roles for the project's managed identity on the gateway, in the platform's resource group, usually in
#      another subscription (ai-platform-participant-access.bicep).
# Without a platform it does nothing. Callers treat any error as a warning; the bootcamp labs never depend on it.
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupName,

    [Parameter(Mandatory = $true)]
    [string]$ProjectResourceId
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($env:BOOTCAMP_SKIP_AI_PLATFORM -ceq 'true') { return }
# Outside the MicroHack platform there is no event, so there is no platform to find.
if (-not (Get-Command Get-MhhGroupName -ErrorAction SilentlyContinue)) { return }

. (Join-Path $PSScriptRoot 'ai-platform-names.ps1')

function Write-AiPlatformProgress([string]$Message) {
    Write-Information -MessageData "[ai-platform] $Message" -InformationAction Continue
}

function Get-AiPlatformJson([string]$Path) {
    $response = Invoke-AzRestMethod -Method GET -Path $Path
    if ([int]$response.StatusCode -ne 200) { throw "GET $Path returned HTTP $($response.StatusCode). $($response.Content)" }
    $response.Content | ConvertFrom-Json -AsHashtable
}

if ($ProjectResourceId -notmatch '^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$') {
    throw "'$ProjectResourceId' is not a Foundry project resource ID."
}
$accountName = $Matches[1]
$projectName = $Matches[2]
$eventName = Get-AiPlatformEventName

# Resource Graph sees only subscriptions this identity can read, so a missing platform can also mean missing access.
$query = @"
resourcecontainers
| where type =~ 'microsoft.resources/subscriptions/resourcegroups'
| where name =~ '$($script:AiPlatformResourceGroupName)'
| where tostring(tags['$($script:AiPlatformEventTag)']) == '$($eventName -replace "'", "''")'
| project subscriptionId
| order by subscriptionId asc
"@
$search = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' `
    -Payload (@{ query = $query; options = @{ resultFormat = 'objectArray' } } | ConvertTo-Json -Depth 4)
if ([int]$search.StatusCode -ne 200) { throw "Resource Graph returned HTTP $($search.StatusCode). $($search.Content)" }
$found = @(($search.Content | ConvertFrom-Json -AsHashtable)['data'] | Where-Object { $_ -and $_['subscriptionId'] })
if ($found.Count -eq 0) {
    Write-AiPlatformProgress "No AI platform for event '$eventName' is visible to this provisioner; the project is not connected."
    return
}
$platformSubscriptionId = $found[0]['subscriptionId']
$platformScope = "/subscriptions/$platformSubscriptionId/resourceGroups/$($script:AiPlatformResourceGroupName)"

# The tag is re-read from Resource Manager, because Resource Graph can lag behind it.
$group = Get-AiPlatformJson "$($platformScope)?api-version=2021-04-01"
$state = if ($group['tags']) { $group.tags[$script:AiPlatformStateTag] } else { $null }
if ($state -ne 'ready') {
    Write-AiPlatformProgress "The AI platform in subscription $platformSubscriptionId is '$state', not ready; the project is not connected."
    return
}
$deployment = Get-AiPlatformJson "$platformScope/providers/Microsoft.Resources/deployments/$($script:AiPlatformDeploymentName)?api-version=2021-04-01"
$outputs = @{}
foreach ($key in @($deployment.properties['outputs'].Keys)) { $outputs[$key] = $deployment.properties.outputs[$key].value }
foreach ($key in @('gatewayName', 'gatewayId', 'gatewayUrl', 'gatewayLocation')) {
    if (-not $outputs.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($outputs[$key])) {
        throw "The AI platform deployment has no output '$key'."
    }
}
$project = Get-AiPlatformJson "$($ProjectResourceId)?api-version=2025-06-01"
$principalId = if ($project['identity']) { $project.identity['principalId'] } else { $null }
if ([string]::IsNullOrWhiteSpace($principalId)) { throw "Project '$projectName' has no managed identity." }

Write-AiPlatformProgress "Connecting project '$projectName' to AI Gateway $($outputs.gatewayName)..."
$connections = New-AzResourceGroupDeployment -Name 'ai-platform-connections' -ResourceGroupName $ResourceGroupName `
    -TemplateFile (Join-Path $PSScriptRoot 'ai-platform-connections.bicep') -Mode Incremental -TemplateParameterObject @{
        accountName = $accountName
        projectName = $projectName
        gatewayName = $outputs.gatewayName
        gatewayId = $outputs.gatewayId
        gatewayUrl = $outputs.gatewayUrl
        gatewayLocation = $outputs.gatewayLocation
        includeUserTokenTools = $true
    }
if ($connections.ProvisioningState -ne 'Succeeded') { throw 'The AI platform connections were not created.' }

# Prototype A of the cross-subscription decision: this succeeds only if the provisioner may write role assignments
# in the platform subscription. Without it, the connections exist but the gateway rejects the project's identity;
# the '-user' tool connections (prototype B) still work, because the platform granted participants the tools.
try {
    $access = New-AzResourceGroupDeployment -Name 'ai-platform-access' -ResourceGroupName $ResourceGroupName `
        -TemplateFile (Join-Path $PSScriptRoot 'ai-platform-participant-access.bicep') -Mode Incremental -TemplateParameterObject @{
            platformSubscriptionId = $platformSubscriptionId
            platformResourceGroupName = $script:AiPlatformResourceGroupName
            gatewayName = $outputs.gatewayName
            principalId = $principalId
        }
    if ($access.ProvisioningState -ne 'Succeeded') { throw "the deployment ended as $($access.ProvisioningState)" }
    Write-AiPlatformProgress "Project '$projectName' may call the gateway's models and tools with its managed identity."
} catch {
    Write-Warning "AI platform evidence: the project identity could not be granted gateway access in subscription $platformSubscriptionId ($($_.Exception.Message)). Gateway models are unavailable to this project; the user-token tool connections remain."
}
