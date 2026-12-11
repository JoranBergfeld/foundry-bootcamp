BeforeAll {
    $script:Lab5Root = Join-Path $PSScriptRoot '..\..\labautomation\lab5'
    Import-Module (Join-Path $script:Lab5Root 'Lab5Deployment.psm1')
    Import-Module (Join-Path $script:Lab5Root 'KnowledgeDeployment.psm1')
    Import-Module (Join-Path $script:Lab5Root 'McpDeployment.psm1')
    function Publish-ProvisioningBlob { param($Uri, $Bytes, $ContentType) }
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $script:Lab5Root 'provision-lab5.ps1'), [ref]$tokens, [ref]$errors)
    $initialization = [Collections.Generic.List[string]]::new()
    foreach ($statement in $ast.EndBlock.Statements) {
        if ($statement.Extent.Text -match '^\$context = Get-AzContext') {
            $initialization.Add($statement.Extent.Text)
        } elseif ($initialization.Count) {
            if ($statement -is [Management.Automation.Language.TryStatementAst]) { break }
            $initialization.Add($statement.Extent.Text)
        }
    }
    $script:Lab5Initialization = [scriptblock]::Create($initialization -join "`n")
    function Get-AzContext {}
    $functions = @($ast.EndBlock.Statements |
        Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] })
    $helperPath = Join-Path $TestDrive 'lab5-helper-functions.ps1'
    Set-Content -LiteralPath $helperPath -Value ($functions.Extent.Text -join "`n")
    . $helperPath
    Copy-Item -LiteralPath (Join-Path $script:Lab5Root 'agents') -Destination (Join-Path $TestDrive 'agents') -Recurse
    Copy-Item -LiteralPath (Join-Path $script:Lab5Root 'pii-filter-names.json') -Destination $TestDrive
    Copy-Item -LiteralPath (Join-Path $script:Lab5Root 'support-toolbox.json') -Destination $TestDrive
    Copy-Item -LiteralPath (Join-Path $script:Lab5Root 'azure.yaml') -Destination $TestDrive
    Copy-Item -LiteralPath (Join-Path $script:Lab5Root 'skills') -Destination $TestDrive -Recurse
}

Describe 'Lab5 deployment output wiring' {
    It 'uses the supplied project for configuration and account-wide cost controls without old topology outputs' {
        $SubscriptionId = 'sub'
        $ResourceGroupName = 'participant'
        $projectName = 'support-' + [guid]::NewGuid().ToString('N')
        $Outputs = @{}
        foreach ($name in @('Region', 'FoundryAccountName', 'StorageAccountResourceId', 'StorageAccountName',
            'SearchEndpoint', 'Lab5FunctionAppResourceId', 'Lab5CallsMcpEndpoint', 'McpServerUrl',
            'Lab5GuardrailResourceId', 'ChatDeploymentName', 'Lab5CopilotChatDeploymentName',
            'JudgeDeploymentName', 'EmbeddingDeploymentName')) {
            $Outputs[$name] = 'existing-resource'
        }
        $Outputs.Lab5ProjectResourceId = "/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/shared/projects/$projectName"
        $Outputs.Lab5ProjectEndpoint = "https://foundry.example/api/projects/$projectName"
        $Outputs.ChatDeploymentName = 'existing-shared-chat'
        $Outputs.Lab5CopilotChatDeploymentName = 'obsolete-copilot-deployment'
        Mock Get-AzContext { @{ Tenant = @{ Id = 'tenant' } } }
        Mock Assert-LabScope {}
        Mock Assert-SupportGuardrail {}
        Mock Sync-LabCostControls {}
        Mock New-Item {}

        . $script:Lab5Initialization

        $config.AZURE_AI_PROJECT_NAME | Should -Be $projectName
        $config.AZURE_AI_PROJECT_RESOURCE_ID | Should -Be $Outputs.Lab5ProjectResourceId
        $config.COPILOT_MODEL_DEPLOYMENT_NAME | Should -Be $Outputs.ChatDeploymentName
        $config.MODEL_DEPLOYMENT_NAME | Should -Be $Outputs.ChatDeploymentName
        Should -Invoke Sync-LabCostControls -Times 1 -Exactly -ParameterFilter {
            @($ProjectResourceId).Count -eq 1 -and $ProjectResourceId -eq $Outputs.Lab5ProjectResourceId -and $BestEffort
        }
        $work | Should -Not -BeNullOrEmpty
        Should -Invoke New-Item -Times 1 -Exactly -ParameterFilter { $ItemType -eq 'Directory' -and $Path -eq $work }
    }
}

Describe 'Fail-closed guardrail attachment' {
    BeforeEach {
        $script:GuardrailConfig = @{
            AZURE_AI_PROJECT_RESOURCE_ID = '/owned/account/projects/lab5'
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/owned/account/raiPolicies/customer-support-guardrail'
        }
        Mock Invoke-LabRequest {
            @{
                tags = @{ 'bootcamp-component' = 'lab5-guardrail' }
                properties = @{
                    mode = 'Blocking'; basePolicyName = 'Microsoft.DefaultV2'
                    contentFilters = @((Get-Content (Join-Path $script:Lab5Root 'pii-filter-names.json') -Raw |
                        ConvertFrom-Json) | ForEach-Object {
                        @{ name = $_; source = 'Completion'; enabled = $true; blocking = $true }
                    })
                }
            }
        }
    }

    It 'checks all requested output controls before creating either agent' {
        { Assert-SupportGuardrail $script:GuardrailConfig } | Should -Not -Throw
    }

    It 'refuses a missing policy instead of relying on a fail-open agent API' {
        Mock Invoke-LabRequest { $null }
        { Assert-SupportGuardrail $script:GuardrailConfig } | Should -Throw '*missing or differs*'
    }

    It 'refuses a policy outside the lab5 account without making a request' {
        $script:GuardrailConfig.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/another/account/raiPolicies/customer-support-guardrail'
        { Assert-SupportGuardrail $script:GuardrailConfig } | Should -Throw '*outside*'
        Should -Invoke Invoke-LabRequest -Times 0
    }
}

