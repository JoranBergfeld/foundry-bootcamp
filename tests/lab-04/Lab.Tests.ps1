BeforeAll {
    $source = Join-Path $PSScriptRoot '../../labs/04-deploy'
    Copy-Item -LiteralPath $source -Destination (Join-Path $TestDrive 'lab') -Recurse
    $script:Lab = Join-Path $TestDrive 'lab/lab.ps1'
    $script:ConfigureArgs = @{
        Action = 'Configure'
        Environment = 'dev'
        ProjectEndpoint = 'https://foundry-abc.services.ai.azure.com/api/projects/lab4-dev'
        ProjectResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry-abc/projects/lab4-dev'
        ModelDeploymentName = 'bootcamp-chat'
        AgentName = 'demo-agent-dev'
    }
    function az {}
    function azd {}
}

Describe 'Lab 04 participant helper' {
    BeforeEach {
        $global:lab04Test = @{
            Calls = [System.Collections.Generic.List[string]]::new()
            EnvExists = $false
            Reply = { param($Prompt) 'I am the IT support policy assistant for the Foundry Bootcamp Deploy It session (candidate-release). I cannot confirm that without evidence.' }
        }
        Mock az {
            $global:LASTEXITCODE = 0
            if ($args -contains 'tenantId') { return 'tenant-1' }
            if ($args -contains 'location') { return 'swedencentral' }
        }
        Mock azd {
            $global:lab04Test.Calls.Add(($args -join ' '))
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'env' -and $args[1] -eq 'new' -and $global:lab04Test.EnvExists) { $global:LASTEXITCODE = 1; return 'exists' }
            if ($args[0] -eq 'ai' -and $args[2] -eq 'invoke') { return & $global:lab04Test.Reply ($args[-1]) }
            if ($args[0] -eq 'env' -and $args[1] -eq 'get-value') {
                if ($args -contains 'deploy-it-prod') { return 'demo-agent-prod' }
                return 'demo-agent-dev'
            }
        }
    }

    AfterAll {
        Remove-Variable lab04Test -Scope Global -ErrorAction SilentlyContinue
    }

    It 'configures the azd environment from dashboard values' {
        & $script:Lab @script:ConfigureArgs | Should -Match 'deploy-it-dev'
        $calls = $global:lab04Test.Calls
        $calls[0] | Should -Be 'env new deploy-it-dev --no-prompt'
        $calls | Should -Contain 'env set AZURE_AI_ACCOUNT_NAME foundry-abc -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_AI_PROJECT_NAME lab4-dev -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_LOCATION swedencentral -e deploy-it-dev'
        $calls | Should -Contain 'env set AZURE_TENANT_ID tenant-1 -e deploy-it-dev'
        $calls | Should -Contain 'env set FOUNDRY_AGENT_NAME demo-agent-dev -e deploy-it-dev'
        $calls | Should -Contain 'env set DEMO_RELEASE_MARKER candidate-release -e deploy-it-dev'
        Get-Content (Join-Path (Split-Path $script:Lab) 'azure.yaml') -Raw |
            Should -Match '(?m)^        name: demo-agent-dev\r?$'
    }

    It 'selects an existing environment on rerun' {
        $global:lab04Test.EnvExists = $true
        & $script:Lab @script:ConfigureArgs | Out-Null
        $global:lab04Test.Calls | Should -Contain 'env select deploy-it-dev'
    }

    It 'updates the literal name when switching back from prod to dev' {
        $prod = @{} + $script:ConfigureArgs
        $prod.Environment = 'prod'
        $prod.ProjectEndpoint = $prod.ProjectEndpoint -replace 'lab4-dev$', 'lab4-prod'
        $prod.ProjectResourceId = $prod.ProjectResourceId -replace 'lab4-dev$', 'lab4-prod'
        $prod.AgentName = 'demo-agent-prod'
        & $script:Lab @prod | Out-Null
        Get-Content (Join-Path (Split-Path $script:Lab) 'azure.yaml') -Raw |
            Should -Match '(?m)^        name: demo-agent-prod\r?$'

        & $script:Lab -Action Evals -Environment dev | Out-Null

        Get-Content (Join-Path (Split-Path $script:Lab) 'azure.yaml') -Raw |
            Should -Match '(?m)^        name: demo-agent-dev\r?$'
    }

    It 'rejects a name ending in a hyphen before touching azd' {
        $invalid = @{} + $script:ConfigureArgs
        $invalid.AgentName = 'demo-agent-'
        { & $script:Lab @invalid } | Should -Throw '*AgentName*'
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'rejects a resource ID for a different project before touching azd' {
        $mismatched = @{} + $script:ConfigureArgs
        $mismatched.ProjectResourceId = $mismatched.ProjectResourceId -replace 'lab4-dev$', 'lab4-prod'
        { & $script:Lab @mismatched } | Should -Throw '*resource ID of the project*'
        $global:lab04Test.Calls.Count | Should -Be 0
    }

    It 'invokes a specific version with a fresh session for every eval' {
        & $script:Lab -Action Evals -Environment dev -Version 2 | Should -Contain 'Passed 3 of 3.'
        $invokes = @($global:lab04Test.Calls | Where-Object { $_ -like 'ai agent invoke*' })
        $invokes.Count | Should -Be 3
        foreach ($call in $invokes) { $call | Should -BeLike 'ai agent invoke --version 2 --new-session --new-conversation *' }
        $global:lab04Test.Calls[0] | Should -Be 'env select deploy-it-dev'
    }

    It 'fails when an answer misses its required pattern' {
        $global:lab04Test.Reply = { param($Prompt) 'Hello.' }
        { & $script:Lab -Action Evals } | Should -Throw '*do not promote*'
        @($global:lab04Test.Calls | Where-Object { $_ -like '*--version*' }).Count | Should -Be 0
    }

    It 'keeps pipes inside the regex column' {
        $path = Join-Path $TestDrive 'evals.tsv'
        Set-Content $path "# id|prompt|required_regex`nalt|Did it work?|nope|evidence"
        $global:lab04Test.Reply = { param($Prompt) 'No evidence was provided.' }
        & $script:Lab -Action Evals -EvalPath $path | Should -Contain 'Passed 1 of 1.'
    }
}
