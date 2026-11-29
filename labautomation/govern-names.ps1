# Naming shared by global-event-deploy.ps1 (the event-wide Govern it hub) and deploy-lab.ps1
# (participant dashboard values). Names derive only from stable inputs, so both hooks agree
# without calling each other or the hub subscription.

$GovernProjectPrefixes = [ordered]@{ hr = 'hr'; engineering = 'eng' }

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

# One participant's two team projects. The bucket seed picks the spoke Foundry account.
function Get-GovernParticipant([string]$ObjectId) {
    $id = ConvertTo-GovernObjectId $ObjectId
    $hash = Get-GovernHash "govern-it/participant/$id"
    $key = $hash.Substring(0, 10)
    $projects = [ordered]@{}
    foreach ($team in $GovernProjectPrefixes.Keys) { $projects[$team] = "$($GovernProjectPrefixes[$team])-$key" }
    [ordered]@{
        ObjectId = $id
        Key = $key
        Projects = $projects
        BucketSeed = [Convert]::ToUInt32($hash.Substring(10, 8), 16)
    }
}

function Get-GovernHubName([string]$SubscriptionId) {
    $hash = Get-GovernHash "govern-it/hub/$($SubscriptionId.Trim().ToLowerInvariant())"
    $suffix = $hash.Substring(0, 13)
    [ordered]@{
        HubResourceGroupName = 'rg-govern-hub'
        SpokesResourceGroupName = 'rg-govern-spokes'
        Suffix = $suffix
        GatewayName = "aigw-govern-$($hash.Substring(0, 8))"
        HubAccountName = "govern-hub-$suffix"
        LogAnalyticsName = "log-govern-$suffix"
        AppInsightsName = "appi-govern-$suffix"
        ContainerEnvironmentName = "cae-govern-$suffix"
        HrToolsAppName = "hr-tools-$suffix"
    }
}

function Get-GovernSpokeAccountName([string]$Suffix, [int]$Index) {
    'govern-spoke-{0:D2}-{1}' -f $Index, $Suffix
}

# Twelve participants (24 projects) per spoke account keeps per-account serialization short;
# 16 accounts at most stays well below the Foundry resources-per-region limit.
$GovernMaxSpokeAccounts = 16

function Get-GovernSpokeAccountCount([int]$ParticipantCount) {
    [Math]::Min($GovernMaxSpokeAccounts, [Math]::Max(1, [int][Math]::Ceiling($ParticipantCount / 12)))
}
