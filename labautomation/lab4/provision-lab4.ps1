param(
    [Parameter(Mandatory = $true)][hashtable]$Outputs,
    [Parameter(Mandatory = $true)][string]$SubscriptionId,
    [Parameter(Mandatory = $true)][string]$ResourceGroupName
)

# Prepares the Lab 4 baseline: support-agent version 1 in the lab4-dev and lab4-prod projects,
# with traffic pinned to it. Participants deploy, evaluate and activate later versions themselves;
# existing agents are never redeployed and an existing traffic selector is never changed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\provisioning-http.ps1')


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

function Invoke-Lab4Request([string]$Uri) {
    $target = [uri]$Uri
    if ($target.Scheme -ne 'https' -or $target.Host -notmatch '\.services\.ai\.azure\.com$') {
        throw 'Lab4 only reads HTTPS Foundry project endpoints.'
    }
    $response = Invoke-ProvisioningRequest -Uri $Uri -Method GET -ResourceUrl 'https://ai.azure.com/' -AcceptStatus @(404)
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

# Pins 100% of traffic to the baseline so a participant's first deploy does not go live.
# Best effort: if the endpoint API rejects it, participants pin in the portal (the lab's Preflight warns).
function Set-Lab4TrafficPin([string]$Endpoint, [string]$AgentName, [string]$Version) {
    $body = @{
        agent_endpoint = @{
            version_selector = @{
                version_selection_rules = @(@{ agent_version = $Version; traffic_percentage = 100; type = 'FixedRatio' })
            }
            protocol_configuration = @{ responses = @{} }
        }
    } | ConvertTo-Json -Depth 10 -Compress
    try {
        $null = Invoke-ProvisioningRequest -Uri "$Endpoint/agents/$AgentName`?api-version=v1" -Method Patch `
            -ResourceUrl 'https://ai.azure.com/' -Body ([Text.Encoding]::UTF8.GetBytes($body)) `
            -ContentType 'application/merge-patch+json'
        Write-Host "Lab4: pinned '$AgentName' traffic to version $Version."
    } catch {
        Write-Warning "Lab4: could not pin '$AgentName' to version $Version; participants pin it in the portal. $($_.Exception.Message)"
    }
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
        }).GetEnumerator()) {
            $null = Invoke-Lab4Cli azd @('env', 'set', $entry.Key, [string]$entry.Value, '-e', $azdEnvironment)
        }
        $null = Invoke-Lab4Cli azd @('deploy', 'support-agent', '--no-prompt', '-e', $azdEnvironment)
        $baseline = Get-Lab4Baseline $Environment.Endpoint $Environment.AgentName
        if (-not $baseline) { throw "azd deploy did not create hosted agent '$($Environment.AgentName)'." }
        $null = Wait-Lab4Version $Environment.Endpoint $Environment.AgentName ([string]$baseline.version)
        Set-Lab4TrafficPin $Environment.Endpoint $Environment.AgentName ([string]$baseline.version)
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
        AgentName = "support-agent-$name"
    }
    if (-not $environment.ResourceId.StartsWith($scope, [StringComparison]::OrdinalIgnoreCase) -or
        -not $environment.ResourceId.EndsWith("/projects/lab4-$name", [StringComparison]::OrdinalIgnoreCase)) {
        throw "Lab4 $name project is outside the participant scope."
    }
    $values["${prefix}ProjectEndpoint"] = $environment.Endpoint
    $values["${prefix}ProjectResourceId"] = $environment.ResourceId
    $values["${prefix}AgentName"] = $environment.AgentName
    $values["${prefix}BaselineVersion"] = Deploy-Lab4Baseline $environment
}
return @{} + $values
