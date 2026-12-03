BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\labautomation\lab5\HostedDeployment.psm1') -Force
    InModuleScope HostedDeployment {
        function script:Get-AzRoleAssignment { param($ObjectId, $Scope, $RoleDefinitionId) }
        function script:New-AzRoleAssignment { param($ObjectId, $Scope, $RoleDefinitionId) }
    }
}

Describe 'Lab5 hosted Copilot deployment' {
    BeforeEach {
        $script:Config = @{
            AZURE_AI_PROJECT_RESOURCE_ID = '/owned/account/projects/lab5'
            AZURE_AI_PROJECT_ENDPOINT = 'https://foundry.example/api/projects/lab5'
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/owned/account/raiPolicies/customer-support-guardrail'
            SUPPORT_CALLS_MCP_ENDPOINT = 'https://calls.example/mcp'
            KNOWLEDGE_BASE_MCP_ENDPOINT = 'https://knowledge.example/mcp'
            COPILOT_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
        }
        Mock Get-HostedVersions -ModuleName HostedDeployment {}
        Mock Invoke-LabRequest -ModuleName HostedDeployment {
            if ($Method -eq 'POST') {
                $Config.Saved = $Definition.Clone()
                $Config.Saved.version = '1'
            }
            return $Config.Saved
        }
        Mock Invoke-LabCli -ModuleName HostedDeployment { throw 'Unexpected CLI call.' }
        Mock Grant-HostedAccess -ModuleName HostedDeployment {}
    }

    It 'publishes the matching MCP connections, approvals and Code Interpreter without smoke tests' {
        $endpoint = Sync-HostedToolbox $script:Config
        $endpoint | Should -Match '/lab5-hosted-support-tools/versions/1/mcp'
        $tools = $script:Config.Saved.tools
        @($tools | Where-Object type -eq 'code_interpreter').Count | Should -Be 1
        ($tools | Where-Object server_label -eq 'support-calls').require_approval.always.tool_names |
            Should -Be @('create_call', 'update_call', 'delete_call')
        ($tools | Where-Object server_label -eq 'knowledge-base').project_connection_id |
            Should -Be 'lab5-support-knowledge'
        $script:Config.Saved.policies.rai_config.rai_policy_name |
            Should -Be $script:Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
        Should -Invoke Invoke-LabRequest -ModuleName HostedDeployment -Times 0 -ParameterFilter {
            $Uri -like '*mcp*' -or $Uri -like '*responses*' -or $Uri -like '*invocations*'
        }
        Should -Invoke Invoke-LabCli -ModuleName HostedDeployment -Times 0
    }

    It 'keeps an active hosted baseline on reruns without redeploying' {
        Mock Get-HostedVersions -ModuleName HostedDeployment {
            @{
                version = '2'; status = 'active'; description = 'Lab 5 service-desk demo (GitHub Copilot SDK).'
                definition = @{ kind = 'hosted'; environment_variables = @{
                    TOOLBOX_ENDPOINT = 'https://foundry.example/pinned-v1/mcp'
                    AZURE_AI_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
                } }
            }
        }
        Mock Sync-HostedToolbox -ModuleName HostedDeployment { 'https://foundry.example/mcp' }
        $result = Deploy-HostedCopilot $script:Config
        $result.Lab5HostedAgentVersion | Should -Be '2'
        $result.Lab5HostedToolboxMcpEndpoint | Should -Be 'https://foundry.example/pinned-v1/mcp'
        Should -Invoke Sync-HostedToolbox -ModuleName HostedDeployment -Times 0
        Should -Invoke Grant-HostedAccess -ModuleName HostedDeployment -Times 1
        Should -Invoke Invoke-LabCli -ModuleName HostedDeployment -Times 0
    }

    It 'deploys shared assets without invocation when forced=<Force> or the model changes' -ForEach @(
        @{ Force = $true; ExistingModel = 'bootcamp-chat' }
        @{ Force = $false; ExistingModel = 'obsolete-copilot-deployment' }
    ) {
        Mock Sync-HostedToolbox -ModuleName HostedDeployment { 'https://foundry.example/pinned-v2/mcp' }
        $script:HostedLookups = 0
        Mock Get-HostedVersions -ModuleName HostedDeployment {
            $script:HostedLookups++
            $model = if ($script:HostedLookups -eq 1) { $ExistingModel } else { 'bootcamp-chat' }
            $version = if ($script:HostedLookups -eq 1) { '2' } else { '3' }
            @{
                version = $version; status = 'active'; description = 'Lab 5 service-desk demo (GitHub Copilot SDK).'
                definition = @{ kind = 'hosted'; environment_variables = @{ AZURE_AI_MODEL_DEPLOYMENT_NAME = $model } }
            }
        }
        Mock Invoke-LabCli -ModuleName HostedDeployment {
            if ($Arguments[0] -eq 'deploy') {
                $script:PackagedWorkspace = (Get-Location).Path
                $yaml = Get-Content -LiteralPath 'azure.yaml' -Raw
                $yaml | Should -Match ([regex]::Escape('/owned/account/raiPolicies/customer-support-guardrail'))
                $yaml | Should -Not -Match '\$\{CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID\}'
                Test-Path -LiteralPath 'support-agent-copilot.json' | Should -BeTrue
                Test-Path -LiteralPath 'skills\servicedesk-calls\SKILL.md' | Should -BeTrue
                $definition = Get-Content -LiteralPath 'support-agent-copilot.json' -Raw | ConvertFrom-Json
                @($definition.skills | Where-Object name -eq 'servicedesk-calls').version | Should -Be '1'
                Test-Path -LiteralPath 'skills\servicedesk-triage\SKILL.md' | Should -BeTrue
                Test-Path -LiteralPath 'skills\servicedesk-policy\SKILL.md' | Should -BeTrue
                Test-Path -LiteralPath 'skills\servicedesk-export-calculation\SKILL.md' | Should -BeTrue
            }
        }
        $before = $env:AZURE_DEV_USER_AGENT
        $result = Deploy-HostedCopilot $script:Config -Force:$Force
        $result.Lab5HostedAgentVersion | Should -Be '3'
        $env:AZURE_DEV_USER_AGENT | Should -Be $before
        Test-Path -LiteralPath $script:PackagedWorkspace | Should -BeFalse
        Should -Invoke Invoke-LabCli -ModuleName HostedDeployment -Times 1 -ParameterFilter {
            $Arguments[0] -eq 'env' -and $Arguments[1] -eq 'set' -and
            $Arguments[2] -eq 'FOUNDRY_PROJECT_ENDPOINT' -and $Arguments[3] -eq 'https://foundry.example/api/projects/lab5'
        }
        Should -Invoke Invoke-LabCli -ModuleName HostedDeployment -Times 0 -ParameterFilter {
            $Arguments[0] -notin @('env', 'deploy')
        }
        Should -Invoke Grant-HostedAccess -ModuleName HostedDeployment -Times 1
        Should -Invoke Invoke-LabCli -ModuleName HostedDeployment -Times 1 -ParameterFilter {
            $Arguments[0] -eq 'env' -and $Arguments[1] -eq 'set' -and
            $Arguments[2] -eq 'COPILOT_MODEL_DEPLOYMENT_NAME' -and $Arguments[3] -eq 'bootcamp-chat'
        }
    }

    It 'rejects a foreign agent before publishing tools or deploying code' {
        Mock Get-HostedVersions -ModuleName HostedDeployment {
            @{ version = '1'; description = 'Someone else'; definition = @{ kind = 'hosted' } }
        }

        Mock Sync-HostedToolbox -ModuleName HostedDeployment {}
        { Deploy-HostedCopilot $script:Config } | Should -Throw '*not owned*'
        Should -Invoke Sync-HostedToolbox -ModuleName HostedDeployment -Times 0
        Should -Invoke Invoke-LabCli -ModuleName HostedDeployment -Times 0
    }

    It 'rejects a guardrail outside the selected Foundry account' {
        $script:Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = '/other/account/raiPolicies/customer-support-guardrail'
        { Deploy-HostedCopilot $script:Config } | Should -Throw '*must belong*'
        Should -Invoke Invoke-LabRequest -ModuleName HostedDeployment -Times 0
    }
}