Describe 'Direct support and knowledge MCP tools' {
    BeforeEach {
        $script:AgentConfig = @{
            KNOWLEDGE_BASE_MCP_ENDPOINT = 'https://search.example/mcp'
            SUPPORT_CALLS_MCP_ENDPOINT = 'https://calls.example/mcp'
            MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
            COPILOT_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/owned/account/raiPolicies/customer-support-guardrail'
        }
    }

    It 'attaches <File> directly while preserving arithmetic and write approval' -ForEach @(
        @{ File = 'support-agent.json' }
        @{ File = 'support-agent-copilot.json' }
    ) {
        $agent = Get-AgentDefinition $script:AgentConfig $File
        @($agent.definition.tools | Where-Object type -eq 'code_interpreter').Count | Should -Be 1
        $mcp = @($agent.definition.tools | Where-Object type -eq 'mcp')
        $mcp.Count | Should -Be 2
        $mcp[0].server_label | Should -Be 'support-calls'
        $mcp[0].server_url | Should -Be $script:AgentConfig.SUPPORT_CALLS_MCP_ENDPOINT
        $mcp[0].project_connection_id | Should -Be 'lab5-support-calls'
        $mcp[0].require_approval.always.tool_names | Should -Be @('create_call', 'update_call', 'delete_call')
        $mcp[0].require_approval.never.tool_names |
            Should -Be @('list_calls', 'get_call', 'list_calls_by_status', 'count_calls_by_status')
        $mcp[1].server_label | Should -Be 'knowledge-base'
        $mcp[1].server_url | Should -Be $script:AgentConfig.KNOWLEDGE_BASE_MCP_ENDPOINT
        $mcp[1].project_connection_id | Should -Be 'lab5-support-knowledge'
        $mcp[1].allowed_tools.tool_names | Should -Be @('knowledge_base_retrieve')
        $mcp[1].require_approval | Should -Be 'never'
        $agent.definition.rai_config.rai_policy_name |
            Should -Be '/owned/account/raiPolicies/customer-support-guardrail'
    }

    It 'uses the shared chat deployment for support and Copilot' {
        (Get-AgentDefinition $script:AgentConfig 'support-agent.json').definition.model | Should -Be 'bootcamp-chat'
        (Get-AgentDefinition $script:AgentConfig 'support-agent-copilot.json').definition.model |
            Should -Be 'bootcamp-chat'
    }
}

