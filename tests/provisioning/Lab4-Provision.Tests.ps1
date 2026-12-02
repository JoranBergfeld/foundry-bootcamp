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
}

Describe 'Lab 4 first deployment' {
    It 'passes literal dev and prod agent names to azd before packaging' {
        $global:Lab4PackagedNames = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-ProvisioningRequest {
            $endpoint = if ($Uri.StartsWith('https://dev.')) { 'dev' } else { 'prod' }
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
