# Lab 06 (Govern it) names shared by govern-deploy.ps1, which builds the governance hub once per subscription, and
# provision-govern.ps1, which connects each participant's dev and prod projects to it. Names derive only from the
# subscription ID, so both find the hub without calling each other.

function Get-GovernHash([string]$Value) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Value))).ToLowerInvariant()
}

function ConvertTo-GovernObjectId([string]$ObjectId) {
    $id = [guid]::Empty
    if ([string]::IsNullOrWhiteSpace($ObjectId) -or -not [guid]::TryParse($ObjectId.Trim(), [ref]$id) -or $id -eq [guid]::Empty) {
        throw 'Govern it participants must be Entra object IDs (GUIDs).'
    }
    $id.ToString()
}

function Get-GovernHubName([string]$SubscriptionId) {
    $hash = Get-GovernHash "govern-it/hub/$($SubscriptionId.Trim().ToLowerInvariant())"
    $suffix = $hash.Substring(0, 13)
    [ordered]@{
        HubResourceGroupName = 'rg-govern-hub'
        # The hub resource group's state tag: 'deploying' while govern-deploy.ps1 runs, 'ready' once it finished. Only
        # a ready hub gets participant projects connected to it.
        StateTag = 'govern-hub'
        Suffix = $suffix
        GatewayName = "aigw-govern-$($hash.Substring(0, 8))"
        HubAccountName = "govern-hub-$suffix"
        PlatformProjectName = 'platform'
        LogAnalyticsName = "log-govern-$suffix"
        AppInsightsName = "appi-govern-$suffix"
        ContainerEnvironmentName = "cae-govern-$suffix"
        SupportCasesAppName = "support-cases-$suffix"
    }
}