Describe 'Unused support toolbox' {
    BeforeEach {
        $script:ToolboxConfig = @{
            AZURE_AI_PROJECT_ENDPOINT = 'https://foundry.example/project'
            KNOWLEDGE_BASE_MCP_ENDPOINT = 'https://search.example/mcp'
            SUPPORT_CALLS_MCP_ENDPOINT = 'https://calls.example/mcp'
            DATE_TIME_MCP_ENDPOINT = 'https://clock.example/mcp'
            MODEL_DEPLOYMENT_NAME = 'chat'
            COPILOT_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/owned/account/raiPolicies/customer-support-guardrail'
        }
        Mock Get-LabVersions { if ($Config.ContainsKey('TestSaved')) { $Config.TestSaved } }
        Mock Invoke-LabMcpRpc { throw 'Unexpected live MCP call.' }
        Mock Invoke-LabRequest {
            if ($Method -eq 'POST') {
                $Config.TestSaved = $Definition.Clone()
                $Config.TestSaved.version = '1'
                return $Config.TestSaved
            }
            if ($Uri -match '/versions/1\?') { return $Config.TestSaved }
            return @{ default_version = '1' }
        }
        Mock Invoke-LabCli {}
    }

    It 'creates three authenticated MCP tools once and leaves both agents on direct tools' {
        $result = Sync-SupportToolbox $script:ToolboxConfig
        $script:ToolboxConfig.TestSaved.tools = @($script:ToolboxConfig.TestSaved.tools |
            Sort-Object server_label -Descending)
        Sync-SupportToolbox $script:ToolboxConfig
        $result.Lab5ToolboxName | Should -Be 'support-toolbox'
        $result.Lab5ToolboxMcpEndpoint | Should -Match '/toolboxes/support-toolbox/versions/1/mcp'
        $tools = $script:ToolboxConfig.TestSaved.tools
        $tools.Count | Should -Be 3
        ($tools | Where-Object server_label -eq 'knowledge-base').server_url | Should -Be 'https://search.example/mcp'
        ($tools | Where-Object server_label -eq 'support-calls').server_url | Should -Be 'https://calls.example/mcp'
        ($tools | Where-Object server_label -eq 'bootcamp-date-time').server_url | Should -Be 'https://clock.example/mcp'
        ($tools | Where-Object server_label -eq 'bootcamp-date-time').project_connection_id | Should -Be 'lab5-bootcamp-date-time'
        ($tools | Where-Object server_label -eq 'support-calls').require_approval.always.tool_names |
            Should -Be @('create_call', 'update_call', 'delete_call')
        foreach ($file in @('support-agent.json', 'support-agent-copilot.json')) {
            $agent = Get-AgentDefinition $script:ToolboxConfig $file
            $agent.definition.tools.server_label | Should -Not -Contain 'support-toolbox'
            @($agent.definition.tools | Where-Object type -eq 'mcp').Count | Should -Be 2
        }
        Should -Invoke Invoke-LabRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' }
        Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -eq 'PUT' -or $Uri -like '*mcp*' }
        Should -Invoke Invoke-LabMcpRpc -Times 0
        Should -Invoke Invoke-LabCli -Times 0
    }

    It 'rejects an unowned toolbox without publishing' {
        Mock Get-LabVersions { @{ metadata = @{ bootcamp = 'someone-else' }; version = '1' } }
        { Sync-SupportToolbox $script:ToolboxConfig } | Should -Throw '*not owned*'
        Should -Invoke Invoke-LabRequest -Times 0
        Should -Invoke Invoke-LabCli -Times 0
    }

    It 'rejects a toolbox whose saved write approvals differ' {
        Mock Invoke-LabRequest {
            if ($Method -eq 'POST') { return @{ version = '1' } }
            $saved = Get-SupportToolboxDefinition $Config
            ($saved.tools | Where-Object server_label -eq 'support-calls').require_approval = 'never'
            return $saved
        }
        { Sync-SupportToolbox $script:ToolboxConfig } | Should -Throw '*configuration differs*'
        Should -Invoke Invoke-LabCli -Times 0
    }

    It 'publishes the saved toolbox default without attaching or invoking it' {
        Mock Invoke-LabRequest {
            if ($Method -eq 'POST') {
                $Config.TestSaved = $Definition.Clone()
                $Config.TestSaved.version = '1'
                return $Config.TestSaved
            }
            if ($Uri -match '/versions/1\?') { return $Config.TestSaved }
            return @{ default_version = '2' }
        }
        Sync-SupportToolbox $script:ToolboxConfig
        Should -Invoke Invoke-LabCli -Times 1 -Exactly -ParameterFilter {
            ($Arguments[0..4] -join ' ') -eq 'ai toolbox publish support-toolbox 1'
        }
        Should -Invoke Invoke-LabMcpRpc -Times 0
    }
}

    Describe 'Entra-authenticated Function publication' {
        BeforeEach {
            $script:Package = Join-Path $TestDrive 'function.zip'
            [IO.File]::WriteAllBytes($script:Package, [byte[]](1, 2, 3))
            Mock Assert-LabScope -ModuleName Lab5Deployment {}
            Mock Invoke-LabRequest -ModuleName Lab5Deployment {
                @{ tags = @{ 'bootcamp-component' = 'lab5-support-calls' }
                    properties = @{ enabledHostNames = @('lab.scm.azurewebsites.net') } }
            }
            Mock Invoke-ProvisioningRequest -ModuleName Lab5Deployment {
                if ($Method -eq 'POST') { return @{ StatusCode = 202; Content = 'deployment-1' } }
                @{ StatusCode = 200; Content = '{"status":4}' }
            }
        }

        It 'uses Entra and remote build without retrieving SCM publishing credentials' {
            Publish-LabFunction @{ SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID = '/owned/function' } $script:Package
            Should -Invoke Invoke-ProvisioningRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'https://lab.scm.azurewebsites.net/api/publish?remoteBuild=true' -and
                $ResourceUrl -eq 'https://management.azure.com/' -and $ContentType -eq 'application/zip'
            }
            Should -Invoke Invoke-ProvisioningRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and $Uri -eq 'https://lab.scm.azurewebsites.net/api/deployments/deployment-1'
            }
        }

        It 'does not report a failed remote build as deployed' {
            Mock Invoke-ProvisioningRequest -ModuleName Lab5Deployment {
                if ($Method -eq 'POST') { return @{ StatusCode = 202; Content = 'deployment-1' } }
                @{ StatusCode = 200; Content = '{"status":3}' }
            }
            { Publish-LabFunction @{ SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID = '/owned/function' } $script:Package } |
                Should -Throw '*remote build failed*'
        }
    }

