<#
.SYNOPSIS
Connects a participant's dev and prod Foundry projects to the event's Lab 06 governance hub.
.DESCRIPTION
deploy-lab.ps1 runs this after the Foundry core, inside a warning-only block. Dev is the bootcamp project in the
primary account (Sir Prompts-a-Lot); prod is the bootcamp project in the secondary account (Count Tokenstein). Only
global-event-deploy.ps1 creates the hub: once per event, in the event's lowest-GUID subscription, which is usually not
the participant's. This script finds it with reads only. Azure Resource Graph lists the rg-govern-hub resource groups
tagged with this event, in any subscription; each one is then read from Azure Resource Manager, because Resource Graph
can lag behind, and only one tagged ready for this event counts. The script then deploys govern-environment.bicep into
the participant's resource group: gateway connections in the two projects and, in the hub's subscription, role
assignments that let each project's managed identity call only its environment's aliases and MCP servers. It throws
when the event has no ready hub or anything fails, and returns the Lab 06 dashboard values on success.
#>
param(
    [Parameter(Mandatory)] [string]$SubscriptionId,
    [Parameter(Mandatory)] [string]$ResourceGroupName,
    [Parameter(Mandatory)] [string]$DevProjectResourceId,
    [Parameter(Mandatory)] [string]$ProdProjectEndpoint
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'govern-names.ps1')

# The lab 5 phase before this one can run long, so the credential is refreshed first.
if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }

function Get-GovernResource([string]$Id, [string]$ApiVersion, [int[]]$AcceptStatus = @()) {
    $response = Invoke-AzRestMethod -Method GET -Path "$($Id)?api-version=$ApiVersion"
    if ([int]$response.StatusCode -in $AcceptStatus) { return $null }
    if ([int]$response.StatusCode -ne 200) { throw "Reading '$Id' failed with HTTP $($response.StatusCode)." }
    $response.Content | ConvertFrom-Json -AsHashtable
}

# Returns the subscription of this event's ready hub.
function Find-GovernHub {
    $eventName = Get-GovernEventName
    $group = Get-GovernHubGroup
    # The whole tenant rather than the event's management group: Resource Graph can take a while to reflect the
    # subscriptions that MicroHack moved into the group, and the event tag already identifies this event's hub.
    $query = "resourcecontainers | where type =~ 'microsoft.resources/subscriptions/resourcegroups' and " +
        "name =~ '$($group.Name)' and tostring(tags['$($group.EventTag)']) =~ '$eventName' | project subscriptionId"
    $search = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' `
        -Payload (@{ query = $query } | ConvertTo-Json -Compress)
    if ([int]$search.StatusCode -ne 200) {
        throw "Azure Resource Graph could not search for the event's governance hub: HTTP $($search.StatusCode)."
    }
    $candidates = [Collections.Generic.List[string]]::new()
    foreach ($row in @(($search.Content | ConvertFrom-Json -AsHashtable)['data'])) {
        $candidate = if ($row -is [Collections.IDictionary]) { "$($row['subscriptionId'])".ToLowerInvariant() }
        if ($candidate -match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -and -not $candidates.Contains($candidate)) {
            $candidates.Add($candidate)
        }
    }
    $candidates.Sort([StringComparer]::Ordinal)
    $ready = [Collections.Generic.List[string]]::new()
    $pending = [Collections.Generic.List[string]]::new()
    foreach ($candidate in $candidates) {
        $hubGroup = Get-GovernResource "/subscriptions/$candidate/resourcegroups/$($group.Name)" '2021-04-01' -AcceptStatus 404
        $tags = if ($hubGroup -and $hubGroup['tags']) { $hubGroup.tags } else { @{} }
        if ("$($tags[$group.EventTag])" -ne $eventName) { continue }
        $state = "$($tags[$group.StateTag])"
        if ($state -eq 'ready') { $ready.Add($candidate) } else { $pending.Add("'$state' in subscription $candidate") }
    }
    if ($ready.Count -eq 0 -and $pending.Count -gt 0) {
        throw "the event's governance hub isn't ready ($($pending -join '; ')); the event hook's warning gives the reason."
    }
    if ($ready.Count -eq 0) {
        throw "no governance hub is tagged for this event ('$eventName'); the event hook's warning gives the reason."
    }
    if ($ready.Count -gt 1) {
        Write-Warning ("Lab 06 (Govern it): governance hubs are ready for this event in subscriptions $($ready -join ', '). " +
            "Connecting to $($ready[0]), the lowest GUID, where MicroHack runs the event hook.")
    }
    $ready[0]
}

