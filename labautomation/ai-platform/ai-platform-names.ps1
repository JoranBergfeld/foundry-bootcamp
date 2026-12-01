# Naming and discovery shared by the event hook (deploy-ai-platform.ps1) and the participant hook
# (connect-ai-platform.ps1). Both are separate processes, so they agree on names and tags through this file only.

$script:AiPlatformResourceGroupName = 'rg-ai-platform'
$script:AiPlatformDeploymentName = 'ai-platform'
$script:AiPlatformEventTag = 'ai-platform-event'
$script:AiPlatformStateTag = 'ai-platform-state'

function Get-AiPlatformEventName {
    $names = Get-MhhGroupName
    if (-not $names -or [string]::IsNullOrWhiteSpace($names.GroupName)) {
        throw 'The MicroHack event name is unavailable, so the AI platform cannot be tagged or found.'
    }
    $names.GroupName
}

# Names are stable per platform subscription and event, so reruns update the same resources.
function Get-AiPlatformNames([string]$SubscriptionId, [string]$EventName) {
    $suffix = (Get-MhhStableHash -Value @($SubscriptionId.ToLowerInvariant(), $EventName) -Length 12).Substring(0, 8)
    @{
        ResourceGroupName = $script:AiPlatformResourceGroupName
        FoundryAccountName = "foundry-ai-platform-$suffix"
        GatewayName = "aigw-platform-$suffix"
        LogAnalyticsName = "log-ai-platform-$suffix"
        AppInsightsName = "appi-ai-platform-$suffix"
    }
}