Describe 'Deployment checks are opt-in' {
    BeforeEach {
        Mock Test-LabKnowledgeBase {}
        Mock Test-LabKnowledgeMcp {}
        Mock Get-LabMcpKey { 'test-key' }
        Mock Invoke-LabMcpRpc { @{ protocolVersion = '2025-03-26' } }
        Mock Test-LabCallSeed {}
        Mock Invoke-LabCallSeed {}
    }

    It 'only triggers the support-call seed during a standard deployment (#98)' {
        Test-Lab5Runtime @{} @(@{ customer_id = 'demo-alex'; call_id = 'CALL-1001' })
        Should -Invoke Invoke-LabCallSeed -Times 1 -Exactly
        foreach ($command in @('Test-LabKnowledgeBase', 'Test-LabKnowledgeMcp', 'Test-LabCallSeed')) {
            Should -Invoke $command -Times 0
        }
    }

    It 'runs the slower runtime checks only when explicitly requested' {
        Test-Lab5Runtime @{ VERIFY_LAB5 = $true } @()
        Should -Invoke Test-LabKnowledgeBase -Times 1 -Exactly
        Should -Invoke Test-LabKnowledgeMcp -Times 1 -Exactly
        Should -Invoke Invoke-LabCallSeed -Times 1 -Exactly
        Should -Invoke Test-LabCallSeed -Times 1 -Exactly
    }

    It 'retries the seed trigger through a cold start, then fails loudly' {
        $records = @(@{ customer_id = 'demo-alex'; call_id = 'CALL-1001' })
        $script:SeedCalls = 0
        Mock Invoke-LabMcpRpc -ModuleName McpDeployment {
            $script:SeedCalls++
            if ($script:SeedCalls -lt 2) { throw 'HTTP 503' }
            @{ content = @() }
        }
        Mock Start-Sleep -ModuleName McpDeployment {}
        & (Get-Module McpDeployment) { param($r) Invoke-LabCallSeed @{} @{} $r } $records
        $script:SeedCalls | Should -Be 2

        Mock Invoke-LabMcpRpc -ModuleName McpDeployment { throw 'HTTP 503' }
        { & (Get-Module McpDeployment) { param($r) Invoke-LabCallSeed @{} @{} $r } $records } |
            Should -Throw '*seed trigger failed*'
    }

    It 'reuses pinned skills without downloading their content by default' {
        Mock Invoke-LabCli { '{"default_version":"1"}' }
        Sync-Skills @{}
        Should -Invoke Invoke-LabCli -Times 0 -ParameterFilter {
            $Arguments[2] -in 'download', 'create', 'update', 'delete'
        }
    }

    It 'publishes the new call workflow before attaching it and reuses existing specialist skills' {
        $script:CallsSkillCreated = $false
        Mock Invoke-LabCli {
            if ($Arguments[2] -eq 'create') {
                $script:CallsSkillCreated = $true
                return ''
            }
            if ($Arguments[3] -eq 'servicedesk-calls' -and -not $script:CallsSkillCreated) { return $null }
            return '{"default_version":"1"}'
        }
        Sync-Skills @{ AZURE_AI_PROJECT_ENDPOINT = 'https://foundry.example/project' }
        Should -Invoke Invoke-LabCli -Times 1 -Exactly -ParameterFilter {
            $Arguments[2] -eq 'create' -and $Arguments[3] -eq 'servicedesk-calls' -and
            (Test-Path -LiteralPath (Join-Path $Arguments[5] 'SKILL.md'))
        }
        Should -Invoke Invoke-LabCli -Times 0 -ParameterFilter {
            $Arguments[2] -in 'update', 'delete' -or
            ($Arguments[2] -eq 'create' -and $Arguments[3] -ne 'servicedesk-calls')
        }
        $agent = Get-AgentDefinition @{
            MODEL_DEPLOYMENT_NAME = 'chat'; COPILOT_MODEL_DEPLOYMENT_NAME = 'copilot-chat'
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/owned/guardrail'
            SUPPORT_CALLS_MCP_ENDPOINT = 'https://calls.example/mcp'
            KNOWLEDGE_BASE_MCP_ENDPOINT = 'https://knowledge.example/mcp'
        } 'support-agent-copilot.json'
        @($agent.definition.skills | Where-Object name -eq 'servicedesk-calls').version | Should -Be '1'
    }

    It 'does not reuse a Copilot version missing the call workflow' {
        $agent = @{ name = 'lab5-support-agent-copilot'; definition = @{
            skills = @(@{ name = 'servicedesk-calls'; version = '1' })
        } }
        Mock Get-AgentVersions { @{
            version = '1'; metadata = @{ bootcamp = 'foundry-bootcamp-lab5' }
            definition = @{ skills = @(@{ name = 'servicedesk-triage'; version = '1' }) }
        } }
        Find-AgentVersion @{} $agent | Should -BeNullOrEmpty
    }
}

Describe 'MCP connection deployment' {
    BeforeEach {
        Mock Assert-LabScope -ModuleName McpDeployment {}
        Mock Get-LabMcpKey -ModuleName McpDeployment { 'test-key' }
        Mock Test-LabMcp -ModuleName McpDeployment {}
        Mock Invoke-LabRequest -ModuleName McpDeployment {}
    }

    It 'configures authentication while schema verification is <Verify>' -ForEach @(
        @{ Verify = $false }
        @{ Verify = $true }
    ) {
        Sync-LabMcpConnection @{
            AZURE_AI_PROJECT_RESOURCE_ID = '/project'
            SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID = '/function'
            SUPPORT_CALLS_MCP_ENDPOINT = 'https://function.example/mcp'
            VERIFY_LAB5 = $Verify
        }
        Should -Invoke Test-LabMcp -ModuleName McpDeployment -Times ([int]$Verify) -Exactly
        Should -Invoke Invoke-LabRequest -ModuleName McpDeployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $Definition.properties.credentials.keys['x-functions-key'] -eq 'test-key'
        }
    }
}

Describe 'Asynchronous knowledge provisioning' {
    BeforeEach {
        Mock Sync-LabDocuments -ModuleName KnowledgeDeployment {
            @{ documents = @(); changed = @{}; modified = @{
                'lab5-knowledge-kb' = [DateTimeOffset]::UtcNow.AddMinutes(-2)
                'lab5-knowledge-policies' = [DateTimeOffset]::UtcNow.AddMinutes(-2)
            } }
        }
        Mock Wait-LabKnowledgeSource -ModuleName KnowledgeDeployment { throw 'Unexpected ingestion wait.' }
        Mock Invoke-LabRequest -ModuleName KnowledgeDeployment {
            if ($Uri -match '/knowledgesources/([^/?]+)/status') {
                return @{ lastSynchronizationState = @{
                    endTime = [DateTimeOffset]::UtcNow; status = 'success'; itemsUpdatesFailed = 0
                } }
            }
            if ($Uri -match '/knowledgesources/([^/?]+)\?') {
                $name = $Matches[1]
                $source = @{ name = $name; container = $(if ($name -like '*policy*') {
                    'lab5-knowledge-policies'
                } else { 'lab5-knowledge-kb' }) }
                $value = New-LabKnowledgeSource $Config $source
                $value.azureBlobParameters.createdResources = @{ index = "$name-index"; indexer = "$name-indexer" }
                return $value
            }
            if ($Uri -match '/indexes/') { throw 'Unexpected index verification.' }
        }
    }

    It 'returns configured indexes without waiting for ingestion or querying coverage' {
        $config = @{
            AZURE_SEARCH_ENDPOINT = 'https://search.example'
            AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID = '/storage'
            AZURE_AI_ACCOUNT_NAME = 'foundry'
            EMBEDDING_MODEL_DEPLOYMENT_NAME = 'embedding'
            MODEL_DEPLOYMENT_NAME = 'chat'
            JUDGE_MODEL_DEPLOYMENT_NAME = 'bootcamp-judge'
        }
        Sync-LabKnowledgeContent $config
        $config.SUPPORT_KB_INDEX_NAME | Should -Be 'lab5-support-kb-source-index'
        $config.SUPPORT_POLICY_INDEX_NAME | Should -Be 'lab5-support-policy-source-index'
        Should -Invoke Wait-LabKnowledgeSource -ModuleName KnowledgeDeployment -Times 0
        Should -Invoke Invoke-LabRequest -ModuleName KnowledgeDeployment -Times 0 -ParameterFilter {
            $Uri -match '/indexes/'
        }
        Should -Invoke Invoke-LabRequest -ModuleName KnowledgeDeployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $Uri -match '/knowledgebases/' -and
            $Definition.models[0].azureOpenAIParameters.deploymentId -eq 'bootcamp-judge' -and
            $Definition.models[0].azureOpenAIParameters.modelName -eq 'gpt-5.4-nano'
        }
    }

    It 'rejects a missing retrieval model before uploading or configuring knowledge' {
        { Sync-LabKnowledgeContent @{} } | Should -Throw '*configured judge model*'
        Should -Invoke Sync-LabDocuments -ModuleName KnowledgeDeployment -Times 0
        Should -Invoke Invoke-LabRequest -ModuleName KnowledgeDeployment -Times 0
    }
}

