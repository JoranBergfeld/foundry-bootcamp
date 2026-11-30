# Naming shared by global-event-deploy.ps1 (the event-wide Govern it hub) and deploy-lab.ps1
# (participant dashboard values). Names derive only from stable inputs, so both hooks agree
# without calling each other or the hub subscription.

$GovernProjectPrefixes = [ordered]@{ support = 'support'; engineering = 'eng' }

# Team projects are named after the participant's MicroHack lab user, such as support-labuser-0015, because everyone
# in a spoke account sees the account's whole project list. Connection names ('<project>-gateway', '<project>-<server>')
# may have at most 33 characters, so after the longest team prefix ('support-') and suffix ('-gateway') a lab user name
# has 17: MicroHack's labuser-0015 fits unshortened.
$GovernMaxLabUserLength = 17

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

# A lab user name that is already short, lowercase and hyphenated is used as is. Any other becomes a short sanitised
# prefix plus 4 hex characters of the participant's object ID hash: deterministic, so deploy-lab.ps1 derives it alone,
# and different for users whose names sanitise alike.
function ConvertTo-GovernLabUserPart([string]$LabUserName, [string]$ParticipantHash) {
    if ($LabUserName -cmatch "^[a-z0-9][a-z0-9-]{0,$($GovernMaxLabUserLength - 1)}\z") { return $LabUserName }
    $prefix = ($LabUserName.ToLowerInvariant() -creplace '[^a-z0-9]+', '-').Trim('-')
    $prefix = $prefix.Substring(0, [Math]::Min($prefix.Length, $GovernMaxLabUserLength - 5)).TrimEnd('-')
    if (-not $prefix) { $prefix = 'user' }
    "$prefix-$($ParticipantHash.Substring(0, 4))"
}

# One participant's two team projects. The bucket seed picks the spoke Foundry account from the object ID alone, so a
# participant's account doesn't depend on their name.
function Get-GovernParticipant([string]$ObjectId, [string]$LabUserName) {
    $id = ConvertTo-GovernObjectId $ObjectId
    if ([string]::IsNullOrWhiteSpace($LabUserName)) { throw "Participant $id has no lab user name." }
    $hash = Get-GovernHash "govern-it/participant/$id"
    $part = ConvertTo-GovernLabUserPart -LabUserName $LabUserName -ParticipantHash $hash
    $projects = [ordered]@{}
    foreach ($team in $GovernProjectPrefixes.Keys) { $projects[$team] = "$($GovernProjectPrefixes[$team])-$part" }
    [ordered]@{
        ObjectId = $id
        LabUserName = $LabUserName
        Projects = $projects
        BucketSeed = [Convert]::ToUInt32($hash.Substring(10, 8), 16)
    }
}

# Both hooks name a participant's projects through this function. Get-MhhLabUser, the platform helper, returns
# { Id, UserPrincipalName, ShortName } per ID; ShortName is the lowercase UPN local part, and a failed lookup throws.
function Resolve-GovernParticipant([string]$ObjectId) {
    $id = ConvertTo-GovernObjectId $ObjectId
    $users = @(Get-MhhLabUser -UserId $id)
    if ($users.Count -ne 1 -or $null -eq $users[0]) { throw "Get-MhhLabUser didn't return exactly one lab user for $id." }
    $shortName = if ($users[0].PSObject.Properties['ShortName']) { $users[0].ShortName }
    if ([string]::IsNullOrWhiteSpace($shortName)) { throw "Get-MhhLabUser returned no ShortName for $id." }
    Get-GovernParticipant -ObjectId $id -LabUserName $shortName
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
        SupportCasesAppName = "support-cases-$suffix"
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
