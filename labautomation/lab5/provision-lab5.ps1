param(
    [Parameter(Mandatory = $true)][hashtable]$Outputs,
    [Parameter(Mandatory = $true)][string]$SubscriptionId,
    [Parameter(Mandatory = $true)][string]$ResourceGroupName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'KnowledgeDeployment.psm1')
Import-Module (Join-Path $PSScriptRoot 'McpDeployment.psm1')
Import-Module (Join-Path $PSScriptRoot 'HostedDeployment.psm1')
. (Join-Path $PSScriptRoot '..\provisioning-http.ps1')

function Get-AgentDefinition([hashtable]$Config, [string]$File) {
    $source = Get-Content -LiteralPath (Join-Path $PSScriptRoot "agents\$File") -Raw |
        ConvertFrom-Json -AsHashtable -Depth 100
    $name = $source.name
    $source.Remove('name')
    $source.Remove('metadata')
    $source.model = if ($File -eq 'support-agent-copilot.json') { $Config.COPILOT_MODEL_DEPLOYMENT_NAME }
        else { $Config.MODEL_DEPLOYMENT_NAME }
    $source.rai_config.rai_policy_name = $Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
    foreach ($tool in $source.tools) {
        if ($tool.type -ne 'mcp') { continue }
        switch ($tool.server_label) {
            'support-calls' {
                $tool.server_url = $Config.SUPPORT_CALLS_MCP_ENDPOINT
                $tool.project_connection_id = 'lab5-support-calls'
            }
            'knowledge-base' {
                $tool.server_url = $Config.KNOWLEDGE_BASE_MCP_ENDPOINT
                $tool.project_connection_id = 'lab5-support-knowledge'
            }
            default { throw 'Unexpected support-agent MCP server.' }
        }
        if ($tool.ContainsKey('allowed_tools') -and $tool.allowed_tools -is [array]) {
            $tool.allowed_tools = @{ tool_names = $tool.allowed_tools }
        }
    }
    return @{ name = $name; definition = $source }
}

function Assert-SupportGuardrail([hashtable]$Config) {
    $accountId = ($Config.AZURE_AI_PROJECT_RESOURCE_ID -split '/projects/')[0]
    $expectedId = "$accountId/raiPolicies/customer-support-guardrail"
    if ($Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID -cne $expectedId) {
        throw 'Lab5 guardrail is outside its Foundry account.'
    }
    $policy = Invoke-LabRequest $Config GET "https://management.azure.com$expectedId`?api-version=2026-09-01"
    if (-not $policy -or $policy.tags['bootcamp-component'] -ne 'lab5-guardrail' -or
        $policy.properties.mode -ne 'Blocking' -or $policy.properties.basePolicyName -ne 'Microsoft.DefaultV2') {
        throw 'The owned, synchronous lab5 PII guardrail is missing or differs.'
    }
    $names = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'pii-filter-names.json') -Raw | ConvertFrom-Json
    foreach ($name in $names) {
        $filters = @($policy.properties.contentFilters | Where-Object {
            $_.name -ceq $name -and $_.source -eq 'Completion' -and $_.enabled -and $_.blocking
        })
        if ($filters.Count -ne 1) { throw "Lab5 PII output control '$name' is not enabled and blocking." }
    }
}

function Get-LabVersions([hashtable]$Config, [string]$Kind, [string]$Name) {
    $after = ''
    do {
        $uri = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/$Kind/$Name/versions?api-version=v1&limit=100"
        if ($after) { $uri += "&after=$([uri]::EscapeDataString($after))" }
        $page = Invoke-LabRequest $Config GET $uri -Headers @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' } -AllowMissing
        if (-not $page) { return }
        foreach ($version in $page.data) { $version }
        if (-not $page.has_more) { return }
        if (-not $page.data.Count -or $page.data[-1].id -eq $after) { throw 'Agent version listing did not advance.' }
        $after = $page.data[-1].id
    } while ($true)
}

function Get-AgentVersions([hashtable]$Config, [string]$Name) {
    Get-LabVersions $Config 'agents' $Name
}