Describe 'Copilot preview activation' {
    BeforeEach {
        $script:OriginalHarness = $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS = 'original-value'
        $script:Config = @{}
        foreach ($name in @('AZURE_TENANT_ID', 'AZURE_SUBSCRIPTION_ID', 'AZURE_RESOURCE_GROUP',
            'AZURE_LOCATION', 'AZURE_AI_PROJECT_ENDPOINT', 'AZURE_AI_PROJECT_RESOURCE_ID',
            'AZURE_AI_ACCOUNT_NAME', 'AZURE_AI_PROJECT_NAME', 'MODEL_DEPLOYMENT_NAME', 'COPILOT_MODEL_DEPLOYMENT_NAME', 'KNOWLEDGE_BASE_MCP_ENDPOINT',
            'SUPPORT_CALLS_MCP_ENDPOINT',
            'CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID')) {
            $script:Config[$name] = 'test-value'
        }
        $script:Config.COPILOT_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
        Mock Sync-Skills {}
        Mock Get-AgentDefinition { @{ name = 'lab5-support-agent-copilot'; definition = @{} } }
        $script:LookupCount = 0
        Mock Find-AgentVersion {
            $script:LookupCount++
            if ($script:LookupCount -gt 1) { @{ status = 'active'; version = '1' } }
        }
        $script:HarnessSeen = ''
        Mock Invoke-LabCli {
            if ($Arguments[0] -eq 'deploy') { $script:HarnessSeen = $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS }
            ''
        }
    }

    AfterEach {
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS = $script:OriginalHarness
    }

    It 'enables the requested managed harness only for the deployment and restores the caller setting' {
        $result = Deploy-Copilot $script:Config
        $result.version | Should -Be '1'
        Should -Invoke Invoke-LabCli -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'deploy'
        }
        $script:HarnessSeen | Should -Be 'true'
        Should -Invoke Invoke-LabCli -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'env' -and $Arguments[1] -eq 'set' -and
            $Arguments[2] -eq 'FOUNDRY_PROJECT_ENDPOINT' -and $Arguments[3] -eq $script:Config.AZURE_AI_PROJECT_ENDPOINT
        }
        Should -Invoke Invoke-LabCli -Times 1 -Exactly -ParameterFilter {
            $Arguments[0] -eq 'env' -and $Arguments[1] -eq 'set' -and
            $Arguments[2] -eq 'AZURE_AI_PROJECT_NAME' -and $Arguments[3] -eq $script:Config.AZURE_AI_PROJECT_NAME
        }
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS | Should -Be 'original-value'
    }

    It 'binds all Copilot model aliases to the shared chat deployment' {
        Deploy-Copilot $script:Config
        foreach ($name in @('COPILOT_MODEL_DEPLOYMENT_NAME', 'CALCULATOR_MODEL_DEPLOYMENT_NAME', 'AZURE_AI_MODEL_DEPLOYMENT_NAME')) {
            Should -Invoke Invoke-LabCli -Times 1 -Exactly -ParameterFilter {
                $Arguments[0] -eq 'env' -and $Arguments[1] -eq 'set' -and
                $Arguments[2] -eq $name -and $Arguments[3] -eq 'bootcamp-chat'
            }
        }
    }

    It 'restores the preview setting if publication fails' {
        Mock Sync-Skills { throw 'Skill publication failed.' }
        { Deploy-Copilot $script:Config } | Should -Throw '*Skill publication failed*'
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS | Should -Be 'original-value'
    }

    It 'creates azd state outside the read-only content and cleans up on <Outcome>' -ForEach @(
        @{ Outcome = 'success' }
        @{ Outcome = 'failure' }
    ) {
        $script:DeploymentDirectory = $null
        $script:FailDeploy = $Outcome -eq 'failure'
        $originalLocation = (Get-Location).Path
        Mock Invoke-LabCli {
            $current = (Get-Location).Path
            if ($current -eq $TestDrive) {
                throw 'mkdir .azure: read-only file system'
            }
            if ($Arguments[0] -eq 'env' -and $Arguments[1] -eq 'new') {
                $script:DeploymentDirectory = $current
                Test-Path (Join-Path $current 'azure.yaml') | Should -BeTrue
                Test-Path (Join-Path $current 'agents\support-agent-copilot.json') | Should -BeTrue
                Test-Path (Join-Path $current 'skills\servicedesk-triage\SKILL.md') | Should -BeTrue
                $null = New-Item -ItemType Directory -Path (Join-Path $current '.azure')
            }
            $current | Should -Be $script:DeploymentDirectory
            if ($Arguments[0] -eq 'deploy' -and $script:FailDeploy) { throw 'Deployment failed.' }
            ''
        }
        if ($script:FailDeploy) {
            { Deploy-Copilot $script:Config } | Should -Throw '*Deployment failed*'
        } else {
            (Deploy-Copilot $script:Config).version | Should -Be '1'
        }
        $script:DeploymentDirectory | Should -Not -BeNullOrEmpty
        Test-Path $script:DeploymentDirectory | Should -BeFalse
        Test-Path (Join-Path $TestDrive '.azure') | Should -BeFalse
        (Get-Location).Path | Should -Be $originalLocation
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS | Should -Be 'original-value'
    }

    It 'keeps a published agent when its temporary workspace stays locked' {
        Mock Start-Sleep {}
        Mock Remove-Item { throw 'The process cannot access the file because it is being used by another process.' } -ParameterFilter {
            $LiteralPath -like '*bootcamp-lab5-*'
        }
        $output = @(Deploy-Copilot $script:Config 3>&1)
        $warnings = @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] })
        $result = @($output | Where-Object { $_ -isnot [Management.Automation.WarningRecord] })
        $result.Count | Should -Be 1
        $result[0].version | Should -Be '1'
        $warnings.Count | Should -Be 1
        $warnings[0].Message | Should -BeLike '*temporary azd workspace*'
        Should -Invoke Remove-Item -Times 5 -Exactly -ParameterFilter { $LiteralPath -like '*bootcamp-lab5-*' }
    }
}

