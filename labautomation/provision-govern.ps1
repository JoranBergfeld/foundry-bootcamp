<#
.SYNOPSIS
Connects a participant's dev and prod Foundry projects to their subscription's Lab 06 governance hub.
.DESCRIPTION
deploy-lab.ps1 runs this after the Foundry core, inside a warning-only block. Dev is the bootcamp project in the
primary account (Sir Prompts-a-Lot); prod is the bootcamp project in the secondary account (Count Tokenstein). Only
shared-deploy-lab.ps1 creates the hub: this script reads it and deploys govern-environment.bicep, which adds gateway
connections to the two projects and lets each project's managed identity call only its environment's aliases and MCP
servers. It throws when the hub isn't ready or anything fails, and returns the Lab 06 dashboard values on success.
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

$names = Get-GovernHubName -SubscriptionId $SubscriptionId
$hubGroup = Get-AzResourceGroup | Where-Object { $_.ResourceGroupName -eq $names.HubResourceGroupName }
if (-not $hubGroup) {
    throw "this subscription has no governance hub ('$($names.HubResourceGroupName)'); the shared hook's warning gives the reason."
}
$state = if ($hubGroup.Tags -and $hubGroup.Tags.ContainsKey($names.StateTag)) { "$($hubGroup.Tags[$names.StateTag])" } else { 'unknown' }
if ($state -ne 'ready') {
    throw "the governance hub in '$($names.HubResourceGroupName)' isn't ready (state '$state'); the shared hook's warning gives the reason."
}

# The lab 5 phase before this one can run long, so the credential is refreshed first.
if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }

function Get-GovernResource([string]$Id, [string]$ApiVersion) {
    $response = Invoke-AzRestMethod -Method GET -Path "$($Id)?api-version=$ApiVersion"
    if ([int]$response.StatusCode -ne 200) { throw "Reading '$Id' failed with HTTP $($response.StatusCode)." }
    $response.Content | ConvertFrom-Json -AsHashtable
}

$gatewayId = "/subscriptions/$SubscriptionId/resourceGroups/$($names.HubResourceGroupName)/providers/Microsoft.ApiManagement/aigateways/$($names.GatewayName)"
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