function Get-SupportToolboxDefinition([hashtable]$Config) {
    $definition = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'support-toolbox.json') -Raw |
        ConvertFrom-Json -AsHashtable -Depth 100
    $endpoints = @{
        'knowledge-base' = $Config.KNOWLEDGE_BASE_MCP_ENDPOINT
        'support-calls' = $Config.SUPPORT_CALLS_MCP_ENDPOINT
        'bootcamp-date-time' = $Config.DATE_TIME_MCP_ENDPOINT
    }
    foreach ($tool in $definition.tools) { $tool.server_url = $endpoints[$tool.server_label] }
    return $definition
}

function Test-SupportToolboxDefinition([hashtable]$Actual, [hashtable]$Expected) {
    $actualDefinition = $Actual.Clone()
    $expectedDefinition = $Expected.Clone()
    $actualDefinition.tools = @($actualDefinition.tools | Sort-Object server_label)
    $expectedDefinition.tools = @($expectedDefinition.tools | Sort-Object server_label)
    return Test-LabContains $actualDefinition $expectedDefinition
}

function Sync-SupportToolbox([hashtable]$Config) {
    $name = 'support-toolbox'
    $base = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/toolboxes/$name"
    $desired = Get-SupportToolboxDefinition $Config
    $matching = $null
    foreach ($version in @(Get-LabVersions $Config 'toolboxes' $name)) {
        if (-not $version.ContainsKey('metadata') -or -not $version.metadata -or
            $version.metadata['bootcamp'] -ne 'foundry-bootcamp-lab5') {
            throw 'Existing support-toolbox is not owned by lab5.'
        }
        if (Test-SupportToolboxDefinition $version $desired) { $matching = $version }
    }
    if (-not $matching) {
        $matching = Invoke-LabRequest $Config POST "$base/versions?api-version=v1" $desired
    }
    if (-not $matching -or [string]$matching.version -notmatch '^[1-9][0-9]*$') {
        throw 'Toolbox publication did not return a numeric version.'
    }
    $saved = Invoke-LabRequest $Config GET "$base/versions/$($matching.version)?api-version=v1"
    if (-not $saved -or -not (Test-SupportToolboxDefinition $saved $desired)) {
        throw 'Published toolbox configuration differs.'
    }
    $current = Invoke-LabRequest $Config GET "$base`?api-version=v1"
    if ([string]$current.default_version -ne [string]$matching.version) {
        $oldUserAgent = $env:AZURE_DEV_USER_AGENT
        try {
            $env:AZURE_DEV_USER_AGENT = 'microsoft_foundry_skill'
            $null = Invoke-LabCli azd @('ai', 'toolbox', 'publish', $name, [string]$matching.version,
                '--project-endpoint', $Config.AZURE_AI_PROJECT_ENDPOINT, '--no-prompt')
        } finally { $env:AZURE_DEV_USER_AGENT = $oldUserAgent }
    }
    return @{
        Lab5ToolboxName = $name
        Lab5ToolboxVersion = [string]$matching.version
        Lab5ToolboxMcpEndpoint = "$base/versions/$($matching.version)/mcp?api-version=v1"
    }
}

function Test-AgentDefinition([hashtable]$Actual, [hashtable]$Expected) {
    $actualDefinition = $Actual.Clone()
    $expectedDefinition = $Expected.Clone()
    foreach ($definition in @($actualDefinition, $expectedDefinition)) {
        if ($definition.ContainsKey('skills')) {
            $definition.skills = @($definition.skills | Sort-Object { $_.name }, { $_.version })
        }
    }
    return Test-LabContains $actualDefinition $expectedDefinition
}

function Find-AgentVersion([hashtable]$Config, [hashtable]$Agent) {
    $versions = @(Get-AgentVersions $Config $Agent.name)
    foreach ($version in $versions) {
        if (-not $version.ContainsKey('metadata') -or -not $version.metadata -or
            $version.metadata['bootcamp'] -ne 'foundry-bootcamp-lab5') {
            throw "Existing agent '$($Agent.name)' is not owned by lab5."
        }
        if (Test-AgentDefinition $version.definition $Agent.definition) { return $version }
    }
    return $null
}

