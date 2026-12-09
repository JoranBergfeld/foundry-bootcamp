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
        $global:Lab4Requests = [System.Collections.Generic.List[object]]::new()
        Mock Start-Sleep {}
        Mock Invoke-ProvisioningRequest {
            $global:Lab4Requests.Add([pscustomobject]@{ Method = $Method; Uri = $Uri })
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

    It 'waits for existing baseline versions to become active and never alters an existing traffic selector on rerun' {
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('creating')
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('active')
        $global:Lab4VersionStatuses['https://prod.services.ai.azure.com'].Enqueue('active')

        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'

        $values.Lab4DevProjectEndpoint | Should -Be $script:Outputs.Lab4DevProjectEndpoint
        $values.Lab4DevAgentName | Should -Be 'support-agent-dev'
        $values.Lab4DevBaselineVersion | Should -Be '1'
        $values.Lab4ProdProjectEndpoint | Should -Be $script:Outputs.Lab4ProdProjectEndpoint
        $values.Lab4ProdAgentName | Should -Be 'support-agent-prod'
        $values.Lab4ProdBaselineVersion | Should -Be '1'
        $global:Lab4Requests.Uri | Should -Contain 'https://dev.services.ai.azure.com/agents/support-agent-dev/versions/1?api-version=v1'
        @($global:Lab4Requests | Where-Object Method -eq 'Patch').Count | Should -Be 0
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'fails clearly when an existing baseline version has failed' {
        $global:Lab4VersionStatuses['https://dev.services.ai.azure.com'].Enqueue('failed')
        $global:Lab4VersionStatuses['https://prod.services.ai.azure.com'].Enqueue('active')

        {
            & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'
        } | Should -Throw "*Hosted agent 'support-agent-dev' version 1 is failed*"
    }
}

Describe 'Lab 4 first deployment' {
    It 'passes literal dev and prod agent names to azd and pins 100% traffic to baseline version 1' {
        $global:Lab4PackagedNames = [System.Collections.Generic.List[string]]::new()
        $global:Lab4Patches = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-ProvisioningRequest {
            $endpoint = if ($Uri.StartsWith('https://dev.')) { 'dev' } else { 'prod' }
            if ($Method -eq 'Patch') {
                $bodyText = [Text.Encoding]::UTF8.GetString($Body)
                $global:Lab4Patches.Add([pscustomobject]@{
                    Uri = $Uri
                    ContentType = $ContentType
                    Body = ($bodyText | ConvertFrom-Json -AsHashtable)
                })
                return @{ StatusCode = 200; Content = '{}' }
            }
            if ($Uri -match '/versions\?') {
                $data = if ($global:Lab4PackagedNames.Contains("support-agent-$endpoint")) {
                    '{"data":[{"id":"version-id-1","version":"1"}],"has_more":false}'
                } else { '{"data":[],"has_more":false}' }
                return @{ StatusCode = 200; Content = $data }
            }
            return @{ StatusCode = 200; Content = '{"status":"active"}' }
        }
        Mock azd {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'deploy') {
                $args[1] | Should -Be 'support-agent'
                $yaml = Get-Content -LiteralPath 'azure.yaml' -Raw
                $name = [regex]::Match($yaml, '(?m)^        name: ([^\r\n]+)').Groups[1].Value
                $name | Should -Match '^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$'
                $global:Lab4PackagedNames.Add($name)
            }
        }

        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg'

        @($global:Lab4PackagedNames) | Should -Be @('support-agent-dev', 'support-agent-prod')
        $values.Lab4DevAgentName | Should -Be 'support-agent-dev'
        $values.Lab4DevBaselineVersion | Should -Be '1'
        $values.Lab4ProdAgentName | Should -Be 'support-agent-prod'
        $values.Lab4ProdBaselineVersion | Should -Be '1'
        $global:Lab4Patches.Count | Should -Be 2
        $global:Lab4Patches[0].Uri | Should -Be 'https://dev.services.ai.azure.com/agents/support-agent-dev?api-version=v1'
        $global:Lab4Patches[1].Uri | Should -Be 'https://prod.services.ai.azure.com/agents/support-agent-prod?api-version=v1'
        foreach ($patch in $global:Lab4Patches) {
            $patch.ContentType | Should -Be 'application/merge-patch+json'
            $rule = $patch.Body.agent_endpoint.version_selector.version_selection_rules[0]
            $rule.agent_version | Should -Be '1'
            $rule.traffic_percentage | Should -Be 100
            $rule.type | Should -Be 'FixedRatio'
        }
        Remove-Variable Lab4PackagedNames, Lab4Patches -Scope Global
    }

    It 'warns cleanly and continues when best-effort traffic pinning fails' {
        $global:Lab4PackagedNames = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-ProvisioningRequest {
            $endpoint = if ($Uri.StartsWith('https://dev.')) { 'dev' } else { 'prod' }
            if ($Method -eq 'Patch') {
                throw 'Provisioning Patch request failed with HTTP 400.'
            }
            if ($Uri -match '/versions\?') {
                $data = if ($global:Lab4PackagedNames.Contains("support-agent-$endpoint")) {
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
                $global:Lab4PackagedNames.Add([regex]::Match($yaml, '(?m)^        name: ([^\r\n]+)').Groups[1].Value)
            }
        }

        $warnings = @()
        $values = & $script:ProvisionLab4 -Outputs $script:Outputs -SubscriptionId 'sub' -ResourceGroupName 'rg' -WarningVariable warnings

        $values.Lab4DevBaselineVersion | Should -Be '1'
        $values.Lab4ProdBaselineVersion | Should -Be '1'
        ($warnings -join "`n") | Should -BeLike "*could not pin 'support-agent-dev' to version 1*"
        ($warnings -join "`n") | Should -BeLike "*could not pin 'support-agent-prod' to version 1*"
        Remove-Variable Lab4PackagedNames -Scope Global
    }
}
