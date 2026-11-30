BeforeAll {
    $script:ProvisionLab4 = Join-Path $PSScriptRoot '..\..\labautomation\lab4\provision-lab4.ps1'
    . (Join-Path $PSScriptRoot '..\..\labautomation\provisioning-http.ps1')
    function Get-AzContext {
        @{
            Subscription = @{ Id = 'sub' }
            Tenant = @{ Id = 'tenant' }
        }
    }

    $script:Outputs = @{
        Region = 'swedencentral'
        FoundryAccountName = 'foundry'
        ChatDeploymentName = 'bootcamp-chat'
        Lab4DevProjectEndpoint = 'https://dev.services.ai.azure.com'
        Lab4DevProjectResourceId = '/subscriptions/sub/resourceGroups/rg/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab4-dev'
        Lab4TestProjectEndpoint = 'https://test.services.ai.azure.com'
        Lab4TestProjectResourceId = '/subscriptions/sub/resourceGroups/rg/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab4-test'
    }
}

Describe 'Lab 4 baseline provisioning reruns' {
    BeforeEach {
        $global:Lab4VersionStatuses = @{
            'https://dev.services.ai.azure.com' = [System.Collections.Generic.Queue[string]]::new()
            'https://test.services.ai.azure.com' = [System.Collections.Generic.Queue[string]]::new()
        }
        $global:Lab4RequestUris = [System.Collections.Generic.List[string]]::new()
        Mock Start-Sleep {}
        Mock Invoke-ProvisioningRequest {
            $global:Lab4RequestUris.Add($Uri)
            if ($Uri -match '/agents/([^/]+)/versions\?') {
                return @{
                    StatusCode = 200
                    Content = '{"data":[{"id":"version-id-1","version":"1"}],"has_more":false}'
                }
            }
            $endpoint = if ($Uri.StartsWith('https://dev.')) {
                'https://dev.services.ai.azure.com'
            } else {
                'https://test.services.ai.azure.com'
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
        $global:Lab4VersionStatuses['https://test.services.ai.azure.com'].Enqueue('active')

        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'

        $values.Lab4DevProjectEndpoint | Should -Be $script:Outputs.Lab4DevProjectEndpoint
        $values.Lab4DevBaselineVersion | Should -Be '1'
        $values.Lab4TestProjectEndpoint | Should -Be $script:Outputs.Lab4TestProjectEndpoint
        $values.Lab4TestBaselineVersion | Should -Be '1'
        $global:Lab4RequestUris | Should -Contain 'https://dev.services.ai.azure.com/agents/demo-agent-dev/versions/1?api-version=v1'
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'fails clearly when an existing baseline version has failed' {
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('failed')
        $global:Lab4VersionStatuses['https://test.services.ai.azure.com'].Enqueue('active')

        {
            & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'
        } | Should -Throw "*Hosted agent 'demo-agent-dev' version 1 is failed*"
    }
}