Describe 'Lab5 evaluation dataset upload' {
    BeforeEach {
        $script:DatasetRoot = Join-Path $TestDrive 'evaluation-assets'
        $null = New-Item -ItemType Directory -Path $script:DatasetRoot -Force
        $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $script:Lab5Root '..\dataset\lab5-assets-v1.zip'))
        try {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($archive.GetEntry('support-golden-v2.jsonl'),
                (Join-Path $script:DatasetRoot 'support-golden-v2.jsonl'), $true)
        } finally { $archive.Dispose() }
        $script:DatasetConfig = @{
            Lab5AssetRoot = $script:DatasetRoot
            AZURE_AI_PROJECT_ENDPOINT = 'https://foundry.example/api/projects/lab5'
            AZURE_KNOWLEDGE_STORAGE_ENDPOINT = 'https://storage.example.blob.core.windows.net/'
            TestDataset = $null
        }
        Mock Publish-ProvisioningBlob {}
        Mock Invoke-LabRequest {
            if ($Method -eq 'PATCH') { $Config.TestDataset = $Definition.Clone() }
            $Config.TestDataset
        }
    }

    It 'uploads the packaged JSONL separately and registers it once without running evaluations' {
        $first = Sync-Lab5EvaluationDataset $script:DatasetConfig
        $second = Sync-Lab5EvaluationDataset $script:DatasetConfig
        $second.Lab5EvaluationDatasetName | Should -Be $first.Lab5EvaluationDatasetName
        $second.Lab5EvaluationDatasetVersion | Should -Be '1'
        $expected = [IO.File]::ReadAllBytes((Join-Path $script:DatasetRoot 'support-golden-v2.jsonl'))
        Should -Invoke Publish-ProvisioningBlob -Times 2 -Exactly -ParameterFilter {
            $Uri -eq 'https://storage.example.blob.core.windows.net/lab5-evaluations/support-golden-v2.jsonl' -and
            [Convert]::ToHexString($Bytes) -eq [Convert]::ToHexString($expected) -and
            $ContentType -eq 'application/jsonl; charset=utf-8'
        }
        Should -Invoke Invoke-LabRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PATCH' -and
            $Uri -eq 'https://foundry.example/api/projects/lab5/datasets/lab5-support-golden-v2/versions/1?api-version=v1' -and
            $Definition.type -eq 'uri_file' -and $Definition.connectionName -eq 'lab5-evals-storage'
        }
        Should -Invoke Invoke-LabRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'GET' }
        Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'does not overwrite a registered dataset version with different content' {
        $null = Sync-Lab5EvaluationDataset $script:DatasetConfig
        $script:DatasetConfig.TestDataset.tags.sha256 = 'different'
        { Sync-Lab5EvaluationDataset $script:DatasetConfig } | Should -Throw '*publish a new version*'
        Should -Invoke Publish-ProvisioningBlob -Times 1 -Exactly
        Should -Invoke Invoke-LabRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' }
    }

    It 'rejects incomplete or duplicate evaluation rows before uploading: <Problem>' -ForEach @(
        @{ Problem = 'missing answer' }
        @{ Problem = 'duplicate ID' }
    ) {
        $path = Join-Path $script:DatasetRoot 'support-golden-v2.jsonl'
        $row = Get-Content -LiteralPath $path -First 1 | ConvertFrom-Json -AsHashtable
        if ($Problem -eq 'missing answer') { $row.Remove('ground_truth') }
        $text = $row | ConvertTo-Json -Compress
        if ($Problem -eq 'duplicate ID') { $text = "$text`n$text" }
        Set-Content -LiteralPath $path -Value $text
        { Sync-Lab5EvaluationDataset $script:DatasetConfig } | Should -Throw '*Lab5 evaluation dataset*'
        Should -Invoke Publish-ProvisioningBlob -Times 0
        Should -Invoke Invoke-LabRequest -Times 0
    }
}

