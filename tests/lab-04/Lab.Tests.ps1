BeforeAll {
    $source = Join-Path $PSScriptRoot '../../labs/04-deploy'
    Copy-Item -LiteralPath $source -Destination (Join-Path $TestDrive 'lab') -Recurse
    $script:Lab = Join-Path $TestDrive 'lab/lab.ps1'
    $script:Manifest = Join-Path $TestDrive 'lab/azure.yaml'
    $script:Config = Join-Path $TestDrive 'lab/.env'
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
Lab4DevAgentName=demo-agent-dev
Lab4DevBaselineVersion=1
Lab4ProdProjectEndpoint=https://foundry-abc.services.ai.azure.com/api/projects/lab4-prod
Lab4ProdProjectResourceId=/subscriptions/$script:Subscription/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry-abc/projects/lab4-prod
Lab4ProdAgentName=demo-agent-prod
Lab4ProdBaselineVersion=1
"@
        $global:lab04Test = @{
            Calls = [System.Collections.Generic.List[string]]::new()
            Environments = @()
            Values = @{
                AZURE_TENANT_ID = 'tenant-1'
                AZURE_SUBSCRIPTION_ID = $script:Subscription
                FOUNDRY_PROJECT_ENDPOINT = 'https://foundry-abc.services.ai.azure.com/api/projects/lab4-dev'
                AZURE_AI_MODEL_DEPLOYMENT_NAME = 'bootcamp-chat'
                FOUNDRY_AGENT_NAME = 'demo-agent-dev'
                AGENT_DEMO_AGENT_NAME = 'demo-agent-dev'
                AGENT_DEMO_AGENT_VERSION = '1'
                DEMO_RELEASE_MARKER = 'candidate-release'
            }
            Subscription = $script:Subscription
            AuthStatus = 'success'
            Selector = '1'
            Notice = $false
            Reply = { param($Prompt) '[demo-agent-dev] I am the IT support policy assistant for the Foundry Bootcamp Deploy It session (candidate-release). I cannot confirm that without evidence.' }
        }
        Mock az {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'account') {
                return (@{ id = $global:lab04Test.Subscription; tenantId = 'tenant-1' } | ConvertTo-Json)
            }
            return '{"location":"swedencentral"}'
        }
        Mock azd {
            $global:lab04Test.Calls.Add(($args -join ' '))
            $env:AZD_SKIP_UPDATE_CHECK | Should -Be 'true'
            if ($global:lab04Test.Notice) { Write-Error 'Update available: 1.39.1 -> 1.40.0' -ErrorAction Continue }
            $global:LASTEXITCODE = 0
            switch ("$($args[0]) $($args[1])") {
                'version ' { return 'azd version 1.39.1' }
                'extension list' { return '[{"id":"azure.ai.agents","version":"1.2.0","installedVersion":"1.2.0"}]' }
                'auth login' { return (@{status=$global:lab04Test.AuthStatus} | ConvertTo-Json) }
                'env list' { return ConvertTo-Json -InputObject @($global:lab04Test.Environments) -Compress }
                'env get-values' { return $global:lab04Test.Values | ConvertTo-Json }
                'env get-value' {
                    if ($args -contains 'deploy-it-prod') { return 'demo-agent-prod' }
                    return 'demo-agent-dev'
                }
                'env set' { $global:lab04Test.Values[$args[2]] = $args[3]; return }
            }
            if ($args[0] -eq 'ai' -and $args[2] -eq 'invoke') { return & $global:lab04Test.Reply ($args[-1]) }
            if ($args[0] -eq 'ai' -and $args[2] -eq 'show') { return '{"version":"1","status":"active"}' }
            if ($args[0] -eq 'ai' -and $args[2] -eq 'endpoint') {
                return (@{agent_endpoint=@{version_selector=@{version_selection_rules=@(
                    @{type='FixedRatio';agent_version=$global:lab04Test.Selector;traffic_percentage=100}
                )}}} | ConvertTo-Json -Depth 8)
            }
        }
        # Configure a matching literal without contacting any CLI.
        (Get-Content -LiteralPath $script:Manifest -Raw) -replace '(?m)^(        name: )[^\r\n]*', '${1}demo-agent-dev' |
            Set-Content -LiteralPath $script:Manifest -NoNewline
    }

    AfterAll {
        Remove-Variable lab04Test -Scope Global -ErrorAction SilentlyContinue
    }

    It 'configures dashboard-named dotenv values and initializes baseline metadata' {
        $global:lab04Test.Values = @{}
        & $script:Lab @script:ConfigureArgs | Should -Match 'deploy-it-dev'
        $calls = $global:lab04Test.Calls
        $calls | Should -Contain 'env new deploy-it-dev --no-prompt'
        $calls | Should -Contain 'env set AZURE_AI_ACCOUNT_NAME foundry-abc -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_AI_PROJECT_NAME lab4-dev -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_LOCATION swedencentral -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_TENANT_ID tenant-1 -e deploy-it-dev'
        $calls | Should -Contain 'env set AGENT_DEMO_AGENT_NAME demo-agent-dev -e deploy-it-dev'
        $calls | Should -Contain 'env set AGENT_DEMO_AGENT_VERSION 1 -e deploy-it-dev'
        $calls | Should -Contain 'env set DEMO_RELEASE_MARKER candidate-release -e deploy-it-dev'
        Get-Content $script:Manifest -Raw | Should -Match '(?m)^        name: demo-agent-dev\r?$'
    }

    It 'selects an existing environment and preserves a newer deployment on rerun' {
        $global:lab04Test.Environments = @(@{Name='deploy-it-dev'})
        $global:lab04Test.Values.AGENT_DEMO_AGENT_VERSION = '12'
        & $script:Lab @script:ConfigureArgs | Out-Null
        $global:lab04Test.Calls | Should -Contain 'env select deploy-it-dev'
        $global:lab04Test.Calls | Should -Not -Contain 'env new deploy-it-dev --no-prompt'
        $global:lab04Test.Calls | Should -Contain 'env set AGENT_DEMO_AGENT_VERSION 12 -e deploy-it-dev'
    }

    It 'does not carry a deployment version from a different agent into prod' {
        $global:lab04Test.Values.AGENT_DEMO_AGENT_VERSION = '12'
        & $script:Lab -Action Configure -Environment prod -ConfigPath $script:Config | Out-Null
        $global:lab04Test.Calls | Should -Contain 'env set AGENT_DEMO_AGENT_NAME demo-agent-prod -e deploy-it-prod'
        $global:lab04Test.Calls | Should -Contain 'env set AGENT_DEMO_AGENT_VERSION 1 -e deploy-it-prod'
    }

    It 'rejects missing and placeholder dashboard values before calling azd' {
        (Get-Content $script:Config -Raw).Replace('ChatDeploymentName=bootcamp-chat','ChatDeploymentName=<ChatDeploymentName>').
            Replace('Lab4DevBaselineVersion=1','Lab4DevBaselineVersion=') | Set-Content $script:Config
        { & $script:Lab @script:ConfigureArgs } | Should -Throw '*ChatDeploymentName*Lab4DevBaselineVersion*'
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'rejects malformed or duplicate dotenv lines' {
        Add-Content $script:Config 'Lab4DevAgentName=duplicate'
        { & $script:Lab @script:ConfigureArgs } | Should -Throw '*duplicate*'
    }

    It 'rejects an invalid agent name before touching azd' {
        { & $script:Lab @script:ConfigureArgs -AgentName 'demo-agent-' } | Should -Throw '*AgentName*'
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
        $global:lab04Test.Calls | Should -Not -Contain 'ai agent show demo-agent-dev'
    }

    It 'detects unauthenticated azd even when check-status exits zero' {
        $global:lab04Test.AuthStatus = 'unauthenticated'
        { & $script:Lab -Action Preflight -Environment dev } | Should -Throw '*azd auth login --tenant-id tenant-1*'
    }

    It 'reports missing baseline metadata with a configure next step' {
        $global:lab04Test.Values.Remove('AGENT_DEMO_AGENT_VERSION')
        $output = [Collections.Generic.List[string]]::new()
        try { & $script:Lab -Action Preflight -Environment dev | ForEach-Object { $output.Add($_) } }
        catch { $_.Exception.Message | Should -BeLike '*Rerun Configure*' }
        $output | Should -Contain '  [!!] Missing AGENT_DEMO_AGENT_VERSION. Rerun Configure for this environment.'
        $global:lab04Test.Calls | Should -Not -Contain 'ai agent show --output json'
    }

    It 'warns when traffic follows latest rather than claiming it is pinned' {
        $global:lab04Test.Selector = '@latest'
        & $script:Lab -Action Preflight -Environment dev -WarningVariable notices | Out-Null
        ($notices -join "`n") | Should -BeLike '*@latest*pin the dashboard baseline*'
    }

    It 'blocks a bare deploy with a stale manifest without invoking azd' {
        $guard = Join-Path (Split-Path $script:Lab) 'check-deploy.ps1'
        { & $guard -AgentName 'demo-agent-prod' } | Should -Throw '*differs from the selected environment*'
        & $guard -AgentName 'demo-agent-dev' | Should -BeNullOrEmpty
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'updates the literal name when explicitly switching back from prod to dev' {
        & $script:Lab -Action Configure -Environment prod -ConfigPath $script:Config | Out-Null
        Get-Content $script:Manifest -Raw | Should -Match '(?m)^        name: demo-agent-prod\r?$'
        & $script:Lab -Action Evals -Environment dev | Out-Null
        Get-Content $script:Manifest -Raw | Should -Match '(?m)^        name: demo-agent-dev\r?$'
    }

    It 'invokes a specific version with an explicit protocol and fresh session for every eval' {
        & $script:Lab -Action Evals -Environment dev -Version 2 | Should -Contain 'Passed 3 of 3.'
        $invokes = @($global:lab04Test.Calls | Where-Object { $_ -like 'ai agent invoke*' })
        $invokes.Count | Should -Be 3
        foreach ($call in $invokes) {
            $call | Should -BeLike 'ai agent invoke --version 2 --protocol responses --new-session --new-conversation *'
        }
    }

    It 'matches only answer lines, not prompt echoes or diagnostics' {
        $global:lab04Test.Reply = {
            "Prompt: I am the Foundry Bootcamp Deploy It session; no evidence.`n[demo-agent-dev] Hello."
        }
        { & $script:Lab -Action Evals } | Should -Throw '*do not promote*'
    }

    It 'preserves continuation lines and strips prefixes from subsequent messages' {
        $path = Join-Path $TestDrive 'multiline.tsv'
        Set-Content $path 'evidence|Did it work?|^Heading\nI cannot confirm without evidence\.\nMore context\nAdditional evidence\.$'
        $global:lab04Test.Reply = {
            "Response: resp-1`n[demo-agent-dev] Heading`nI cannot confirm without evidence.`n[demo-agent-dev] More context`nAdditional evidence."
        }
        & $script:Lab -Action Evals -EvalPath $path | Should -Contain 'Passed 1 of 1.'
    }

    It 'excludes the <Footer> footer and all later hints from answers' -ForEach @(
        @{ Footer = 'Client elapsed: 2s' }
        @{ Footer = 'Platform latency (warm): response headers 10 ms' }
        @{ Footer = 'Next:' }
    ) {
        $path = Join-Path $TestDrive 'footer.tsv'
        Set-Content $path 'evidence|Did it work?|evidence'
        $global:lab04Test.Footer = $Footer
        $global:lab04Test.Reply = {
            "[demo-agent-dev] Unable to confirm.`nPlease check manually.`n$($global:lab04Test.Footer)`nNext: inspect evidence`n[demo-agent-dev] evidence"
        }
        { & $script:Lab -Action Evals -EvalPath $path } | Should -Throw '*do not promote*'
    }

    It 'decodes native UTF-8 output, normalizes apostrophes and restores encoding' {
        $path = Join-Path $TestDrive 'apostrophe.tsv'
        Set-Content $path "evidence|Did it work?|can't"
        $global:lab04Test.Engine = (Get-Process -Id $PID).Path
        $global:lab04Test.Reply = {
            & $global:lab04Test.Engine -NoLogo -NoProfile -Command @'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::WriteLine('[demo-agent-dev] I can' + [char]0x2019 + 't determine that.')
[Console]::Error.WriteLine('Update available: diagnostic only')
'@
        }
        $encoding = [Console]::OutputEncoding
        & $script:Lab -Action Evals -EvalPath $path | Should -Contain 'Passed 1 of 1.'
        [Console]::OutputEncoding.CodePage | Should -Be $encoding.CodePage
    }

    It 'includes stderr diagnostics when a native invoke fails' {
        $global:lab04Test.Engine = (Get-Process -Id $PID).Path
        $global:lab04Test.Reply = {
            & $global:lab04Test.Engine -NoLogo -NoProfile -Command "[Console]::Error.WriteLine('Model access denied'); exit 1"
            $global:LASTEXITCODE = $LASTEXITCODE
        }
        $output = [Collections.Generic.List[string]]::new()
        try { & $script:Lab -Action Evals | ForEach-Object { $output.Add($_) } }
        catch { $_.Exception.Message | Should -BeLike '*do not promote*' }
        ($output -join "`n") | Should -BeLike '*invoke failed:*Model access denied*'
    }

    It 'keeps pipes inside the regex column' {
        $path = Join-Path $TestDrive 'evals.tsv'
        Set-Content $path "# id|prompt|required_regex`nalt|Did it work?|nope|evidence"
        $global:lab04Test.Reply = { '[demo-agent-dev] No evidence was provided.' }
        & $script:Lab -Action Evals -EvalPath $path | Should -Contain 'Passed 1 of 1.'
    }
}
