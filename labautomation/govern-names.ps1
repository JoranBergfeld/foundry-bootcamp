# Lab 06 (Govern it) names shared by govern-deploy.ps1, which builds the governance hub once per event, and
# provision-govern.ps1, which connects each participant's dev and prod projects to it. Hub names derive only from the
# hub's subscription ID, and the hub's resource group carries the event's name, so both find the hub without calling
# each other.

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

# The event's management group name, which MicroHack derives from MHH_EVENTID in every hook. It is unique per event
# and only uses management group name characters, so it is safe in a tag and a Resource Graph query.
function Get-GovernEventName {
    $group = Get-MhhGroupName | Select-Object -First 1
    $name = "$(if ($group) { $group.GroupName })".Trim()
    if ($name -notmatch '^[A-Za-z0-9._()-]{1,90}$') {
        throw "MicroHack returned no usable event group name ('$name')."
    }
    $name
}

# The hub's resource group and its tags, the same in every subscription: the event that the hub serves, from
# Get-GovernEventName, and its state: 'deploying' while govern-deploy.ps1 runs, 'ready' once it finished. Participants'
# projects get connected only to a ready hub of their own event.
function Get-GovernHubGroup {
    [ordered]@{ Name = 'rg-govern-hub'; EventTag = 'govern-event'; StateTag = 'govern-hub' }
}

function Get-GovernHubName([string]$SubscriptionId) {
    $group = Get-GovernHubGroup
    $hash = Get-GovernHash "govern-it/hub/$($SubscriptionId.Trim().ToLowerInvariant())"
    $suffix = $hash.Substring(0, 13)
    [ordered]@{
        HubResourceGroupName = $group.Name
        EventTag = $group.EventTag
        StateTag = $group.StateTag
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