function Sync-Skills([hashtable]$Config) {
    foreach ($name in @('servicedesk-calls', 'servicedesk-triage', 'servicedesk-policy', 'servicedesk-export-calculation')) {
        $args = @('ai', 'skill', 'show', $name, '--project-endpoint', $Config.AZURE_AI_PROJECT_ENDPOINT, '--output', 'json')
        $existing = Invoke-LabCli azd $args -AllowNotFound
        if (-not $existing) {
            $null = Invoke-LabCli azd @('ai', 'skill', 'create', $name, '--file',
                (Join-Path $PSScriptRoot "skills\$name"), '--project-endpoint',
                $Config.AZURE_AI_PROJECT_ENDPOINT, '--no-prompt')
            $existing = Invoke-LabCli azd $args
        }
        $skill = $existing | ConvertFrom-Json -AsHashtable -Depth 100
        if ([string]$skill.default_version -ne '1') {
            throw "Skill '$name' default version differs from the explicitly pinned version 1."
        }
        if (-not $Config['VERIFY_LAB5']) { continue }
        $download = Join-Path $Config.Lab5AssetRoot "skills\$name"
        $null = Invoke-LabCli azd @('ai', 'skill', 'download', $name, '--version', '1',
            '--output-dir', $download, '--project-endpoint', $Config.AZURE_AI_PROJECT_ENDPOINT, '--no-prompt')
        $expected = Join-Path $PSScriptRoot "skills\$name\SKILL.md"
        $saved = Join-Path $download 'SKILL.md'
        if (-not (Test-Path -LiteralPath $saved -PathType Leaf) -or
            (Get-FileHash -LiteralPath $saved).Hash -ne (Get-FileHash -LiteralPath $expected).Hash) {
            throw "Skill '$name' version 1 differs from the reviewed source; it was not replaced."
        }
    }
}

function Deploy-Copilot([hashtable]$Config) {
    $oldManagedHarness = $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS
    $workspace = $null
    Push-Location $PSScriptRoot
    try {
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS = 'true'
        Sync-Skills $Config
        $agent = Get-AgentDefinition $Config 'support-agent-copilot.json'
        $existing = Find-AgentVersion $Config $agent
        if ($existing) { return $existing }
        # MicroHack mounts content read-only; azd writes project-local .azure state.
        $workspace = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-lab5-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $workspace
        foreach ($asset in @('azure.yaml', 'agents', 'skills')) {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $asset) -Destination $workspace -Recurse
        }
        Set-Location -LiteralPath $workspace
        $environment = 'lab5-' + ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes($Config.AZURE_AI_PROJECT_RESOURCE_ID))).Substring(0, 12).ToLowerInvariant())
        $null = Invoke-LabCli azd @('env', 'new', $environment, '--no-prompt')
        foreach ($entry in @{
            AZURE_TENANT_ID = $Config.AZURE_TENANT_ID
            AZURE_SUBSCRIPTION_ID = $Config.AZURE_SUBSCRIPTION_ID
            AZURE_RESOURCE_GROUP = $Config.AZURE_RESOURCE_GROUP
            AZURE_LOCATION = $Config.AZURE_LOCATION
            AZURE_AI_PROJECT_ENDPOINT = $Config.AZURE_AI_PROJECT_ENDPOINT
            FOUNDRY_PROJECT_ENDPOINT = $Config.AZURE_AI_PROJECT_ENDPOINT
            USE_EXISTING_AI_PROJECT = 'true'
            AZURE_AI_PROJECT_ID = $Config.AZURE_AI_PROJECT_RESOURCE_ID
            AZURE_AI_PROJECT_RESOURCE_ID = $Config.AZURE_AI_PROJECT_RESOURCE_ID
            AZURE_AI_ACCOUNT_NAME = $Config.AZURE_AI_ACCOUNT_NAME
            AZURE_AI_PROJECT_NAME = $Config.AZURE_AI_PROJECT_NAME
            COPILOT_MODEL_DEPLOYMENT_NAME = $Config.COPILOT_MODEL_DEPLOYMENT_NAME
            CALCULATOR_MODEL_DEPLOYMENT_NAME = $Config.COPILOT_MODEL_DEPLOYMENT_NAME
            AZURE_AI_MODEL_DEPLOYMENT_NAME = $Config.COPILOT_MODEL_DEPLOYMENT_NAME
            KNOWLEDGE_BASE_MCP_ENDPOINT = $Config.KNOWLEDGE_BASE_MCP_ENDPOINT
            SUPPORT_CALLS_MCP_ENDPOINT = $Config.SUPPORT_CALLS_MCP_ENDPOINT
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = $Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
        }.GetEnumerator()) {
            $null = Invoke-LabCli azd @('env', 'set', $entry.Key, [string]$entry.Value, '-e', $environment)
        }
        $null = Invoke-LabCli azd @('deploy', 'lab5-support-agent-copilot', '--no-prompt', '-e', $environment)
        $saved = Find-AgentVersion $Config $agent
        if (-not $saved -or $saved.status -ne 'active') { throw 'Published Copilot harness, tools or skill pins differ.' }
        return $saved
    } finally {
        Pop-Location
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS = $oldManagedHarness
        # azd extension processes can briefly hold the directory after azd exits (Windows).
        # Cleanup must not fail or mask the publication result.
        for ($attempt = 1; $workspace -and $attempt -le 5 -and (Test-Path -LiteralPath $workspace); $attempt++) {
            try {
                Remove-Item -LiteralPath $workspace -Recurse -Force -ErrorAction Stop
            } catch {
                if ($attempt -eq 5) {
                    Write-Warning "Could not remove temporary azd workspace '$workspace': $($_.Exception.Message)"
                } else {
                    Start-Sleep -Seconds 2
                }
            }
        }
    }
}

