Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1')

function Get-HostedVersions([hashtable]$Config, [string]$Kind, [string]$Name) {
    $after = ''
    do {
        $uri = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/$Kind/$Name/versions?api-version=v1&limit=100"
        if ($after) { $uri += "&after=$([uri]::EscapeDataString($after))" }
        $page = Invoke-LabRequest $Config GET $uri -AllowMissing
        if (-not $page) { return }
        foreach ($version in $page.data) { $version }
        if (-not $page.has_more) { return }
        if (-not $page.data.Count -or $page.data[-1].id -eq $after) { throw 'Hosted version listing did not advance.' }
        $after = $page.data[-1].id
    } while ($true)
}

function Sync-HostedToolbox([hashtable]$Config) {
    $name = 'lab5-hosted-support-tools'
    $definition = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'agents\support-agent-copilot.json') -Raw |
        ConvertFrom-Json -AsHashtable -Depth 100
    $desired = @{
        description = 'Lab5 Copilot SDK tools: support calls, grounded knowledge and sandboxed Python.'
        metadata = @{ bootcamp = 'foundry-bootcamp-lab5-hosted' }
        policies = @{ rai_config = @{ rai_policy_name = $Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID } }
        tools = $definition.tools
    }
    foreach ($tool in $desired.tools) {
        switch ($tool['server_label']) {
            'support-calls' { $tool.server_url = $Config.SUPPORT_CALLS_MCP_ENDPOINT }
            'knowledge-base' { $tool.server_url = $Config.KNOWLEDGE_BASE_MCP_ENDPOINT }
        }
    }
    $matching = $null
    foreach ($version in @(Get-HostedVersions $Config 'toolboxes' $name)) {
        if (-not $version['metadata'] -or $version.metadata['bootcamp'] -ne $desired.metadata.bootcamp) {
            throw "Existing toolbox '$name' is not owned by the hosted demo."
        }
        if (Test-LabContains $version $desired) { $matching = $version }
    }
    $base = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/toolboxes/$name"
    if (-not $matching) { $matching = Invoke-LabRequest $Config POST "$base/versions?api-version=v1" $desired }
    if (-not $matching -or [string]$matching.version -notmatch '^[1-9][0-9]*$') {
        throw 'Hosted toolbox publication did not return a version.'
    }
    $saved = Invoke-LabRequest $Config GET "$base/versions/$($matching.version)?api-version=v1"
    if (-not (Test-LabContains $saved $desired)) { throw 'Hosted toolbox configuration differs.' }
    return "$base/versions/$($matching.version)/mcp?api-version=v1"
}

