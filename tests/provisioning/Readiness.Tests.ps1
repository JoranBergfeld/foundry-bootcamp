BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '..\..\labautomation\validation\Readiness.psm1') -Force
}
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\labautomation\validation\Readiness.psm1')
    $script:Runner = Join-Path $PSScriptRoot '..\..\labautomation\validation\Test-AllLabs.ps1'
}

Describe 'Readiness validation primitives' {
    InModuleScope Readiness {
        BeforeEach {
            $script:context = @{
                SubscriptionId = '00000000-0000-0000-0000-000000000001'; ResourceGroupName = 'rg-test'
                Scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test'
                Cache = @{}; FoundryHost = 'foundry.services.ai.azure.com'; SearchHost = 'srch.search.windows.net'
                BlobHost = 'st.blob.core.windows.net'; TableHost = 'st.table.core.windows.net'
            }
        }

        It 'fetches one token per audience and reuses it' {
            Mock az { $global:LASTEXITCODE = 0; @{ accessToken = "token-$($args[5])"; expires_on = [DateTimeOffset]::UtcNow.AddMinutes(60).ToUnixTimeSeconds() } | ConvertTo-Json }
            Get-ReadinessToken $context 'https://search.azure.com/' | Should -Be 'token-https://search.azure.com'
            Get-ReadinessToken $context 'https://search.azure.com/' | Should -Be 'token-https://search.azure.com'
            Get-ReadinessToken $context 'https://ai.azure.com/' | Should -Be 'token-https://ai.azure.com'
            Should -Invoke az -Times 2 -Exactly
        }

        It 'refreshes a cached token by its expiry, not its age, and ignores a stale handed-in token' {
            $global:ReadinessTestTokenCount = 0
            Mock az {
                $global:LASTEXITCODE = 0; $global:ReadinessTestTokenCount++
                @{ accessToken = "cli-$global:ReadinessTestTokenCount"; expires_on = [DateTimeOffset]::UtcNow.AddMinutes(60).ToUnixTimeSeconds() } | ConvertTo-Json
            }
            # Fetched 5 minutes ago, but expires in 8: within the refresh margin.
            $context['Token:https://management.azure.com/'] = @{
                Value = 'old'; ExpiresOn = [DateTimeOffset]::UtcNow.AddMinutes(8); FetchedAt = [DateTimeOffset]::UtcNow.AddMinutes(-5)
            }
            Get-ReadinessToken $context 'https://management.azure.com/' | Should -Be 'cli-1'

            $env:READINESS_TOKEN_SEARCH = 'handed-in'
            try {
                $env:READINESS_TOKEN_SEARCH_EXPIRES_ON = [string][DateTimeOffset]::UtcNow.AddMinutes(5).ToUnixTimeSeconds()
                Get-ReadinessToken $context 'https://search.azure.com/' | Should -Be 'cli-2'
                $context.Remove('Token:https://search.azure.com/')
                $env:READINESS_TOKEN_SEARCH_EXPIRES_ON = [string][DateTimeOffset]::UtcNow.AddMinutes(50).ToUnixTimeSeconds()
                Get-ReadinessToken $context 'https://search.azure.com/' | Should -Be 'handed-in'
            } finally {
                Remove-Item Env:READINESS_TOKEN_SEARCH, Env:READINESS_TOKEN_SEARCH_EXPIRES_ON -ErrorAction SilentlyContinue
            }
            Should -Invoke az -Times 2 -Exactly
        }

        It 'compares unordered collections without matching duplicate expected items to the same actual item' {
            Test-ReadySubset @(@{ name = 'a' }, @{ name = 'b' }) @(@{ name = 'b' }, @{ name = 'a' }) | Should -BeTrue
            Test-ReadySubset @('a', 'b') @('a', 'a') | Should -BeFalse
            Test-ReadySubset @('a', 'b', 'c') @('a', 'b') | Should -BeFalse
        }

        It 'distinguishes missing configuration, access errors and manual evidence' {
            (Add-ReadinessCheck $context 1 'Missing' { Assert-Ready $false 'Missing asset' }).Status | Should -Be 'Fail'
            (Add-ReadinessCheck $context 1 'Denied' { throw [IO.IOException]::new('HTTP 403') }).Status | Should -Be 'Error'
            (Add-ReadinessCheck $context 1 'Portal' { throw 'must not execute' } -Manual 'Needs portal').Status | Should -Be 'Manual'
            (Add-ReadinessCheck $context 1 'Good' { 'do not leak payload' }).Status | Should -Be 'Pass'
        }

        It 'accepts an inherited unconditional role but not a conditional grant, wrong role or another identity' {
            Mock Get-ReadyRoles {
                @(
                    @{ properties = @{ principalId = 'project'; roleDefinitionId = '/roles/blob'; condition = 'restricted' } },
                    @{ properties = @{ principalId = 'other'; roleDefinitionId = '/roles/blob' } },
                    @{ properties = @{ principalId = 'project'; roleDefinitionId = '/roles/owner' } }
                )
            }
            { Assert-ReadyRole $context '/storage' 'project' @('blob') } | Should -Throw '*Required unconditional role*'
            Mock Get-ReadyRoles { @(@{ properties = @{ principalId = 'project'; roleDefinitionId = '/roles/blob'; scope = '/parent' } }) }
            { Assert-ReadyRole $context '/storage' 'project' @('blob') } | Should -Not -Throw
        }

        It 'follows ARM pagination and rejects a repeated continuation' {
            Mock Invoke-ReadinessGet {
                if ($Uri -like '*page=2') { return @{ value = @(@{ name = 'second' }) } }
                @{ value = @(@{ name = 'first' }); nextLink = 'https://management.azure.com/resources?page=2' }
            }
            $items = @(Get-ReadinessList $context 'https://management.azure.com/resources?page=1')
            $items.name | Should -Be @('first', 'second')
            Mock Invoke-ReadinessGet { @{ value = @(); nextLink = 'https://management.azure.com/resources?page=1' } }
            { Get-ReadinessList $context 'https://management.azure.com/resources?page=1' } | Should -Throw '*did not advance*'
        }

        It 'follows Foundry after pagination and rejects a scope-changing link' {
            Mock Invoke-ReadinessGet {
                if ($Uri -like '*after=one') { return @{ data = @(@{ id = 'two' }); has_more = $false } }
                @{ data = @(@{ id = 'one' }); has_more = $true }
            }
            @(Get-ReadinessList $context 'https://foundry.services.ai.azure.com/agents?limit=100' 'https://ai.azure.com/' 'data').id |
                Should -Be @('one', 'two')
            Mock Invoke-ReadinessGet { @{ value = @(); nextLink = 'https://management.azure.com/other-scope?page=2' } }
            { Get-ReadinessList $context 'https://management.azure.com/resources' } | Should -Throw '*original scope*'
        }

        It 'refuses unknown token destinations before asking the CLI for credentials' {
            { Invoke-ReadinessGet $context 'https://untrusted.example/files' 'https://ai.azure.com/' } | Should -Throw '*unrecognized endpoint*'
        }

        It 'uses GET and never reports a denied HTTP response body as a successful result' {
            Mock Get-ReadinessToken { 'sensitive-test-token' }
            Mock Invoke-WebRequest { @{ StatusCode = 403; Content = 'sensitive-server-body' } }
            $result = Add-ReadinessCheck $context 1 'Read' {
                Invoke-ReadinessGet $context 'https://foundry.services.ai.azure.com/agents' 'https://ai.azure.com/'
            }
            $result.Status | Should -Be 'Error'
            $result.Detail | Should -Match 'HTTP 403'
            $result.Detail | Should -Not -Match 'sensitive'
            Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'Get' -and $MaximumRedirection -eq 0 }
        }

        It 'distinguishes an asset 404 from a Foundry routing propagation 404' {
            Mock Get-ReadinessToken { 'token' }
            Mock Invoke-WebRequest { @{ StatusCode = 404; Content = '{"code":"NotFound","message":"Project not found"}' } }
            { Invoke-ReadinessGet $context 'https://foundry.services.ai.azure.com/agents' 'https://ai.azure.com/' } |
                Should -Throw '*routing is not ready*'
            Mock Invoke-WebRequest { @{ StatusCode = 404; Content = '{"code":"NotFound","message":"Agent not found"}' } }
            Invoke-ReadinessGet $context 'https://foundry.services.ai.azure.com/agents' 'https://ai.azure.com/' | Should -BeNullOrEmpty
        }

        It 'does not select the first of multiple Foundry accounts' {
            $context.Resources = @(
                @{ type = 'Microsoft.CognitiveServices/accounts'; name = 'foundry-bootcamp-a'; id = '/a' },
                @{ type = 'Microsoft.CognitiveServices/accounts'; name = 'foundry-bootcamp-b'; id = '/b' }
            )
            { Get-ReadySingleton $context 'Microsoft.CognitiveServices/accounts' 'foundry-bootcamp-*' '2025-06-01' } |
                Should -Throw '*found 2*'
        }
    }
}