Describe 'Integrated lab5 data and reruns' {
    It 'packages ingestion and evaluation data separately without indexing golden answers' {
        $source = Join-Path $PSScriptRoot '..\..\labs\05-integrate\data'
        $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $script:Lab5Root '..\dataset\lab5-assets-v1.zip'))
        try {
            $expected = @(Get-ChildItem (Join-Path $source 'knowledge-documents'), (Join-Path $source 'call-records') -Recurse -File) +
                @(Get-Item (Join-Path $source 'support-golden-v2.jsonl'))
            @($archive.Entries | Where-Object { $_.Name }).Count | Should -Be $expected.Count
            foreach ($file in $expected) {
                $relative = [IO.Path]::GetRelativePath($source, $file.FullName).Replace('\', '/')
                $entry = $archive.GetEntry($relative)
                $entry | Should -Not -BeNullOrEmpty
                $stream = $entry.Open()
                $bytes = [IO.MemoryStream]::new()
                try { $stream.CopyTo($bytes); [Convert]::ToHexString($bytes.ToArray()) | Should -Be ([Convert]::ToHexString([IO.File]::ReadAllBytes($file.FullName))) }
                finally { $stream.Dispose(); $bytes.Dispose() }
            }
            ($archive.Entries.FullName -join ',') | Should -Not -Match 'support-call-tests|\.env'
            $root = Join-Path $TestDrive 'assets'
            [IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $script:Lab5Root '..\dataset\lab5-assets-v1.zip'), $root)
            $documents = Get-KnowledgeDocuments -Root $root
            @($documents | Where-Object container -eq 'lab5-knowledge-kb').Count | Should -Be 18
            @($documents | Where-Object container -eq 'lab5-knowledge-policies').Count | Should -Be 5
        } finally { $archive.Dispose() }
    }

    BeforeEach {
        $script:Records = @(Get-Content (Join-Path $PSScriptRoot '..\..\labs\05-integrate\data\call-records\seed.json') -Raw | ConvertFrom-Json -AsHashtable)
        $global:Lab5TestCalls = @($script:Records | ForEach-Object { $_.Clone() })
        Mock Invoke-LabMcpRpc -ModuleName McpDeployment {
            $calls = @($global:Lab5TestCalls | Where-Object customer_id -CEQ $Parameters.arguments.customer_id)
            return @{ isError = $false; content = @(@{
                type = 'text'; text = (@{ calls = $calls; continuation_token = '' } | ConvertTo-Json -Depth 20)
            }) }
        }
    }

    Describe 'Deployment-owned continuous evaluation' {
        BeforeEach {
            $script:EvaluationConfig = @{
                AZURE_AI_PROJECT_ENDPOINT = 'https://foundry.example/api/projects/lab5'
                AZURE_AI_PROJECT_RESOURCE_ID = '/owned/account/projects/lab5'
                JUDGE_MODEL_DEPLOYMENT_NAME = 'bootcamp-judge'
                TestEvaluations = @{}; TestRules = @{}
            }
            Mock Invoke-LabRequest {
                if ($Uri -like '*management.azure.com*') {
                    return @{ properties = @{ provisioningState = 'Succeeded' } }
                }
                if ($Uri -like '*/evaluators/*') { return @{ value = @(@{ version = '14' }) } }
                if ($Uri -match '/openai/evals/([^?]+)') { return $Config.TestEvaluations[$Matches[1]] }
                if ($Uri -like '*/openai/evals?*') {
                    $saved = $Definition.Clone()
                    $saved.id = "eval_$($Config.TestEvaluations.Count + 1)"
                    $Config.TestEvaluations[$saved.id] = $saved
                    return $saved
                }
                if ($Uri -match '/evaluationrules/([^?]+)') {
                    $id = $Matches[1]
                    if ($Method -eq 'PUT') { $Config.TestRules[$id] = $Definition.Clone() }
                    return $Config.TestRules[$id]
                }
                throw "Unexpected evaluation request: $Method $Uri"
            }
            Mock Start-Sleep { throw 'Unexpected polling wait.' }
        }

        It 'enables support evaluation, reports unsupported Copilot and reuses unchanged assets on reruns' {
            $first = Sync-Lab5Evaluations $script:EvaluationConfig
            $second = Sync-Lab5Evaluations $script:EvaluationConfig
            $second.Lab5SupportEvaluationId | Should -Be $first.Lab5SupportEvaluationId
            $second.Lab5CopilotEvaluationStatus | Should -Be 'NotSupportedManagedHarness'
            $second.ContainsKey('Lab5CopilotEvaluationId') | Should -BeFalse
            foreach ($name in @('lab5-support-agent')) {
                $rule = $script:EvaluationConfig.TestRules["$name-continuous"]
                $rule.enabled | Should -BeTrue
                $rule.eventType | Should -Be 'responseCompleted'
                $rule.filter.agentName | Should -Be $name
                $rule.action.samplingRate | Should -Be 100
                $rule.action.maxHourlyRuns | Should -Be 2
                $evaluation = $script:EvaluationConfig.TestEvaluations[$rule.action.evalId]
                $evaluation.data_source_config.scenario | Should -Be 'responses'
                $evaluation.testing_criteria.evaluator_name | Should -Be @('builtin.coherence', 'builtin.fluency')
                $evaluation.testing_criteria.initialization_parameters.deployment_name |
                    Should -Be @('bootcamp-judge', 'bootcamp-judge')
            }
            Should -Invoke Invoke-LabRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' }
            Should -Invoke Invoke-LabRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
            Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Uri -like '*/evaluationrules/*copilot*' }
        }

        It 'restores a disabled owned rule without creating a duplicate evaluation' {
            $first = Sync-Lab5Evaluations $script:EvaluationConfig
            $script:EvaluationConfig.TestRules[$first.Lab5SupportEvaluationRuleId].enabled = $false
            $second = Sync-Lab5Evaluations $script:EvaluationConfig
            $second.Lab5SupportEvaluationId | Should -Be $first.Lab5SupportEvaluationId
            $script:EvaluationConfig.TestRules[$second.Lab5SupportEvaluationRuleId].enabled | Should -BeTrue
            Should -Invoke Invoke-LabRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' }
            Should -Invoke Invoke-LabRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'PUT' }
        }

        It 'preserves historical evaluations when the judge changes' {
            $first = Sync-Lab5Evaluations $script:EvaluationConfig
            $script:EvaluationConfig.JUDGE_MODEL_DEPLOYMENT_NAME = 'new-judge'
            $second = Sync-Lab5Evaluations $script:EvaluationConfig
            $second.Lab5SupportEvaluationId | Should -Not -Be $first.Lab5SupportEvaluationId
            $script:EvaluationConfig.TestEvaluations[$first.Lab5SupportEvaluationId].testing_criteria[0].
                initialization_parameters.deployment_name | Should -Be 'bootcamp-judge'
            $script:EvaluationConfig.TestEvaluations.Count | Should -Be 2
            Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -eq 'DELETE' }
        }

        It 'refuses to enable evaluation when the judge is not deployed successfully' {
            Mock Invoke-LabRequest { @{ properties = @{ provisioningState = 'Failed' } } } `
                -ParameterFilter { $Uri -like '*management.azure.com*' }
            { Sync-Lab5Evaluations $script:EvaluationConfig } | Should -Throw '*deployed judge*'
            Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -in @('POST', 'PUT') }
        }

        It 'refuses an unavailable evaluator before publishing evaluation assets' {
            Mock Invoke-LabRequest { @{ value = @() } } -ParameterFilter { $Uri -like '*/evaluators/*' }
            { Sync-Lab5Evaluations $script:EvaluationConfig } | Should -Throw '*unavailable*'
            Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -in @('POST', 'PUT') }
        }

        It 'does not overwrite a participant-owned rule with the same ID' {
            $script:EvaluationConfig.TestRules['lab5-support-agent-continuous'] = @{ description = 'Participant rule' }
            { Sync-Lab5Evaluations $script:EvaluationConfig } | Should -Throw '*not owned by lab5*'
            Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -in @('POST', 'PUT') }
        }

        It 'fails deployment if the rule readback is disabled' {
            Mock Invoke-LabRequest {
                $Uri -match '/evaluationrules/([^?]+)' | Out-Null
                $saved = $Config.TestRules[$Matches[1]].Clone()
                $saved.enabled = $false
                return $saved
            } -ParameterFilter { $Uri -like '*/evaluationrules/*' -and $Method -eq 'GET' -and $Config.TestRules.Count -gt 0 }
            { Sync-Lab5Evaluations $script:EvaluationConfig } | Should -Throw '*not enabled*'
        }

        It 'creates missing rules when the preview service reports its specific HTTP 400 not-found code' {
            Mock Invoke-LabRequest {
                throw 'HTTP 400. {"error":{"innerError":{"code":"EvaluationRuleRequestNotFound"}}}'
            } -ParameterFilter {
                $Method -eq 'GET' -and $Uri -match '/evaluationrules/([^?]+)' -and
                -not $Config.TestRules.ContainsKey($Matches[1])
            }
            { Sync-Lab5Evaluations $script:EvaluationConfig } | Should -Not -Throw
            $script:EvaluationConfig.TestRules.Count | Should -Be 1
        }

        It 'propagates unrelated HTTP 400 errors without creating evaluation assets' {
            Mock Invoke-LabRequest { throw 'HTTP 400. {"error":{"code":"InvalidRequest"}}' } `
                -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*/evaluationrules/*' }
            { Sync-Lab5Evaluations $script:EvaluationConfig } | Should -Throw '*InvalidRequest*'
            Should -Invoke Invoke-LabRequest -Times 0 -ParameterFilter { $Method -in @('POST', 'PUT') }
        }
    }

    AfterEach {
        Remove-Variable Lab5TestCalls -Scope Global -ErrorAction SilentlyContinue
    }

    It 'verifies all call seed IDs only through read-only MCP and preserves participant changes' {
        $global:Lab5TestCalls[0].title = 'Existing participant change'
        Test-LabCallSeed @{} @{} $script:Records
        Test-LabCallSeed @{} @{} $script:Records
        $global:Lab5TestCalls[0].title | Should -Be 'Existing participant change'
        $expected = 2 * @($script:Records.customer_id | Sort-Object -Unique).Count
        Should -Invoke Invoke-LabMcpRpc -ModuleName McpDeployment -Times $expected -Exactly -ParameterFilter {
            $Method -eq 'tools/call' -and $Parameters.name -eq 'list_calls'
        }
        Should -Invoke Invoke-LabMcpRpc -ModuleName McpDeployment -Times 0 -ParameterFilter {
            $Method -ne 'tools/call' -or $Parameters.name -ne 'list_calls'
        }
    }

    It 'refuses a deployment when a supplied call is missing from MCP' {
        $global:Lab5TestCalls = @($global:Lab5TestCalls | Select-Object -Skip 1)
        { Test-LabCallSeed @{} @{} $script:Records } | Should -Throw '*seed record is missing*'
    }

    It 'rejects an unowned agent version before attempting reuse' {
        Mock Get-AgentVersions { @{ definition = @{ kind = 'prompt' }; version = '1' } }
        { Find-AgentVersion @{} @{ name = 'lab5-support-agent'; definition = @{ kind = 'prompt' } } } |
            Should -Throw '*not owned by lab5*'
    }

    It 'reuses server-sorted skill references but rejects a changed version pin' {
        Mock Get-AgentVersions {
            @{ metadata = @{ bootcamp = 'foundry-bootcamp-lab5' }; version = '1'
                definition = @{ kind = 'prompt'; skills = @(
                    @{ name = 'servicedesk-policy'; version = '1' }
                    @{ name = 'servicedesk-triage'; version = '1' }
                ) } }
        }
        $agent = @{ name = 'lab5-support-agent-copilot'; definition = @{ kind = 'prompt'; skills = @(
            @{ name = 'servicedesk-triage'; version = '1' }
            @{ name = 'servicedesk-policy'; version = '1' }
        ) } }
        (Find-AgentVersion @{} $agent).version | Should -Be '1'
        $agent.definition.skills[0].name | Should -Be 'servicedesk-triage'
        $agent.definition.skills[0].version = '2'
        Find-AgentVersion @{} $agent | Should -BeNullOrEmpty
    }
}
