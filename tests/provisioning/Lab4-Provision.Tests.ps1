BeforeAll {
    $script:ProvisionLab4 = Join-Path $PSScriptRoot '..\..\labautomation\lab4\provision-lab4.ps1'
    . (Join-Path $PSScriptRoot '..\..\labautomation\provisioning-http.ps1')
    function Get-AzContext {
        @{
            Subscription = @{ Id = 'sub' }
            Tenant = @{ Id = 'tenant' }
        }
    }
    function azd {}
    function Get-AzResource { param($ResourceId, $ApiVersion, [switch]$ExpandProperties) }
    function Get-AzRoleAssignment { param($ObjectId, $Scope) }

    $script:Outputs = @{
        Region = 'swedencentral'
        FoundryAccountName = 'foundry'
        ChatDeploymentName = 'bootcamp-chat'
        Lab4DevProjectEndpoint = 'https://dev.services.ai.azure.com'
        Lab4DevProjectResourceId = '/subscriptions/sub/resourceGroups/rg/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab4-dev'
        Lab4ProdProjectEndpoint = 'https://prod.services.ai.azure.com'
        Lab4ProdProjectResourceId = '/subscriptions/sub/resourceGroups/rg/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab4-prod'
    }
}

Describe 'Lab 4 provisioning' {
BeforeEach {
    $global:Lab4Agents = @{
        dev = @{
            instance_identity = @{principal_id='11111111-1111-1111-1111-111111111111'}
            agent_endpoint = @{
                protocols=@('responses')
                authorization_schemes=@(@{type='Entra'})
                version_selector=@{version_selection_rules=@(
                    @{type='FixedRatio';agent_version='@latest';traffic_percentage=100}
                )}
            }
        }
        prod = @{
            instance_identity = @{principal_id='22222222-2222-2222-2222-222222222222'}
            agent_endpoint = @{
                protocols=@('responses')
                version_selector=@{version_selection_rules=@(
                    @{type='FixedRatio';agent_version='@latest';traffic_percentage=100}
                )}
            }
        }
    }
    $global:Lab4Patches = [Collections.Generic.List[object]]::new()
    $global:Lab4Grants = [Collections.Generic.List[object]]::new()
    Mock Get-AzResource {
        return @{Properties=@{target='/subscriptions/sub/resourceGroups/rg/providers/Microsoft.Insights/components/appi-shared'}}
    }
    Mock Get-AzRoleAssignment { @() }
}

Describe 'Lab 4 baseline provisioning reruns' {
    BeforeEach {
        $global:Lab4VersionStatuses = @{
            'https://dev.services.ai.azure.com' = [System.Collections.Generic.Queue[string]]::new()
            'https://prod.services.ai.azure.com' = [System.Collections.Generic.Queue[string]]::new()
        }
        $global:Lab4RequestUris = [System.Collections.Generic.List[string]]::new()
        Mock Start-Sleep {}
        Mock Invoke-ProvisioningRequest {
            $global:Lab4RequestUris.Add($Uri)
            if ($Uri.StartsWith('https://management.azure.com')) {
                $global:Lab4Grants.Add(@{Uri=$Uri;Body=([Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -AsHashtable)})
                return @{StatusCode=201;Content='{}'}
            }
            if ($Uri -match '/agents/[^/]+\?') {
                $key = if ($Uri.StartsWith('https://dev.')) {'dev'} else {'prod'}
                if ($Method -eq 'PATCH') {
                    $patch = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -AsHashtable
                    $global:Lab4Patches.Add($patch)
                    $global:Lab4Agents[$key].agent_endpoint = $patch.agent_endpoint
                }
                return @{StatusCode=200;Content=($global:Lab4Agents[$key] | ConvertTo-Json -Depth 20)}
            }
            if ($Uri -match '/agents/([^/]+)/versions\?') {
                return @{
                    StatusCode = 200
                    Content = '{"data":[{"id":"version-id-1","version":"1"}],"has_more":false}'
                }
            }
            $endpoint = if ($Uri.StartsWith('https://dev.')) {
                'https://dev.services.ai.azure.com'
            } else {
                'https://prod.services.ai.azure.com'
            }
            if ($global:Lab4VersionStatuses[$endpoint].Count -gt 1) {
                $status = $global:Lab4VersionStatuses[$endpoint].Dequeue()
            } else {
                $status = $global:Lab4VersionStatuses[$endpoint].Peek()
            }
            return @{ StatusCode = 200; Content = "{`"status`":`"$status`"}" }
        }
    }

    It 'waits for existing baseline versions to become active before returning them' {
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('creating')
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('active')
        $global:Lab4VersionStatuses['https://prod.services.ai.azure.com'].Enqueue('active')

        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'

        $values.Lab4DevProjectEndpoint | Should -Be $script:Outputs.Lab4DevProjectEndpoint
        $values.Lab4DevBaselineVersion | Should -Be '1'
        $values.Lab4ProdProjectEndpoint | Should -Be $script:Outputs.Lab4ProdProjectEndpoint
        $values.Lab4ProdBaselineVersion | Should -Be '1'
        $global:Lab4RequestUris | Should -Contain 'https://dev.services.ai.azure.com/agents/demo-agent-dev/versions/1?api-version=v1'
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'fails clearly when an existing baseline version has failed' {
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('failed')
        $global:Lab4VersionStatuses['https://prod.services.ai.azure.com'].Enqueue('active')

        {
            & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'
        } | Should -Throw "*Hosted agent 'demo-agent-dev' version 1 is failed*"
    }

    It 'pins default latest routing, preserves protocol settings and grants component-scoped instance telemetry' {
        foreach ($queue in $global:Lab4VersionStatuses.Values) { $queue.Enqueue('active') }
        $null = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'
        $global:Lab4Patches.Count | Should -Be 2
        $global:Lab4Patches[0].agent_endpoint.protocols | Should -Contain 'responses'
        $global:Lab4Patches[0].agent_endpoint.authorization_schemes[0].type | Should -Be 'Entra'
        foreach ($patch in $global:Lab4Patches) {
            $rule = $patch.agent_endpoint.version_selector.version_selection_rules[0]
            $rule.type | Should -Be 'FixedRatio'
            $rule.agent_version | Should -Be '1'
            $rule.traffic_percentage | Should -Be 100
            $patch.Keys.Count | Should -Be 1
        }
        $global:Lab4Grants.Count | Should -Be 2
        $global:Lab4Grants[0].Body.properties.principalId | Should -Be '11111111-1111-1111-1111-111111111111'
        foreach ($grant in $global:Lab4Grants) {
            $grant.Uri | Should -BeLike 'https://management.azure.com*/Microsoft.Insights/components/appi-shared/providers/Microsoft.Authorization/roleAssignments/*'
            $grant.Body.properties.principalType | Should -Be 'ServicePrincipal'
            $grant.Body.properties.roleDefinitionId | Should -Be '/subscriptions/sub/providers/Microsoft.Authorization/roleDefinitions/3913510d-42f4-4e42-8a64-420c390055eb'
        }
    }

    It 'preserves an existing participant candidate pin and existing telemetry grant on rerun' {
        foreach ($queue in $global:Lab4VersionStatuses.Values) { $queue.Enqueue('active') }
        foreach ($agent in $global:Lab4Agents.Values) {
            $agent.agent_endpoint.version_selector.version_selection_rules[0].agent_version = '3'
        }
        Mock Get-AzRoleAssignment {
            @{Scope=$Scope;RoleDefinitionId='3913510d-42f4-4e42-8a64-420c390055eb'}
        }
        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'
        $values.Lab4DevBaselineVersion | Should -Be '1'
        $global:Lab4Patches.Count | Should -Be 0
        $global:Lab4Grants.Count | Should -Be 0
        $global:Lab4Agents.dev.agent_endpoint.version_selector.version_selection_rules[0].agent_version | Should -Be '3'
    }

    It 'fails if the service does not retain the requested baseline pin' {
        foreach ($queue in $global:Lab4VersionStatuses.Values) { $queue.Enqueue('active') }
        Mock Invoke-ProvisioningRequest {
            @{StatusCode=200;Content=($global:Lab4Agents.dev | ConvertTo-Json -Depth 20)}
        } -ParameterFilter { $Uri -match '/agents/[^/]+\?' }
        { & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg' } |
            Should -Throw '*could not verify the baseline traffic pin*'
        $global:Lab4Grants.Count | Should -Be 0
    }

    It 'preserves a participant traffic split including a latest rule' {
        foreach ($queue in $global:Lab4VersionStatuses.Values) { $queue.Enqueue('active') }
        foreach ($agent in $global:Lab4Agents.Values) {
            $agent.agent_endpoint.version_selector.version_selection_rules = @(
                @{type='FixedRatio';agent_version='2';traffic_percentage=90}
                @{type='FixedRatio';agent_version='@latest';traffic_percentage=10}
            )
        }
        $null = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'
        $global:Lab4Patches.Count | Should -Be 0
    }

    It 'stops instead of silently publishing credentials without an instance identity' {
        foreach ($queue in $global:Lab4VersionStatuses.Values) { $queue.Enqueue('active') }
        $global:Lab4Agents.dev.Remove('instance_identity')
        { & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg' } |
            Should -Throw '*no valid instance identity*'
        $global:Lab4Grants.Count | Should -Be 0
    }

    It 'rejects a telemetry connection pointing outside the participant resource group' {
        foreach ($queue in $global:Lab4VersionStatuses.Values) { $queue.Enqueue('active') }
        Mock Get-AzResource { @{Properties=@{target='/subscriptions/sub/resourceGroups/other/providers/Microsoft.Insights/components/foreign'}} }
        { & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg' } |
            Should -Throw '*Application Insights in the participant resource group*'
        $global:Lab4Grants.Count | Should -Be 0
    }
}

Describe 'Lab 4 first deployment' {
    It 'passes literal dev and prod agent names to azd before packaging' {
        $global:Lab4PackagedNames = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-ProvisioningRequest {
            if ($Uri.StartsWith('https://management.azure.com')) { return @{StatusCode=201;Content='{}'} }
            $endpoint = if ($Uri.StartsWith('https://dev.')) { 'dev' } else { 'prod' }
            if ($Uri -match '/agents/[^/]+\?') {
                if ($Method -eq 'PATCH') {
                    $patch = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -AsHashtable
                    $global:Lab4Agents[$endpoint].agent_endpoint = $patch.agent_endpoint
                }
                return @{StatusCode=200;Content=($global:Lab4Agents[$endpoint] | ConvertTo-Json -Depth 20)}
            }
            if ($Uri -match '/versions\?') {
                $data = if ($global:Lab4PackagedNames.Contains("demo-agent-$endpoint")) {
                    '{"data":[{"id":"version-id-1","version":"1"}],"has_more":false}'
                } else { '{"data":[],"has_more":false}' }
                return @{ StatusCode = 200; Content = $data }
            }
            return @{ StatusCode = 200; Content = '{"status":"active"}' }
        }
        Mock azd {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'deploy') {
                $yaml = Get-Content -LiteralPath 'azure.yaml' -Raw
                $name = [regex]::Match($yaml, '(?m)^        name: ([^\r\n]+)').Groups[1].Value
                $name | Should -Match '^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$'
                $global:Lab4PackagedNames.Add($name)
            }
        }

        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'

        @($global:Lab4PackagedNames) | Should -Be @('demo-agent-dev', 'demo-agent-prod')
        $values.Lab4DevBaselineVersion | Should -Be '1'
        $values.Lab4ProdBaselineVersion | Should -Be '1'
        Remove-Variable Lab4PackagedNames -Scope Global
    }
}
}