Describe 'Implicit project file upload permissions' {
    InModuleScope Readiness {
        BeforeEach {
            $script:context = @{
                SubscriptionId = '00000000-0000-0000-0000-000000000001'; ResourceGroupName = 'rg-test'
                Scope = '/subscriptions/sub/resourceGroups/rg-test'; Cache = @{}; Participants = @('participant')
            }
            Mock Get-ReadySingleton {
                switch ($Type) {
                    'Microsoft.CognitiveServices/accounts' {
                        @{ id = '/account'; identity = @{ type = 'SystemAssigned'; principalId = 'account-msi' }; kind = 'AIServices'
                            properties = @{ provisioningState = 'Succeeded'; allowProjectManagement = $true; disableLocalAuth = $true; publicNetworkAccess = 'Enabled'; customSubDomainName = 'foundry' } }
                    }
                    'Microsoft.Storage/storageAccounts' {
                        @{ id = '/storage'; name = 'st'; properties = @{ provisioningState = 'Succeeded'; allowSharedKeyAccess = $false; allowBlobPublicAccess = $false
                            supportsHttpsTrafficOnly = $true; minimumTlsVersion = 'TLS1_2'; publicNetworkAccess = 'Enabled'; networkAcls = @{ defaultAction = 'Allow' } } }
                    }
                    'Microsoft.Insights/components' { @{ id = '/insights'; properties = @{ WorkspaceResourceId = '/logs'; DisableLocalAuth = $false } } }
                    'Microsoft.OperationalInsights/workspaces' { @{ id = '/logs'; properties = @{ features = @{ disableLocalAuth = $true } } } }
                }
            }
            Mock Get-ReadyResource { @{ identity = @{ type = 'SystemAssigned'; principalId = 'project-msi' }; properties = @{ provisioningState = 'Succeeded' } } }
            Mock Get-ReadyConnection { @{ properties = @{ metadata = @{ ApplicationInsightsConnectionString = 'routing-value-not-for-reports' } } } }
            Mock Get-ReadyRoles {
                @(@{ properties = @{ principalId = 'participant'; principalType = 'User'; scope = $Context.Scope
                    roleDefinitionId = '/roles/8e3af657-a8ff-443c-a75c-2fe8c4bcb635' } })
            }
            Mock Assert-ReadyRole {}
        }

        It 'accepts the provisioned telemetry settings and rejects disabled Application Insights local auth' {
            $results = @(Test-ReadyCommon $context 1 @('lab1') @())
            ($results | Where-Object Check -eq 'Shared storage and telemetry').Status | Should -Be 'Pass'
            Mock Get-ReadySingleton {
                if ($Type -eq 'Microsoft.Insights/components') {
                    return @{ id = '/insights'; properties = @{ WorkspaceResourceId = '/logs'; DisableLocalAuth = $true } }
                }
                if ($Type -eq 'Microsoft.OperationalInsights/workspaces') {
                    return @{ id = '/logs'; properties = @{ features = @{ disableLocalAuth = $true } } }
                }
                if ($Type -eq 'Microsoft.Storage/storageAccounts') {
                    return @{ id = '/storage'; name = 'st'; properties = @{ provisioningState = 'Succeeded'; allowSharedKeyAccess = $false; allowBlobPublicAccess = $false
                            supportsHttpsTrafficOnly = $true; minimumTlsVersion = 'TLS1_2'; publicNetworkAccess = 'Enabled'; networkAcls = @{ defaultAction = 'Allow' } } }
                }
                return @{ id = '/account'; identity = @{ type = 'SystemAssigned'; principalId = 'account-msi' }; kind = 'AIServices'
                    properties = @{ provisioningState = 'Succeeded'; allowProjectManagement = $true; disableLocalAuth = $true; publicNetworkAccess = 'Enabled'; customSubDomainName = 'foundry' } }
            }
            $results = @(Test-ReadyCommon $context 1 @('lab1') @())
            ($results | Where-Object Check -eq 'Shared storage and telemetry').Status | Should -Be 'Fail'
        }

        It 'checks project Blob Data Contributor independently of participant Owner and Foundry User' {
            Mock Assert-ReadyRole {
                if ($Principal -eq 'project-msi' -and $Roles -contains 'ba92f5b4-2d11-453d-a403-e96b0029c9fe') {
                    Assert-Ready $false 'Missing project upload role'
                }
            }
            $results = @(Test-ReadyCommon $context 1 @('lab1') @())
            ($results | Where-Object Check -eq 'File upload/storage access: lab1 identity').Status | Should -Be 'Fail'
            ($results | Where-Object Check -eq 'Participant direct role assignments').Status | Should -Be 'Pass'
            $results.Detail -join ' ' | Should -Not -Match 'routing-value-not-for-reports'
        }

        It 'requires participant Blob access for upload labs without requiring it for deployment-only lab4' {
            $null = Test-ReadyCommon $context 3 @('lab3') @()
            Should -Invoke Assert-ReadyRole -Times 1 -Exactly -ParameterFilter {
                $Principal -eq 'participant' -and $Scope -eq '/storage' -and $Roles -contains 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
            }
            $null = Test-ReadyCommon $context 4 @('lab4-dev') @()
            # Only lab3 generated the project-upload grant check, not the subsequent lab4 run.
            Should -Invoke Assert-ReadyRole -Times 1 -Exactly -ParameterFilter {
                $Principal -eq 'project-msi' -and $Scope -eq '/storage' -and $Roles -contains 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
            }
        }
    }
}