function Grant-HostedAccess([hashtable]$Config, [hashtable]$Version) {
    $principal = $Version.instance_identity.principal_id
    $identityId = [guid]::Empty
    if (-not [guid]::TryParse($principal, [ref]$identityId)) { throw 'Hosted runtime identity is missing.' }
    $connection = Invoke-LabRequest $Config GET (
        "https://management.azure.com$($Config.AZURE_AI_PROJECT_RESOURCE_ID)/connections/lab5-telemetry?api-version=2025-10-01-preview")
    $telemetryId = $connection.properties.metadata.ResourceId
    $groupId = ($Config.AZURE_AI_PROJECT_RESOURCE_ID -split '/providers/')[0]
    if ($telemetryId -notmatch "^$([regex]::Escape($groupId))/providers/Microsoft.Insights/components/[^/]+$") {
        throw 'Hosted telemetry must belong to the lab resource group.'
    }
    foreach ($binding in @(
        @{ Role = '53ca6127-db72-4b80-b1b0-d745d6d5456d'; Scope = $Config.AZURE_AI_PROJECT_RESOURCE_ID }
        @{ Role = '3913510d-42f4-4e42-8a64-420c390055eb'; Scope = $telemetryId }
    )) {
        if (-not (Get-AzRoleAssignment -ObjectId $principal -RoleDefinitionId $binding.Role -Scope $binding.Scope)) {
            $null = New-AzRoleAssignment -ObjectId $principal -ObjectType ServicePrincipal `
                -RoleDefinitionId $binding.Role -Scope $binding.Scope
        }
    }
}

function Deploy-HostedCopilot {
    param([hashtable]$Config, [switch]$Force)
    $name = 'lab5-support-agent-hosted'
    $description = 'Lab 5 service-desk demo (GitHub Copilot SDK).'
    $accountId = ($Config.AZURE_AI_PROJECT_RESOURCE_ID -split '/projects/')[0]
    if ($Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID -cne "$accountId/raiPolicies/customer-support-guardrail") {
        throw 'The hosted demo guardrail must belong to its Foundry account.'
    }
    $versions = @(Get-HostedVersions $Config 'agents' $name | Sort-Object { [int]$_.version } -Descending)
    foreach ($version in $versions) {
        if ($version.definition.kind -ne 'hosted' -or $version.description -ne $description) {
            throw "Existing agent '$name' is not owned by the hosted demo."
        }
    }
    if (-not $Force -and $versions.Count -and $versions[0].status -eq 'active' -and
        $versions[0].definition['environment_variables'] -and
        $versions[0].definition.environment_variables['AZURE_AI_MODEL_DEPLOYMENT_NAME'] -eq $Config.COPILOT_MODEL_DEPLOYMENT_NAME) {
        Grant-HostedAccess $Config $versions[0]
        return @{
            Lab5HostedAgentName = $name; Lab5HostedAgentVersion = [string]$versions[0].version
            Lab5HostedToolboxMcpEndpoint = $versions[0].definition.environment_variables.TOOLBOX_ENDPOINT
        }
    }
    $toolbox = Sync-HostedToolbox $Config
    # MicroHack content is read-only. Package the shared definition and skills in a writable copy.
    $workspace = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-lab5-hosted-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $workspace
    $oldUserAgent = $env:AZURE_DEV_USER_AGENT
    Push-Location
    try {
        $env:AZURE_DEV_USER_AGENT = 'microsoft_foundry_skill'
        foreach ($file in @('azure.yaml', 'main.py', 'toolbox.py', 'requirements.txt', '.agentignore')) {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot "hosted-agent\$file") -Destination $workspace
        }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'agents\support-agent-copilot.json') -Destination $workspace
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'skills') -Destination $workspace -Recurse
        $manifest = Join-Path $workspace 'azure.yaml'
        $yaml = (Get-Content -LiteralPath $manifest -Raw).Replace(
            '${CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID}', $Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID)
        Set-Content -LiteralPath $manifest -Value $yaml -NoNewline
        Set-Location -LiteralPath $workspace
        $environment = 'lab5-hosted'
        $null = Invoke-LabCli azd @('env', 'new', $environment, '--no-prompt')
        $values = @{
            USE_EXISTING_AI_PROJECT = 'true'
            AZURE_AI_PROJECT_ID = $Config.AZURE_AI_PROJECT_RESOURCE_ID
            FOUNDRY_PROJECT_ENDPOINT = $Config.AZURE_AI_PROJECT_ENDPOINT
            HOSTED_SUPPORT_TOOLBOX_ENDPOINT = $toolbox
        }
        foreach ($key in @('AZURE_TENANT_ID', 'AZURE_SUBSCRIPTION_ID', 'AZURE_RESOURCE_GROUP', 'AZURE_LOCATION',
            'AZURE_AI_ACCOUNT_NAME', 'AZURE_AI_PROJECT_NAME', 'AZURE_AI_PROJECT_ENDPOINT',
            'COPILOT_MODEL_DEPLOYMENT_NAME', 'CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID')) {
            $values[$key] = $Config[$key]
        }
        foreach ($entry in $values.GetEnumerator()) {
            $null = Invoke-LabCli azd @('env', 'set', $entry.Key, [string]$entry.Value, '-e', $environment)
        }
        $null = Invoke-LabCli azd @('deploy', $name, '--no-prompt', '-e', $environment)
        $saved = @(Get-HostedVersions $Config 'agents' $name | Sort-Object { [int]$_.version } -Descending)[0]
        if ($saved.status -ne 'active' -or $saved.definition.kind -ne 'hosted' -or
            $saved.definition.environment_variables['AZURE_AI_MODEL_DEPLOYMENT_NAME'] -ne $Config.COPILOT_MODEL_DEPLOYMENT_NAME) {
            throw 'The hosted Copilot SDK agent did not become active with the configured model.'
        }
        Grant-HostedAccess $Config $saved
        return @{
            Lab5HostedAgentName = $name; Lab5HostedAgentVersion = [string]$saved.version
            Lab5HostedToolboxMcpEndpoint = $toolbox
        }
    } finally {
        Pop-Location
        $env:AZURE_DEV_USER_AGENT = $oldUserAgent
        for ($attempt = 1; $attempt -le 5 -and (Test-Path -LiteralPath $workspace); $attempt++) {
            try { Remove-Item -LiteralPath $workspace -Recurse -Force -ErrorAction Stop }
            catch {
                if ($attempt -eq 5) { Write-Warning "Could not remove hosted-agent workspace '$workspace'." }
                else { Start-Sleep -Seconds 2 }
            }
        }
    }
}

Export-ModuleMember -Function Deploy-HostedCopilot, Sync-HostedToolbox
