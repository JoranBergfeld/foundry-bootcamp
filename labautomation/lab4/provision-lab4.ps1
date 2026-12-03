param(
    [Parameter(Mandatory = $true)][hashtable]$Outputs,
    [Parameter(Mandatory = $true)][string]$SubscriptionId,
    [Parameter(Mandatory = $true)][string]$ResourceGroupName
)

# Prepares the Lab 4 baseline: hosted agent version 1 in the lab4-dev and lab4-prod projects.
# Participants deploy, activate and roll back later versions themselves; existing agents are never redeployed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\provisioning-http.ps1')

$script:BaselineMarker = 'baseline-release'
$script:ScenarioName = 'IT support policy assistant'

function Invoke-Lab4Cli([string]$Command, [string[]]$Arguments) {
    $errorPath = [IO.Path]::GetTempFileName()
    try {
        $output = & $Command @Arguments 2> $errorPath
        if ($LASTEXITCODE -ne 0) {
            throw "$Command failed: $(((Get-Content -LiteralPath $errorPath -Raw), ($output -join "`n")) -join "`n")"
        }
        return $output -join "`n"
    } finally { Remove-Item -LiteralPath $errorPath }
}

function Invoke-Lab4Request([string]$Uri, [string]$Method = 'GET', [hashtable]$Body) {
    $target = [uri]$Uri
    if ($target.Scheme -ne 'https' -or $target.Host -notmatch '\.services\.ai\.azure\.com$') {
        throw 'Lab4 only accesses HTTPS Foundry project endpoints.'
    }
    $request = @{ Uri = $Uri; Method = $Method; ResourceUrl = 'https://ai.azure.com/' }
    if ($Method -eq 'GET') { $request.AcceptStatus = @(404) }
    if ($null -ne $Body) {
        $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 30 -Compress))
        $request.ContentType = 'application/json'
    }
    $response = Invoke-ProvisioningRequest @request
    if ($response.StatusCode -eq 404 -or -not $response.Content) { return $null }
    $text = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) }
        else { [string]$response.Content }
    return $text | ConvertFrom-Json -AsHashtable -Depth 100
}

function Get-Lab4Versions([string]$Endpoint, [string]$AgentName) {
    $after = ''
    do {
        $uri = "$Endpoint/agents/$AgentName/versions?api-version=v1&limit=100"
        if ($after) { $uri += "&after=$([uri]::EscapeDataString($after))" }
        $page = Invoke-Lab4Request $uri
        if (-not $page) { return }
        foreach ($version in $page.data) { $version }
        if (-not $page.has_more) { return }
        if (-not $page.data.Count -or $page.data[-1].id -eq $after) { throw 'Agent version listing did not advance.' }
        $after = $page.data[-1].id
    } while ($true)
}

function Get-Lab4Baseline([string]$Endpoint, [string]$AgentName) {
    $versions = @(Get-Lab4Versions $Endpoint $AgentName | Sort-Object { [int]$_.version })
    if ($versions.Count -eq 0) { return $null }
    return $versions[0]
}

function Wait-Lab4Version([string]$Endpoint, [string]$AgentName, [string]$Version) {
    $deadline = (Get-Date).AddMinutes(15)
    do {
        $saved = Invoke-Lab4Request "$Endpoint/agents/$AgentName/versions/$Version`?api-version=v1"
        $status = if ($saved -and $saved.ContainsKey('status')) { [string]$saved.status } else { '' }
        if ($status -eq 'active') { return $saved }
        if ($status -match '^(failed|deleted)$') { throw "Hosted agent '$AgentName' version $Version is $status." }
        if ((Get-Date) -ge $deadline) { throw "Hosted agent '$AgentName' version $Version did not become active." }
        Start-Sleep -Seconds 15
    } while ($true)
}

