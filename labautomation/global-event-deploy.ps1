# MicroHack global event hook: runs once per event, before the participants' deploy-lab.ps1, in the event's lowest-GUID
# subscription with every participant's object ID. It deploys the optional AI platform (ai-platform\README.md).
# A failing global hook stops the whole event, so this wrapper never throws: on failure it publishes
# AiPlatformStatus = Unavailable and the bootcamp's own labs run exactly as without it.
# The param block is MicroHack's exact contract; the Console skips the hook when the signature differs.
param(
    [Parameter(Mandatory=$true)] [string]$SubscriptionId,
    [Parameter(Mandatory=$true)] [string[]]$PreferredLocation = @(),
    [Parameter(Mandatory=$false)] [string[]]$AllowedEntraUserIds = @()
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Write-AiPlatformCredential([string]$Name, [string]$Value, [string]$Note) {
    @{ HackboxCredential = @{ name = $Name; value = $Value; note = $Note } }
}

if ($env:BOOTCAMP_SKIP_AI_PLATFORM -ceq 'true') {
    Write-AiPlatformCredential 'AiPlatformStatus' 'Disabled' 'The organizers switched the optional AI platform off.'
    return
}

try {
    $regions = @($PreferredLocation | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } |
        Where-Object { $_ } | Select-Object -Unique)
    if ($regions.Count -eq 0) { throw 'PreferredLocation must contain at least one platform-supplied region.' }
    $values = & (Join-Path $PSScriptRoot 'ai-platform\deploy-ai-platform.ps1') `
        -SubscriptionId $SubscriptionId -Regions $regions -ViewerObjectIds $AllowedEntraUserIds
    if ($values -isnot [Collections.IDictionary]) { throw 'The AI platform deployment returned no values.' }
} catch {
    Write-Warning "The optional AI platform is unavailable: $($_.Exception.Message) The bootcamp labs are unaffected."
    Write-AiPlatformCredential 'AiPlatformStatus' 'Unavailable' "$($_.Exception.Message)"
    return
}

$notes = @{
    AiPlatformSubscriptionId = 'Subscription of the AI platform, usually not yours. Add it to the Azure portal subscription filter.'
    AiPlatformResourceGroup = 'The platform team''s resources. Read-only for you.'
    AiPlatformRegion = 'Region of the AI platform.'
    AiPlatformFoundryName = 'The platform team''s central Foundry. Browse its models and connections read-only.'
    AiPlatformFoundryProjectEndpoint = 'The platform project, with the gateway''s models and tools as connections.'
    AiPlatformGatewayName = 'The Azure AI Gateway. Select it at https://ai.gateway.azure.com to see its models, tools and monitoring.'
    AiPlatformGatewayUrl = 'Runtime URL of the gateway. Your bootcamp project calls it with its managed identity; no key.'
    AiPlatformModelsEndpoint = 'OpenAI v1 endpoint of the gateway''s model aliases.'
    AiPlatformModelsConnection = 'Connection in your bootcamp project. Use a gateway model as <connection>/<alias>, for example ai-platform-models/platform-chat.'
    AiPlatformLearnMcpEndpoint = 'Microsoft Learn MCP, registered centrally in the AI Gateway. In your bootcamp project add it to an agent as MCP tool with connection ai-platform-learn; it exposes learn_microsoft_docs_search and learn_microsoft_docs_fetch.'
}
Write-AiPlatformCredential 'AiPlatformStatus' 'Ready' 'The AI platform is ready.'
foreach ($name in $values.Keys) {
    Write-AiPlatformCredential $name "$($values[$name])" $notes[$name]
}