Describe 'Documented lab-specific readiness' {
    InModuleScope Readiness {
        BeforeEach {
            $script:context = @{
                SubscriptionId = '00000000-0000-0000-0000-000000000001'; ResourceGroupName = 'rg-test'
                Scope = '/rg'; Cache = @{}; FoundryHost = 'foundry.services.ai.azure.com'; SearchHost = 'srch.search.windows.net'
                BlobHost = 'st.blob.core.windows.net'
                Account = @{ id = '/account' }; Storage = @{ id = '/storage' }; Participants = @('participant')
                Insights = @{ id = '/insights' }; 'Project:lab5' = @{ id = '/account/projects/lab5' }
                CallsEndpoint = 'https://function.azurewebsites.net/runtime/webhooks/mcp'
                KnowledgeEndpoint = 'https://srch.search.windows.net/knowledgebases/lab5-support-knowledge/mcp?api-version=2026-11-01-preview'
            }
            Mock Invoke-ReadinessGet { $null }
            Mock Get-ReadyResource { throw [InvalidOperationException]::new('Fixture resource absent') }
            Mock Get-ReadySingleton { throw [InvalidOperationException]::new('Fixture resource absent') }
            Mock Get-ReadyRoles { @() }
            Mock Get-ReadyConnection { @{ properties = @{ target = '' } } }
            Mock Get-ReadyVersions { @() }
        }

        It 'reports the prepared agent unsafe when write tools no longer require explicit approval' {
            Mock Get-ReadyAgent {
                $file = if ($Name -eq 'lab5-support-agent') { 'support-agent.json' } else { 'support-agent-copilot.json' }
                $definition = Get-Content (Join-Path $script:Root "lab5\agents\$file") -Raw | ConvertFrom-Json -AsHashtable
                $definition.model = $script:Models.chat.name
                $definition.rai_config.rai_policy_name = '/account/raiPolicies/customer-support-guardrail'
                foreach ($tool in $definition.tools) {
                    switch ($tool['server_label']) {
                        'support-calls' { $tool.server_url = $Context.CallsEndpoint; $tool.require_approval = 'never' }
                        'knowledge-base' { $tool.server_url = $Context.KnowledgeEndpoint }
                    }
                }
                @{ definition = $definition }
            }
            $results = @(Test-ReadyLab5 $context)
            @($results | Where-Object { $_.Check -like 'Prepared agent tools*' -and $_.Status -eq 'Fail' }).Count | Should -Be 2
        }

        It 'checks Lab 1 File Search APIs read-only without creating portal artifacts' {
            $context['Project:lab1'] = @{ id = '/account/projects/lab1' }
            Mock Invoke-ReadinessGet {
                @{ data = @() }
            }
            $results = @(Test-ReadyLab1 $context)
            ($results | Where-Object Check -eq 'Read-only File Search and Toolbox API prerequisites').Status | Should -Be 'Pass'
            Should -Invoke Invoke-ReadinessGet -Times 3 -Exactly
            ($results | Where-Object Status -eq 'Manual').Count | Should -Be 1
        }

        It 'reports a wrong policy effect rather than accepting assignment existence' {
            Mock Get-ReadyResource {
                @{ properties = @{
                    policyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/8791d062-ba96-4c34-b604-8538f7e30ca0'
                    scope = '/rg'; enforcementMode = 'Default'; parameters = @{
                        effect = @{ value = 'Audit' }; denyPreviewModels = @{ value = $true }; onlyAllowDirectFromAzure = @{ value = $true }
                    }
                } }
            }
            $result = @(Test-ReadyPolicies $context)
            ($result | Where-Object Check -eq 'Model eligibility Deny policy').Status | Should -Be 'Fail'
        }

        It 'checks the exact 100000-ticket baseline threshold, not mere index existence' {
            $context['Project:lab1'] = @{ identity = @{ principalId = 'project' } }
            $context.Account.identity = @{ principalId = 'account' }
            Mock Get-ReadySingleton { @{
                id = '/search'; name = 'srch'; identity = @{ principalId = 'search' }; sku = @{ name = 'serverless' }
                properties = @{ provisioningState = 'succeeded'; disableLocalAuth = $true; publicNetworkAccess = 'Enabled'; semanticSearch = 'free' }
            } }
            Mock Assert-ReadyRole {}
            Mock Invoke-ReadinessGet {
                if ($Uri -like '*/docs/$count*') { return 99999 }
                if ($Uri -like '*/indexes/bootcamp-baseline-v1?*') {
                    return @{ fields = @(
                        @{ name = 'ticket_id'; key = $true; retrievable = $true },
                        @{ name = 'initial_message'; searchable = $true; retrievable = $true },
                        @{ name = 'agent_first_reply'; searchable = $true; retrievable = $true },
                        @{ name = 'resolution_summary'; searchable = $true; retrievable = $true }
                    ) }
                }
                throw 'Unexpected request'
            }
            $results = @(Test-ReadySearch $context 1 'lab1' -Baseline)
            ($results | Where-Object Check -eq 'Search service and identity access').Status | Should -Be 'Pass'
            $failed = $results | Where-Object Check -eq 'Baseline connection and 100000 searchable tickets'
            $failed.Status | Should -Be 'Fail'
            $failed.Detail | Should -Match '99999'
        }

        It 'validates registered dataset content against all eight reviewed cases' {
            $spec = $script:Expect.projects.lab3.datasets.golden
            $path = Join-Path $script:Root $spec.answerKey
            $script:datasetText = Get-Content $path -Raw
            Mock Invoke-ReadinessGet {
                if ($Raw) { return $script:datasetText }
                @{ type = 'uri_file'; connectionName = 'bootcamp-evals-storage'; dataUri = 'https://st.blob.core.windows.net/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl' }
            }
            $result = @(Test-ReadyDataset $context 3 'lab3' $spec)
            $result.Status | Should -Be 'Pass'
            $script:datasetText = $script:datasetText.Replace('"W1"', '"W2"')
            $result = @(Test-ReadyDataset $context 3 'lab3' $spec)
            $result.Status | Should -Be 'Fail'
        }

        It 'falls back to the dataset list when a single-item GET returns 401' {
            $spec = $script:Expect.projects.lab3.datasets.golden
            Mock Invoke-ReadinessGet {
                if ($Uri -like '*versions/1*') { throw [IO.IOException]::new('GET returned HTTP 401; access unverified.') }
                @{ data = @(@{ name = $spec.name; version = $spec.version }) }
            }
            $item = Get-ReadinessItemOrListedMatch $context `
                'https://foundry/api/projects/lab3/datasets/lab03-support-golden-jsonl-v2/versions/1?api-version=v1' `
                'https://foundry/api/projects/lab3/datasets?api-version=v1&limit=100' 'https://ai.azure.com/' `
                -Match ({ $_.name -ceq $spec.name -and [string]$_.version -ceq [string]$spec.version }.GetNewClosure())
            $item.name | Should -Be $spec.name
            $item.version | Should -Be $spec.version
        }

        It 'fails a guardrail with any required output PII filter absent' {
            Mock Get-ReadyResource {
                if ($Id -like '*/raiPolicies/customer-support-guardrail') {
                    return @{ properties = @{ mode = 'Blocking'; basePolicyName = 'Microsoft.DefaultV2'; contentFilters = @() } }
                }
                throw [InvalidOperationException]::new('Fixture resource absent')
            }
            $results = @(Test-ReadyLab5 $context)
            ($results | Where-Object Check -eq 'Synchronous blocking output PII guardrail').Status | Should -Be 'Fail'
        }

        It 'does not treat a gateway connection as proof of external gateway readiness' {
            $results = @(Test-ReadyLab6 $context)
            @($results | Where-Object { $_.Check -like 'Shared gateway aliases*' -and $_.Status -eq 'Fail' }).Count | Should -Be 1
            @($results | Where-Object Status -eq 'Manual').Count | Should -Be 1
        }

        It 'runs all six lab dispatches and does not require participant-created agents in labs1,2,6' {
            Mock Test-ReadyCommon {}
            Mock Test-ReadySearch {}
            Mock Test-ReadyDataset {}
            Mock Test-ReadyPolicies {}
            Mock Test-ReadyLab5 { Add-ReadinessCheck $Context 5 'Lab5 dispatched' {} }
            Mock Test-ReadyLab6 { Add-ReadinessCheck $Context 6 'Lab6 dispatched' {} }
            Mock Get-ReadyAgent { throw [InvalidOperationException]::new('Missing baseline') }
            Mock Get-ReadinessList { @() }
            $results = @(foreach ($lab in 1..6) {
                Test-LabReadiness $lab $context.SubscriptionId $context.ResourceGroupName -Context $context
            })
            @($results.Lab | Sort-Object -Unique) | Should -Be @(1, 2, 3, 4, 5, 6)
            Should -Invoke Get-ReadyAgent -Times 0 -ParameterFilter { $Project -in 'lab1', 'lab2', 'lab6' }
            ($results | Where-Object Check -eq 'Lab6 dispatched').Status | Should -Be 'Pass'
        }

        It 'keeps dispatching later labs after an unexpected failed dependency' {
            Mock Test-ReadyCommon { throw [IO.IOException]::new('Dependency is inaccessible') }
            $results = @(foreach ($lab in 1..6) {
                Test-LabReadiness $lab $context.SubscriptionId $context.ResourceGroupName -Context $context
            })
            $results.Count | Should -Be 6
            @($results.Status | Sort-Object -Unique) | Should -Be @('Error')
            @($results.Lab) | Should -Be @(1, 2, 3, 4, 5, 6)
        }
    }
}

Describe 'All-labs command-line reporting' {
    It 'reports six errors with valid JSON and exits nonzero when Azure authentication fails' {
        $output = & pwsh -NoProfile -Command "function global:az { `$global:LASTEXITCODE = 1 }; & '$script:Runner' -SubscriptionId '00000000-0000-0000-0000-000000000001' -ResourceGroupName rg-test -Json"
        $LASTEXITCODE | Should -Be 1
        $report = $output -join "`n" | ConvertFrom-Json
        $report.Status | Should -Be 'Failed'
        $report.Checks.Count | Should -Be 6
        $report.FailedChecks | Should -Be 6
        @($report.Checks.Lab) | Should -Be @(1, 2, 3, 4, 5, 6)
    }

    It 'reports incomplete and exits 2 rather than green when only manual evidence remains' {
        $fixtureRunner = Join-Path $TestDrive 'Test-AllLabs.ps1'
        Copy-Item $script:Runner $fixtureRunner
        @'
function New-ReadinessContext { param($SubscriptionId, $ResourceGroupName); @{ Cache = @{} } }
function Test-LabReadiness {
    param($Lab, $SubscriptionId, $ResourceGroupName, $Context)
    [pscustomobject]@{ Lab = $Lab; Check = 'Live evidence'; Status = 'Manual'; Detail = 'Requires portal' }
}
Export-ModuleMember -Function New-ReadinessContext, Test-LabReadiness
'@ | Set-Content (Join-Path $TestDrive 'Readiness.psm1')
        $output = & pwsh -NoProfile -File $fixtureRunner -SubscriptionId '00000000-0000-0000-0000-000000000001' -ResourceGroupName rg-test -Json
        $LASTEXITCODE | Should -Be 2
        $report = $output -join "`n" | ConvertFrom-Json
        $report.Status | Should -Be 'Incomplete'
        $report.ManualChecks | Should -Be 6
        $report.FailedChecks | Should -Be 0
    }
}
