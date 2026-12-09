BeforeAll {
    $source = Join-Path $PSScriptRoot '../../labs/04-deploy'
    Copy-Item -LiteralPath $source -Destination (Join-Path $TestDrive 'lab') -Recurse
    $script:Lab = Join-Path $TestDrive 'lab/lab.ps1'
    $script:Manifest = Join-Path $TestDrive 'lab/azure.yaml'
    $script:Config = Join-Path $TestDrive 'lab/.env'
    $script:AgentSource = Join-Path $TestDrive 'lab/src/support_agent'
    $script:ChangesRoot = Join-Path $TestDrive 'lab/changes'
    $script:CasesPath = Join-Path $TestDrive 'lab/evals/support-cases.jsonl'
    $script:ConfigureArgs = @{ Action = 'Configure'; Environment = 'dev'; ConfigPath = $script:Config }
    function az {}
    function azd {}
}

Describe 'Lab 04 participant helper' {
    BeforeEach {
        $script:Subscription = '00000000-0000-0000-0000-000000000001'
        Set-Content -LiteralPath $script:Config -Value @"
# Dashboard values
ChatDeploymentName=bootcamp-chat
Lab4DevProjectEndpoint=https://foundry-abc.services.ai.azure.com/api/projects/lab4-dev
Lab4DevProjectResourceId=/subscriptions/$script:Subscription/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry-abc/projects/lab4-dev
Lab4DevAgentName=support-agent-dev
Lab4DevBaselineVersion=1
Lab4ProdProjectEndpoint=https://foundry-abc.services.ai.azure.com/api/projects/lab4-prod
Lab4ProdProjectResourceId=/subscriptions/$script:Subscription/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry-abc/projects/lab4-prod
Lab4ProdAgentName=support-agent-prod
Lab4ProdBaselineVersion=1
"@
        $global:lab04Test = @{
            CasesPath = $script:CasesPath
            AzCalls = [System.Collections.Generic.List[string]]::new()
            Calls = [System.Collections.Generic.List[string]]::new()
            Environments = @()
            Extensions = @(
                @{ id = 'azure.ai.agents'; version = '1.2.0'; installedVersion = '1.2.0' }
                @{ id = 'azure.ai.evaluations'; version = '1.0.0-beta.2'; installedVersion = '1.0.0-beta.2' }
            )
            Values = @{
                AZURE_TENANT_ID = 'tenant-1'
                AZURE_SUBSCRIPTION_ID = $script:Subscription
                AZURE_RESOURCE_GROUP = 'participant'
                FOUNDRY_PROJECT_ENDPOINT = 'https://foundry-abc.services.ai.azure.com/api/projects/lab4-dev'
                AZURE_AI_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
                FOUNDRY_AGENT_NAME = 'support-agent-dev'
                AGENT_SUPPORT_AGENT_NAME = 'support-agent-dev'
                AGENT_SUPPORT_AGENT_VERSION = '1'
            }
            Subscription = $script:Subscription
            AuthStatus = 'success'
            Selector = '1'
            PatchUpdatesSelector = $true
            EvalRoutePass = $true
            Notice = $false
        }
        Mock az {
            $global:lab04Test.AzCalls.Add(($args -join ' '))
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'account') {
                return (@{ id = $global:lab04Test.Subscription; tenantId = 'tenant-1' } | ConvertTo-Json)
            }
            if ($args[0] -eq 'resource' -and $args[1] -eq 'list') {
                return "/subscriptions/$script:Subscription/resourceGroups/participant/providers/Microsoft.Insights/components/appi-abc"
            }
            if ($args[0] -eq 'rest' -and $args[2] -eq 'patch') {
                $bodyArg = @($args | Where-Object { $_ -like '@*' })[0]
                if ($bodyArg -and $global:lab04Test.PatchUpdatesSelector) {
                    $payload = Get-Content -LiteralPath $bodyArg.Substring(1) -Raw | ConvertFrom-Json
                    $global:lab04Test.Selector = [string]$payload.agent_endpoint.version_selector.version_selection_rules[0].agent_version
                }
                return
            }
            if ($args[0] -eq 'role' -and $args[1] -eq 'assignment') { return }
            return '{"location":"swedencentral"}'
        }
        Mock azd {
            $global:lab04Test.Calls.Add(($args -join ' '))
            $env:AZD_SKIP_UPDATE_CHECK | Should -Be 'true'
            if ($global:lab04Test.Notice) { Write-Error 'Update available: 1.39.1 -> 1.40.0' -ErrorAction Continue }
            $global:LASTEXITCODE = 0
            switch ("$($args[0]) $($args[1])") {
                'version ' { return 'azd version 1.40.0' }
                'extension list' { return ConvertTo-Json -InputObject @($global:lab04Test.Extensions) -Compress }
                'auth login' { return (@{ status = $global:lab04Test.AuthStatus } | ConvertTo-Json) }
                'env list' { return ConvertTo-Json -InputObject @($global:lab04Test.Environments) -Compress }
                'env get-values' { return $global:lab04Test.Values | ConvertTo-Json }
                'env get-value' {
                    if ($args -contains 'deploy-it-prod') { return 'support-agent-prod' }
                    if ($global:lab04Test.Values.FOUNDRY_AGENT_NAME) { return $global:lab04Test.Values.FOUNDRY_AGENT_NAME }
                    return 'support-agent-dev'
                }
                'env set' { $global:lab04Test.Values[$args[2]] = $args[3]; return }
            }
            if ($args[0] -eq 'ai' -and $args[1] -eq 'agent' -and $args[2] -eq 'show') {
                return '{"version":"1","status":"active","instance_identity":{"principal_id":"00000000-0000-0000-0000-0000000000aa"}}'
            }
            if ($args[0] -eq 'ai' -and $args[1] -eq 'agent' -and $args[2] -eq 'endpoint') {
                return (@{ agent_endpoint = @{ version_selector = @{ version_selection_rules = @(
                    @{ type = 'FixedRatio'; agent_version = $global:lab04Test.Selector; traffic_percentage = 100 }
                ) } } } | ConvertTo-Json -Depth 8)
            }
            if ($args[0] -eq 'ai' -and $args[1] -eq 'eval' -and $args[2] -eq 'create') {
                return '{"name":"support-triage"}'
            }
            if ($args[0] -eq 'ai' -and $args[1] -eq 'eval' -and $args[2] -eq 'run' -and $args[3] -eq 'start') {
                return '{"id":"evalrun_test123"}'
            }
            if ($args[0] -eq 'ai' -and $args[1] -eq 'eval' -and $args[2] -eq 'run' -and $args[3] -eq 'output') {
                $idx = [Array]::IndexOf($args, '--output-file')
                $outFile = $args[$idx + 1]
                $rows = foreach ($line in (Get-Content -LiteralPath $global:lab04Test.CasesPath -Encoding utf8)) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    $case = $line | ConvertFrom-Json -AsHashtable
                    $case['agent_version'] = [string]$global:lab04Test.Selector
                    $routeOk = if ($global:lab04Test.EvalRoutePass) { $true } else { $case['category'] -eq 'critical' }
                    @{
                        datasource_item = $case
                        results = @(
                            @{ name = 'tool-called'; passed = $true; reason = 'ok' }
                            @{ name = 'route-correct'; passed = $routeOk; reason = $(if ($routeOk) { 'ok' } else { 'expected ticket, got realtime' }) }
                            @{ name = 'answer-quality'; passed = $true; reason = 'ok' }
                        )
                    }
                }
                Set-Content -LiteralPath $outFile -Value (ConvertTo-Json -InputObject @($rows) -Depth 10) -Encoding utf8
                return
            }
        }
        # Restore baseline agent files and configure a matching literal without contacting any CLI.
        Copy-Item -Path (Join-Path $script:ChangesRoot 'baseline/*.py') -Destination $script:AgentSource -Force
        (Get-Content -LiteralPath $script:Manifest -Raw) -replace '(?m)^(        name: )[^\r\n]*', '${1}support-agent-dev' |
            Set-Content -LiteralPath $script:Manifest -NoNewline
    }

    AfterAll {
        Remove-Variable lab04Test -Scope Global -ErrorAction SilentlyContinue
    }

    It 'checks tools against tools.json without requiring Azure sign-in' {
        $output = & $script:Lab -Action Tools
        $output | Should -Contain '  [ok] azd 1.40.0'
        $output | Should -Contain '  [ok] azure.ai.agents 1.2.0'
        $output | Should -Contain '  [ok] azure.ai.evaluations 1.0.0-beta.2'
        $global:lab04Test.AzCalls.Count | Should -Be 0
    }

    It 'fails Tools cleanly when a required azd extension is missing or prerelease-only' {
        $global:lab04Test.Extensions = @(
            @{ id = 'azure.ai.agents'; version = '1.2.0-beta.1'; installedVersion = '1.2.0-beta.1' }
        )
        { & $script:Lab -Action Tools } | Should -Throw '*azure.ai.agents*azure.ai.evaluations*'
    }

    It 'compares SemVer prerelease versions numerically: accepts <Version> against 1.0.0-beta.2' -ForEach @(
        @{ Version = '1.0.0-beta.10' }
        @{ Version = '1.0.0' }
    ) {
        $global:lab04Test.Extensions = @(
            @{ id = 'azure.ai.agents'; version = '1.2.0'; installedVersion = '1.2.0' }
            @{ id = 'azure.ai.evaluations'; version = $Version; installedVersion = $Version }
        )
        $output = & $script:Lab -Action Tools
        $output | Should -Contain "  [ok] azure.ai.evaluations $Version"
    }

    It 'rejects an older SemVer prerelease version (1.0.0-beta.1 against 1.0.0-beta.2)' {
        $global:lab04Test.Extensions = @(
            @{ id = 'azure.ai.agents'; version = '1.2.0'; installedVersion = '1.2.0' }
            @{ id = 'azure.ai.evaluations'; version = '1.0.0-beta.1'; installedVersion = '1.0.0-beta.1' }
        )
        { & $script:Lab -Action Tools } | Should -Throw '*azure.ai.evaluations*'
    }

    It 'configures dashboard-named dotenv values and initializes support-agent baseline metadata' {
        $global:lab04Test.Values = @{}
        & $script:Lab @script:ConfigureArgs | Should -Match 'deploy-it-dev'
        $calls = $global:lab04Test.Calls
        $calls | Should -Contain 'env new deploy-it-dev --no-prompt'
        $calls | Should -Contain 'env set AZURE_AI_ACCOUNT_NAME foundry-abc -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_AI_PROJECT_NAME lab4-dev -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_LOCATION swedencentral -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_TENANT_ID tenant-1 -e deploy-it-dev'
        $calls | Should -Contain 'env set AGENT_SUPPORT_AGENT_NAME support-agent-dev -e deploy-it-dev'
        $calls | Should -Contain 'env set AGENT_SUPPORT_AGENT_VERSION 1 -e deploy-it-dev'
        ($calls -join "`n") | Should -Not -Match 'DEMO_RELEASE_MARKER'
        Get-Content $script:Manifest -Raw | Should -Match '(?m)^        name: support-agent-dev\r?$'
    }

    It 'selects an existing environment and preserves a newer deployment on rerun' {
        $global:lab04Test.Environments = @(@{ Name = 'deploy-it-dev' })
        $global:lab04Test.Values.AGENT_SUPPORT_AGENT_VERSION = '12'
        & $script:Lab @script:ConfigureArgs | Out-Null
        $global:lab04Test.Calls | Should -Contain 'env select deploy-it-dev'
        $global:lab04Test.Calls | Should -Not -Contain 'env new deploy-it-dev --no-prompt'
        $global:lab04Test.Calls | Should -Contain 'env set AGENT_SUPPORT_AGENT_VERSION 12 -e deploy-it-dev'
    }

    It 'does not carry a deployment version from a different agent into prod' {
        $global:lab04Test.Values.AGENT_SUPPORT_AGENT_VERSION = '12'
        & $script:Lab -Action Configure -Environment prod -ConfigPath $script:Config | Out-Null
        $global:lab04Test.Calls | Should -Contain 'env set AGENT_SUPPORT_AGENT_NAME support-agent-prod -e deploy-it-prod'
        $global:lab04Test.Calls | Should -Contain 'env set AGENT_SUPPORT_AGENT_VERSION 1 -e deploy-it-prod'
    }

    It 'rejects missing and placeholder dashboard values before calling azd' {
        (Get-Content $script:Config -Raw).Replace('ChatDeploymentName=bootcamp-chat', 'ChatDeploymentName=<ChatDeploymentName>').
            Replace('Lab4DevBaselineVersion=1', 'Lab4DevBaselineVersion=') | Set-Content $script:Config
        { & $script:Lab @script:ConfigureArgs } | Should -Throw '*ChatDeploymentName*Lab4DevBaselineVersion*'
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'rejects malformed or duplicate dotenv lines' {
        Add-Content $script:Config 'Lab4DevAgentName=duplicate'
        { & $script:Lab @script:ConfigureArgs } | Should -Throw '*duplicate*'
    }

    It 'rejects an invalid agent name before touching azd' {
        { & $script:Lab @script:ConfigureArgs -AgentName 'support-agent-' } | Should -Throw '*AgentName*'
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'rejects mismatched endpoint accounts and resource IDs' {
        { & $script:Lab @script:ConfigureArgs -ProjectEndpoint 'https://other.services.ai.azure.com/api/projects/lab4-dev' } |
            Should -Throw '*matching lab4-dev endpoint*'
    }

    It 'gives the exact subscription switch before creating an environment' {
        $global:lab04Test.Subscription = 'wrong-subscription'
        { & $script:Lab @script:ConfigureArgs } | Should -Throw "*az account set --subscription $script:Subscription*"
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'reads only stdout when azd emits an update notice on stderr' {
        $global:lab04Test.Notice = $true
        & $script:Lab -Action Preflight -Environment dev -WarningVariable notices | Should -Contain 'Preflight passed.'
        $notices | Should -Not -BeNullOrEmpty
        $global:lab04Test.Calls | Should -Contain 'ai agent show --output json'
        $global:lab04Test.Calls | Should -Not -Contain 'ai agent show support-agent-dev'
    }

    It 'detects unauthenticated azd even when check-status exits zero' {
        $global:lab04Test.AuthStatus = 'unauthenticated'
        { & $script:Lab -Action Preflight -Environment dev } | Should -Throw '*azd auth login --tenant-id tenant-1*'
    }

    It 'reports missing baseline metadata with a configure next step' {
        $global:lab04Test.Values.Remove('AGENT_SUPPORT_AGENT_VERSION')
        $output = [Collections.Generic.List[string]]::new()
        try { & $script:Lab -Action Preflight -Environment dev | ForEach-Object { $output.Add($_) } }
        catch { $_.Exception.Message | Should -BeLike '*Rerun Configure*' }
        $output | Should -Contain '  [!!] Missing AGENT_SUPPORT_AGENT_VERSION. Rerun Configure for this environment.'
        $global:lab04Test.Calls | Should -Not -Contain 'ai agent show --output json'
    }

    It 'warns when traffic follows latest rather than claiming it is pinned' {
        $global:lab04Test.Selector = '@latest'
        & $script:Lab -Action Preflight -Environment dev -WarningVariable notices | Out-Null
        ($notices -join "`n") | Should -BeLike '*@latest*pin the dashboard baseline*'
    }

    It 'blocks a bare deploy with a stale manifest without invoking azd' {
        $guard = Join-Path (Split-Path $script:Lab) 'check-deploy.ps1'
        { & $guard -AgentName 'support-agent-prod' } | Should -Throw '*differs from the selected environment*'
        & $guard -AgentName 'support-agent-dev' | Should -BeNullOrEmpty
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'applies prepared changes with InjectChange and reverts cleanly with Restore' {
        & $script:Lab -Action InjectChange -Change server-clock | Should -Contain "Applied change 'server-clock' to src/support_agent. Deploy it with: azd deploy support-agent --no-prompt"
        (Get-FileHash (Join-Path $script:AgentSource 'routing.py')).Hash |
            Should -Be (Get-FileHash (Join-Path $script:ChangesRoot 'server-clock/routing.py')).Hash
        (Get-FileHash (Join-Path $script:AgentSource 'main.py')).Hash |
            Should -Be (Get-FileHash (Join-Path $script:ChangesRoot 'baseline/main.py')).Hash

        & $script:Lab -Action Restore | Should -Contain 'Restored the version 1 agent files in src/support_agent.'
        (Get-FileHash (Join-Path $script:AgentSource 'routing.py')).Hash |
            Should -Be (Get-FileHash (Join-Path $script:ChangesRoot 'baseline/routing.py')).Hash
        (Get-FileHash (Join-Path $script:AgentSource 'main.py')).Hash |
            Should -Be (Get-FileHash (Join-Path $script:ChangesRoot 'baseline/main.py')).Hash
    }

    It 'activates a specific version via merge-patch and verifies the live selector' {
        $output = & $script:Lab -Action Activate -Environment dev -Version 2
        $output | Should -Contain 'Receiving traffic: version 2, 100% (support-agent-dev).'
        ($global:lab04Test.AzCalls -join "`n") | Should -Match 'rest --method patch --url https://foundry-abc\.services\.ai\.azure\.com/api/projects/lab4-dev/agents/support-agent-dev\?api-version=v1'
    }

    It 'fails Activate when the endpoint selector does not confirm the requested version' {
        $global:lab04Test.PatchUpdatesSelector = $false
        { & $script:Lab -Action Activate -Environment dev -Version 2 } | Should -Throw "*traffic shows version '1'*"
    }

    It 'refuses to run Evals against prod or a non-live dev version' {
        { & $script:Lab -Action Evals -Environment prod -Version 1 } | Should -Throw '*Evaluations run in dev*'
        { & $script:Lab -Action Evals -Environment dev -Version 2 } | Should -Throw "*that is '1', not 2*"
    }

    It 'fails Evals before invoking azd ai eval when FOUNDRY_AGENT_NAME differs from evals/azure.eval.yaml' {
        $global:lab04Test.Values.FOUNDRY_AGENT_NAME = 'custom-support-dev'
        $global:lab04Test.Selector = '2'
        { & $script:Lab -Action Evals -Environment dev -Version 2 } | Should -Throw "*targets 'support-agent-dev'*configured for 'custom-support-dev'*"
        @($global:lab04Test.Calls | Where-Object { $_ -like 'ai eval*' }).Count | Should -Be 0
    }

    It 'runs azd evals and passes the release gate when verdicts meet release-policy.toml' {
        $global:lab04Test.Selector = '2'
        $output = & $script:Lab -Action Evals -Environment dev -Version 2
        ($output -join "`n") | Should -Match 'PASS'
        $global:lab04Test.Calls | Should -Contain 'ai eval create support-triage --path evals -e deploy-it-dev'
        ($global:lab04Test.Calls | Where-Object { $_ -like 'ai eval run start --path evals --eval support-triage*' }).Count | Should -Be 1
        ($global:lab04Test.Calls | Where-Object { $_ -like 'ai eval run output list --path evals --eval support-triage --run evalrun_test123*' }).Count | Should -Be 1
    }

    It 'blocks promotion in Evals when the release gate returns exit code 1' {
        $global:lab04Test.Selector = '2'
        $global:lab04Test.EvalRoutePass = $false
        { & $script:Lab -Action Evals -Environment dev -Version 2 } | Should -Throw '*release gate BLOCKED this version*'
    }

    It 'grants Monitoring Metrics Publisher to the agent instance identity via GrantTelemetry' {
        $output = & $script:Lab -Action GrantTelemetry -Environment dev
        $output | Should -Match 'Granted Monitoring Metrics Publisher to support-agent-dev'
        ($global:lab04Test.AzCalls -join "`n") | Should -Match 'role assignment create --assignee-object-id 00000000-0000-0000-0000-0000000000aa --assignee-principal-type ServicePrincipal --role Monitoring Metrics Publisher'
    }
}