$hubSubscriptionId = Find-GovernHub
$names = Get-GovernHubName -SubscriptionId $hubSubscriptionId
$gatewayId = "/subscriptions/$hubSubscriptionId/resourceGroups/$($names.HubResourceGroupName)/providers/Microsoft.ApiManagement/aigateways/$($names.GatewayName)"
$gateway = Get-GovernResource $gatewayId '2026-11-01'
$gatewayHost = if ($gateway['properties'] -and $gateway.properties['frontend']) { $gateway.properties.frontend['defaultHostname'] }
if ([string]::IsNullOrWhiteSpace($gatewayHost) -or [string]::IsNullOrWhiteSpace($gateway['location'])) {
    throw "the AI Gateway '$($names.GatewayName)' reports no host name or location."
}

# Both projects are read in the participant's own resource group. The core deployment publishes the prod project only
# as its endpoint, https://<account>.services.ai.azure.com/api/projects/<project>; an account's custom subdomain is its name.
if ($DevProjectResourceId -notmatch '^/subscriptions/[^/]+/resourceGroups/([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$' -or
    $Matches[1] -ne $ResourceGroupName) {
    throw "the dev project '$DevProjectResourceId' isn't a Foundry project in '$ResourceGroupName'."
}
$devProject = @{ Id = 'dev'; Account = $Matches[2]; Project = $Matches[3] }
$prodUri = [uri]$ProdProjectEndpoint
$prodProject = @{ Id = 'prod'; Account = $prodUri.Host.Split('.')[0]; Project = $prodUri.AbsolutePath.TrimEnd('/').Split('/')[-1] }
$projects = foreach ($environment in $devProject, $prodProject) {
    if ($environment.Account -notmatch '^[A-Za-z0-9][A-Za-z0-9-]*$' -or $environment.Project -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "the $($environment.Id) project '$($environment.Account)/$($environment.Project)' isn't a valid Foundry project name."
    }
    $project = Get-GovernResource ("/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/" +
        "Microsoft.CognitiveServices/accounts/$($environment.Account)/projects/$($environment.Project)") '2025-06-01'
    $principalId = [guid]::Empty
    if (-not $project['identity'] -or -not [guid]::TryParse("$($project.identity['principalId'])", [ref]$principalId)) {
        throw "the $($environment.Id) project '$($environment.Account)/$($environment.Project)' has no managed identity."
    }
    @{ environmentId = $environment.Id; accountName = $environment.Account; projectName = $environment.Project; principalId = $principalId.ToString() }
}

$deployment = New-AzResourceGroupDeployment -Name 'govern-environments' -ResourceGroupName $ResourceGroupName `
    -TemplateFile (Join-Path $PSScriptRoot 'govern-environment.bicep') -Mode Incremental -TemplateParameterObject @{
        hubSubscriptionId = $hubSubscriptionId
        hubResourceGroupName = $names.HubResourceGroupName
        gatewayName = $names.GatewayName
        gatewayId = $gatewayId
        gatewayUrl = "https://$gatewayHost"
        gatewayLocation = ($gateway.location -replace '\s', '').ToLowerInvariant()
        projects = [object[]]$projects
    }
if ($deployment.ProvisioningState -ne 'Succeeded') {
    throw "the dev and prod connections ended as $($deployment.ProvisioningState)."
}

[ordered]@{
    GovernDevProject = "$($projects[0].accountName)/$($projects[0].projectName)"
    GovernProdProject = "$($projects[1].accountName)/$($projects[1].projectName)"
}