Describe 'Lab5 hosted runtime access' {
    BeforeEach {
        Mock Invoke-LabRequest -ModuleName HostedDeployment {
            @{ properties = @{ metadata = @{ ResourceId = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.Insights/components/telemetry' } } }
        }
        Mock Get-AzRoleAssignment -ModuleName HostedDeployment {}
        Mock New-AzRoleAssignment -ModuleName HostedDeployment {}
    }

    It 'grants only project data access and ingestion on the connected telemetry resource' {
        InModuleScope HostedDeployment {
            $config = @{ AZURE_AI_PROJECT_RESOURCE_ID = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab5' }
            $version = @{ instance_identity = @{ principal_id = '11111111-2222-3333-4444-555555555555' } }
            Grant-HostedAccess $config $version
        }
        Should -Invoke New-AzRoleAssignment -ModuleName HostedDeployment -Times 1 -ParameterFilter {
            $ObjectId -eq '11111111-2222-3333-4444-555555555555' -and
            $RoleDefinitionId -eq '53ca6127-db72-4b80-b1b0-d745d6d5456d' -and $Scope -like '*/projects/lab5'
        }
        Should -Invoke New-AzRoleAssignment -ModuleName HostedDeployment -Times 1 -ParameterFilter {
            $RoleDefinitionId -eq '3913510d-42f4-4e42-8a64-420c390055eb' -and $Scope -like '*/components/telemetry'
        }
        Should -Invoke New-AzRoleAssignment -ModuleName HostedDeployment -Times 2 -Exactly
    }

    It 'reuses existing bindings and rejects a telemetry resource outside the lab' {
        Mock Get-AzRoleAssignment -ModuleName HostedDeployment { @{ RoleAssignmentId = 'existing' } }
        InModuleScope HostedDeployment {
            $config = @{ AZURE_AI_PROJECT_RESOURCE_ID = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab5' }
            $version = @{ instance_identity = @{ principal_id = '11111111-2222-3333-4444-555555555555' } }
            Grant-HostedAccess $config $version
        }
        Should -Invoke New-AzRoleAssignment -ModuleName HostedDeployment -Times 0
        Mock Invoke-LabRequest -ModuleName HostedDeployment {
            @{ properties = @{ metadata = @{ ResourceId = '/subscriptions/sub/resourceGroups/foreign/providers/Microsoft.Insights/components/telemetry' } } }
        }
        InModuleScope HostedDeployment {
            $config = @{ AZURE_AI_PROJECT_RESOURCE_ID = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab5' }
            $version = @{ instance_identity = @{ principal_id = '11111111-2222-3333-4444-555555555555' } }
            { Grant-HostedAccess $config $version } | Should -Throw '*lab resource group*'
        }
        Should -Invoke New-AzRoleAssignment -ModuleName HostedDeployment -Times 0
    }
}