function Initialize-Lab4Agent([hashtable]$Environment, [string]$BaselineVersion) {
    $uri = "$($Environment.Endpoint)/agents/$($Environment.AgentName)?api-version=v1"
    $agent = Invoke-Lab4Request $uri
    if (-not $agent) { throw "Lab4 agent '$($Environment.AgentName)' could not be read after deployment." }
    $endpoint = if ($agent.ContainsKey('agent_endpoint') -and $agent.agent_endpoint) { $agent.agent_endpoint } else { @{} }
    $rules = @()
    if ($endpoint.ContainsKey('version_selector') -and $endpoint.version_selector) {
        $rules = @($endpoint.version_selector.version_selection_rules)
    }
    # Preserve every existing explicit pin/split, including a participant's candidate.
    if ($rules.Count -eq 0 -or ($rules.Count -eq 1 -and $rules[0].agent_version -eq '@latest' -and
        $rules[0].traffic_percentage -eq 100)) {
        $endpoint.version_selector = @{
            version_selection_rules = @(@{
                type = 'FixedRatio'; agent_version = $BaselineVersion; traffic_percentage = 100
            })
        }
        $null = Invoke-Lab4Request $uri -Method PATCH -Body @{ agent_endpoint = $endpoint }
        $verified = Invoke-Lab4Request $uri
        $savedRules = @($verified.agent_endpoint.version_selector.version_selection_rules)
        if ($savedRules.Count -ne 1 -or $savedRules[0].agent_version -ne $BaselineVersion -or
            $savedRules[0].traffic_percentage -ne 100) {
            throw "Lab4 could not verify the baseline traffic pin for '$($Environment.AgentName)'."
        }
        Write-Host "Lab4 $($Environment.Name): endpoint pinned to baseline version $BaselineVersion at 100%."
    } else {
        Write-Host "Lab4 $($Environment.Name): existing traffic selector preserved."
    }

    $principalId = if ($agent.ContainsKey('instance_identity') -and $agent.instance_identity) {
        [string]$agent.instance_identity.principal_id
    } else { '' }
    $parsedId = [guid]::Empty
    if (-not [guid]::TryParse($principalId, [ref]$parsedId) -or $parsedId -eq [guid]::Empty) {
        throw "Lab4 '$($Environment.AgentName)' has no valid instance identity. Rerun provisioning after the agent becomes ready."
    }
    $connectionId = "$($Environment.ResourceId)/connections/lab4-$($Environment.Name)-telemetry"
    $connection = Get-AzResource -ResourceId $connectionId -ApiVersion '2025-09-01' -ExpandProperties -ErrorAction Stop
    $insightsId = [string]$connection.Properties.target
    $insightsPrefix = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Insights/components/"
    if (-not $insightsId.StartsWith($insightsPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        $insightsId.Substring($insightsPrefix.Length) -notmatch '^[^/]+$') {
        throw "Lab4 telemetry connection must target Application Insights in the participant resource group."
    }
    $roleId = '3913510d-42f4-4e42-8a64-420c390055eb'
    $existing = @(Get-AzRoleAssignment -ObjectId $principalId -Scope $insightsId -ErrorAction Stop | Where-Object {
        $_.Scope -ieq $insightsId -and ($_.RoleDefinitionId -split '/')[-1] -eq $roleId
    })
    if (-not $existing.Count) {
        $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$insightsId|$principalId|$roleId".ToLowerInvariant()))
        $assignmentName = [guid]::new([byte[]]$hash[0..15])
        $body = @{ properties = @{
            roleDefinitionId = "/subscriptions/$SubscriptionId/providers/Microsoft.Authorization/roleDefinitions/$roleId"
            principalId = $principalId
            principalType = 'ServicePrincipal'
        } } | ConvertTo-Json -Depth 5 -Compress
        $null = Invoke-ProvisioningRequest `
            -Uri "https://management.azure.com$insightsId/providers/Microsoft.Authorization/roleAssignments/$assignmentName`?api-version=2022-04-01" `
            -Method PUT -ResourceUrl 'https://management.azure.com/' -ContentType 'application/json' `
            -Body ([Text.Encoding]::UTF8.GetBytes($body))
    }
    Write-Host "Lab4 $($Environment.Name): agent instance can publish telemetry to the shared Application Insights component."
}

function Deploy-Lab4Baseline([hashtable]$Environment) {
    $existing = Get-Lab4Baseline $Environment.Endpoint $Environment.AgentName
    if ($existing) {
        $null = Wait-Lab4Version $Environment.Endpoint $Environment.AgentName ([string]$existing.version)
        Write-Host "Lab4 $($Environment.Name): '$($Environment.AgentName)' already exists; baseline version $($existing.version) is kept."
        return [string]$existing.version
    }
    # MicroHack mounts content read-only; azd writes project-local .azure state.
    $workspace = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-lab4-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $workspace
    Push-Location
    try {
        foreach ($asset in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'agent') -Force) {
            Copy-Item -LiteralPath $asset.FullName -Destination $workspace -Recurse
        }
        # azure.ai.agents validates the hosted agent name before expanding ${...}, so write it literally.
        $manifest = Join-Path $workspace 'azure.yaml'
        $yaml = Get-Content -LiteralPath $manifest -Raw
        $resolved = $yaml.Replace('name: ${FOUNDRY_AGENT_NAME}', "name: $($Environment.AgentName)")
        if ($resolved -ceq $yaml) { throw 'The Lab4 azure.yaml has no ${FOUNDRY_AGENT_NAME} agent name placeholder.' }
        Set-Content -LiteralPath $manifest -Value $resolved -NoNewline
        Set-Location -LiteralPath $workspace
        $azdEnvironment = "lab4-$($Environment.Name)"
        $null = Invoke-Lab4Cli azd @('env', 'new', $azdEnvironment, '--no-prompt')
        foreach ($entry in ([ordered]@{
            AZURE_TENANT_ID = $Environment.TenantId
            AZURE_SUBSCRIPTION_ID = $SubscriptionId
            AZURE_RESOURCE_GROUP = $ResourceGroupName
            AZURE_LOCATION = $Outputs.Region
            AZURE_AI_ACCOUNT_NAME = $Outputs.FoundryAccountName
            AZURE_AI_PROJECT_NAME = "lab4-$($Environment.Name)"
            AZURE_AI_PROJECT_ID = $Environment.ResourceId
            AZURE_AI_PROJECT_RESOURCE_ID = $Environment.ResourceId
            AZURE_AI_PROJECT_ENDPOINT = $Environment.Endpoint
            USE_EXISTING_AI_PROJECT = 'true'
            FOUNDRY_PROJECT_ENDPOINT = $Environment.Endpoint
            AZURE_AI_MODEL_DEPLOYMENT_NAME = $Outputs.ChatDeploymentName
            FOUNDRY_AGENT_NAME = $Environment.AgentName
            FOUNDRY_SCENARIO_NAME = $script:ScenarioName
            DEMO_RELEASE_MARKER = $script:BaselineMarker
        }).GetEnumerator()) {
            $null = Invoke-Lab4Cli azd @('env', 'set', $entry.Key, [string]$entry.Value, '-e', $azdEnvironment)
        }
        $null = Invoke-Lab4Cli azd @('deploy', 'demo-agent', '--no-prompt', '-e', $azdEnvironment)
        $baseline = Get-Lab4Baseline $Environment.Endpoint $Environment.AgentName
        if (-not $baseline) { throw "azd deploy did not create hosted agent '$($Environment.AgentName)'." }
        $null = Wait-Lab4Version $Environment.Endpoint $Environment.AgentName ([string]$baseline.version)
        Write-Host "Lab4 $($Environment.Name): deployed '$($Environment.AgentName)' baseline version $($baseline.version)."
        return [string]$baseline.version
    } finally {
        Pop-Location
        # azd extension processes can briefly hold the directory after azd exits (Windows).
        for ($attempt = 1; $attempt -le 5 -and (Test-Path -LiteralPath $workspace); $attempt++) {
            try { Remove-Item -LiteralPath $workspace -Recurse -Force -ErrorAction Stop }
            catch {
                if ($attempt -eq 5) { Write-Warning "Could not remove temporary azd workspace '$workspace': $($_.Exception.Message)" }
                else { Start-Sleep -Seconds 2 }
            }
        }
    }
}

$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $SubscriptionId) {
    throw 'Lab4 requires the authenticated core subscription.'
}
$scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/"
$values = [ordered]@{}
foreach ($name in 'dev', 'prod') {
    $prefix = "Lab4$((Get-Culture).TextInfo.ToTitleCase($name))"
    $environment = @{
        Name = $name
        TenantId = $context.Tenant.Id
        Endpoint = ([string]$Outputs["${prefix}ProjectEndpoint"]).TrimEnd('/')
        ResourceId = [string]$Outputs["${prefix}ProjectResourceId"]
        AgentName = "demo-agent-$name"
    }
    if (-not $environment.ResourceId.StartsWith($scope, [StringComparison]::OrdinalIgnoreCase) -or
        -not $environment.ResourceId.EndsWith("/projects/lab4-$name", [StringComparison]::OrdinalIgnoreCase)) {
        throw "Lab4 $name project is outside the participant scope."
    }
    $values["${prefix}ProjectEndpoint"] = $environment.Endpoint
    $values["${prefix}ProjectResourceId"] = $environment.ResourceId
    $values["${prefix}AgentName"] = $environment.AgentName
    $values["${prefix}BaselineVersion"] = Deploy-Lab4Baseline $environment
    Initialize-Lab4Agent $environment $values["${prefix}BaselineVersion"]
}
return @{} + $values