function Test-Lab5Runtime([hashtable]$Config, [object[]]$Records) {
    if ($Config['VERIFY_LAB5']) {
        Test-LabKnowledgeBase $Config
        Test-LabKnowledgeMcp $Config
    }
    $key = Get-LabMcpKey $Config
    $headers = @{ 'x-functions-key' = $key; Accept = 'application/json, text/event-stream' }
    $initialized = Invoke-LabMcpRpc $Config $headers initialize @{
        protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'lab5-seed-verification'; version = '1' }
    } 1
    $headers['MCP-Protocol-Version'] = $initialized.protocolVersion
    # Always seed (#98); the full per-record read-back stays opt-in.
    Invoke-LabCallSeed $Config $headers $Records
    if ($Config['VERIFY_LAB5']) { Test-LabCallSeed $Config $headers $Records }
}

function Sync-Lab5EvaluationDataset([hashtable]$Config) {
    $path = Join-Path $Config.Lab5AssetRoot 'support-golden-v2.jsonl'
    $bytes = [IO.File]::ReadAllBytes($path)
    $rows = @(Get-Content -LiteralPath $path | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
    if (-not $rows.Count -or @($rows.id | Sort-Object -Unique).Count -ne $rows.Count) {
        throw 'Lab5 evaluation dataset requires nonempty, uniquely identified rows.'
    }
    foreach ($row in $rows) {
        foreach ($field in @('id', 'query', 'context', 'ground_truth')) {
            if (-not $row.ContainsKey($field) -or $row[$field] -isnot [string] -or
                [string]::IsNullOrWhiteSpace($row[$field])) {
                throw "Lab5 evaluation dataset has a missing or empty '$field' field."
            }
        }
    }
    $blobUri = "$($Config.AZURE_KNOWLEDGE_STORAGE_ENDPOINT)lab5-evaluations/support-golden-v2.jsonl"
    $definition = @{
        type = 'uri_file'; dataUri = $blobUri; connectionName = 'lab5-evals-storage'
        tags = @{
            bootcamp = 'foundry-bootcamp-lab5'
            sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
    }
    $uri = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/datasets/lab5-support-golden-v2/versions/1?api-version=v1"
    $existing = Invoke-LabRequest $Config GET $uri -AllowMissing
    if ($existing -and -not (Test-LabContains $existing $definition)) {
        throw 'Lab5 evaluation dataset lab5-support-golden-v2/1 differs; publish a new version instead of overwriting it.'
    }
    Publish-ProvisioningBlob $blobUri $bytes 'application/jsonl; charset=utf-8'
    if (-not $existing) { $null = Invoke-LabRequest $Config PATCH $uri $definition }
    return @{ Lab5EvaluationDatasetName = 'lab5-support-golden-v2'; Lab5EvaluationDatasetVersion = '1' }
}

function Get-Lab5EvaluationRule([hashtable]$Config, [string]$Uri, [hashtable]$Headers) {
    try { return Invoke-LabRequest $Config GET $Uri -Headers $Headers -AllowMissing }
    catch {
        # The preview service also reports a missing rule as HTTP 400.
        if ($_.Exception.Message -notmatch 'HTTP 400\b' -or
            $_.Exception.Message -notmatch '"code"\s*:\s*"EvaluationRuleRequestNotFound"') { throw }
        return $null
    }
}

function Sync-Lab5Evaluations([hashtable]$Config) {
    $headers = @{ 'Foundry-Features' = 'Evaluations=V1Preview' }
    $endpoint = $Config.AZURE_AI_PROJECT_ENDPOINT
    $owner = 'foundry-bootcamp-lab5'
    $description = "Managed by $owner deployment."
    $accountId = ($Config.AZURE_AI_PROJECT_RESOURCE_ID -split '/projects/')[0]
    $judge = Invoke-LabRequest $Config GET (
        "https://management.azure.com$accountId/deployments/$($Config.JUDGE_MODEL_DEPLOYMENT_NAME)?api-version=2025-06-01")
    if (-not $judge -or $judge.properties.provisioningState -ne 'Succeeded') {
        throw 'Lab5 continuous evaluation requires the deployed judge model.'
    }
    $criteria = @(
        foreach ($name in @('coherence', 'fluency')) {
            $catalog = Invoke-LabRequest $Config GET (
                "$endpoint/evaluators/builtin.$name/versions?api-version=v1&type=builtin&limit=1") -Headers $headers
            if (-not $catalog -or -not $catalog.value.Count) {
                throw "Lab5 evaluator 'builtin.$name' is unavailable."
            }
            @{
                type = 'azure_ai_evaluator'; name = $name; evaluator_name = "builtin.$name"
                initialization_parameters = @{ deployment_name = $Config.JUDGE_MODEL_DEPLOYMENT_NAME }
                data_mapping = @{ query = '{{item.query}}'; response = '{{item.response}}' }
            }
        }
    )
    $values = @{
        Lab5EvaluationJudgeDeploymentName = $Config.JUDGE_MODEL_DEPLOYMENT_NAME
        Lab5CopilotEvaluationStatus = 'NotSupportedManagedHarness'
    }
    foreach ($agent in @(
        @{ Name = 'lab5-support-agent'; Prefix = 'Lab5Support' }
    )) {
        $ruleId = "$($agent.Name)-continuous"
        $ruleUrl = "$endpoint/evaluationrules/$ruleId`?api-version=v1"
        $rule = Get-Lab5EvaluationRule $Config $ruleUrl $headers
        if ($rule -and $rule['description'] -cne $description) {
            throw "Existing evaluation rule '$ruleId' is not owned by lab5."
        }
        $desiredEval = @{
            name = "$($agent.Name) continuous evaluation"
            metadata = @{ bootcamp = $owner; agent_name = $agent.Name }
            data_source_config = @{ type = 'azure_ai_source'; scenario = 'responses' }
            testing_criteria = $criteria
        }
        $evaluation = $null
        if ($rule) {
            $evalId = [uri]::EscapeDataString([string]$rule.action.evalId)
            $evaluation = Invoke-LabRequest $Config GET "$endpoint/openai/evals/$evalId`?api-version=v1" `
                -Headers $headers
            if (-not $evaluation -or -not (Test-LabContains $evaluation.metadata $desiredEval.metadata)) {
                throw "Existing evaluation for '$($agent.Name)' is not owned by lab5."
            }
        }
        if (-not $evaluation -or -not (Test-LabContains $evaluation $desiredEval)) {
            # Preserve prior evaluation results when the deployed criteria change.
            $evaluation = Invoke-LabRequest $Config POST "$endpoint/openai/evals?api-version=v1" `
                $desiredEval -Headers $headers
        }
        if (-not $evaluation -or -not $evaluation['id'] -or
            -not (Test-LabContains $evaluation $desiredEval)) {
            throw "Published evaluation for '$($agent.Name)' differs."
        }
        $desiredRule = @{
            displayName = "$($agent.Name) continuous evaluation"; description = $description
            action = @{
                type = 'continuousEvaluation'; evalId = $evaluation.id
                samplingRate = 100; maxHourlyRuns = 2
            }
            eventType = 'responseCompleted'; filter = @{ agentName = $agent.Name }; enabled = $true
        }
        if (-not $rule -or -not (Test-LabContains $rule $desiredRule)) {
            $null = Invoke-LabRequest $Config PUT $ruleUrl $desiredRule -Headers $headers
        }
        $deadline = (Get-Date).AddMinutes(5)
        do {
            $saved = Get-Lab5EvaluationRule $Config $ruleUrl $headers
            if ($saved -and $saved['provisioningStatus'] -notin @('Creating', 'Updating')) { break }
            if ((Get-Date) -ge $deadline) { throw "Evaluation rule '$ruleId' did not finish provisioning." }
            Start-Sleep -Seconds 5
        } while ($true)
        if (-not (Test-LabContains $saved $desiredRule) -or $saved['provisioningStatus'] -eq 'Failed') {
            throw "Continuous evaluation rule '$ruleId' is not enabled with the deployed settings."
        }
        $values["$($agent.Prefix)EvaluationId"] = $evaluation.id
        $values["$($agent.Prefix)EvaluationRuleId"] = $ruleId
        Write-Host "Continuous evaluation enabled for $($agent.Name): coherence + fluency, 100% sampling, at most 2 runs/hour."
    }
    Write-Host 'Copilot managed harness: evaluation rules are not supported; traffic, traces, monitoring and costs remain available.'
    return $values
}

$context = Get-AzContext
$config = @{
    AZURE_TENANT_ID = $context.Tenant.Id; AZURE_SUBSCRIPTION_ID = $SubscriptionId
    AZURE_RESOURCE_GROUP = $ResourceGroupName; AZURE_LOCATION = $Outputs.Region
    AZURE_AI_ACCOUNT_NAME = $Outputs.FoundryAccountName
    AZURE_AI_PROJECT_NAME = ($Outputs.Lab5ProjectResourceId -split '/')[-1]
    AZURE_AI_PROJECT_ENDPOINT = $Outputs.Lab5ProjectEndpoint
    AZURE_AI_PROJECT_RESOURCE_ID = $Outputs.Lab5ProjectResourceId
    AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID = $Outputs.StorageAccountResourceId
    AZURE_KNOWLEDGE_STORAGE_ENDPOINT = "https://$($Outputs.StorageAccountName).blob.core.windows.net/"
    AZURE_SEARCH_ENDPOINT = $Outputs.SearchEndpoint
    SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID = $Outputs.Lab5FunctionAppResourceId
    SUPPORT_CALLS_MCP_ENDPOINT = $Outputs.Lab5CallsMcpEndpoint
    DATE_TIME_MCP_ENDPOINT = $Outputs.McpServerUrl
    CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = $Outputs.Lab5GuardrailResourceId
    MODEL_DEPLOYMENT_NAME = $Outputs.ChatDeploymentName
    COPILOT_MODEL_DEPLOYMENT_NAME = $Outputs.ChatDeploymentName
    JUDGE_MODEL_DEPLOYMENT_NAME = $Outputs.JudgeDeploymentName
    EMBEDDING_MODEL_DEPLOYMENT_NAME = $Outputs.EmbeddingDeploymentName
    KNOWLEDGE_PUBLIC_ACCESS_APPROVED = 'true'
    VERIFY_LAB5 = $env:BOOTCAMP_VERIFY_LAB5 -ceq 'true'
}
Assert-LabScope $config
Assert-SupportGuardrail $config
Sync-LabCostControls -ProjectResourceId $config.AZURE_AI_PROJECT_RESOURCE_ID -BestEffort
$work = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-lab5-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $work
try {
    $archivePath = Join-Path $PSScriptRoot '..\dataset\lab5-assets-v1.zip'
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        foreach ($entry in $archive.Entries) {
            if ($entry.FullName -notmatch '^(knowledge-documents/|call-records/|support-golden-v2\.jsonl$)' -or
                $entry.FullName -match '(^|/)\.\.(/|$)|\\|^/') { throw 'Lab5 archive has an unexpected path.' }
        }
    } finally { $archive.Dispose() }
    [IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $work)
    $config.Lab5AssetRoot = $work
    $datasetValues = Sync-Lab5EvaluationDataset $config
    $records = @(Get-Content -LiteralPath (Join-Path $work 'call-records\seed.json') -Raw | ConvertFrom-Json -AsHashtable)
    Publish-ProvisioningBlob "$($config.AZURE_KNOWLEDGE_STORAGE_ENDPOINT)lab5-call-records/seed.json" `
        ([IO.File]::ReadAllBytes((Join-Path $work 'call-records\seed.json'))) 'application/json; charset=utf-8'
    Sync-LabKnowledgeBase $config

    $packageRoot = Join-Path $work 'function'
    $null = New-Item -ItemType Directory -Path $packageRoot
    foreach ($name in @('function_app.py', 'call_store.py', 'host.json', 'requirements.txt')) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot "support-calls\$name") -Destination (Join-Path $packageRoot $name)
    }
    Copy-Item -LiteralPath (Join-Path $work 'call-records\seed.json') -Destination (Join-Path $packageRoot 'seed.json')
    $manifest = @(Get-ChildItem -LiteralPath $packageRoot -File | Sort-Object Name |
        ForEach-Object { "$($_.Name):$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n"
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($manifest)))
    $app = Invoke-LabRequest $config GET "https://management.azure.com$($config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID)?api-version=2024-11-01"
    if ($app.tags['bootcamp-package-sha256'] -ne $hash) {
        $zip = Join-Path $work 'support-calls.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($packageRoot, $zip)
        Publish-LabFunction $config $zip
    }
    Sync-LabMcpConnection $config
    $toolboxValues = Sync-SupportToolbox $config
    Test-Lab5Runtime $config $records
    $null = Update-AzTag -ResourceId $config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID `
        -Tag @{ 'bootcamp-package-sha256' = $hash } -Operation Merge

    $agent = Get-AgentDefinition $config 'support-agent.json'
    $support = Find-AgentVersion $config $agent
    if (-not $support) {
        $support = Invoke-LabRequest $config POST "$($config.AZURE_AI_PROJECT_ENDPOINT)/agents/$($agent.name)/versions?api-version=v1" @{
            definition = $agent.definition; metadata = @{ bootcamp = 'foundry-bootcamp-lab5' }
        }
    }
    if (-not (Test-AgentDefinition $support.definition $agent.definition) -or $support.status -ne 'active') {
        throw 'Published support-agent definition differs.'
    }
    $copilot = Deploy-Copilot $config
    $hostedValues = Deploy-HostedCopilot $config
    $evaluationValues = Sync-Lab5Evaluations $config
    $result = @{
        Lab5ProjectEndpoint = $Outputs.Lab5ProjectEndpoint
        Lab5SupportAgentName = 'lab5-support-agent'; Lab5SupportAgentVersion = [string]$support.version
        Lab5CopilotAgentName = 'lab5-support-agent-copilot'; Lab5CopilotAgentVersion = [string]$copilot.version
        Lab5CopilotChatDeploymentName = $config.COPILOT_MODEL_DEPLOYMENT_NAME
        Lab5KnowledgeBaseName = $config.KNOWLEDGE_BASE_NAME
        Lab5KnowledgeMcpEndpoint = $config.KNOWLEDGE_BASE_MCP_ENDPOINT
        Lab5KbIndexName = $config.SUPPORT_KB_INDEX_NAME; Lab5PolicyIndexName = $config.SUPPORT_POLICY_INDEX_NAME
        Lab5CallsMcpEndpoint = $Outputs.Lab5CallsMcpEndpoint
        Lab5DateTimeMcpEndpoint = $config.DATE_TIME_MCP_ENDPOINT
        Lab5GuardrailResourceId = $config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
        Lab5FunctionAppName = $Outputs.Lab5FunctionAppName
    }
    foreach ($name in $datasetValues.Keys) { $result[$name] = $datasetValues[$name] }
    foreach ($name in $evaluationValues.Keys) { $result[$name] = $evaluationValues[$name] }
    foreach ($name in $toolboxValues.Keys) { $result[$name] = $toolboxValues[$name] }
    foreach ($name in $hostedValues.Keys) { $result[$name] = $hostedValues[$name] }
    return $result
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
