BeforeAll {
    . (Join-Path $PSScriptRoot 'Fake-AzureDataPlane.ps1')
    $script:Hook = Join-Path $PSScriptRoot '..\..\labautomation\deploy-lab.ps1'
    function Invoke-TestEvals {
        & (Join-Path $PSScriptRoot '..\..\labautomation\provision-evals.ps1') `
            -ProjectEndpoint 'https://foundry.example/api/projects/lab3' `
            -ProjectResourceId '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3' `
            -ChatDeploymentName 'bootcamp-chat' -StorageAccountName 'stexample' -ContainerName 'lab3-evaluation'
    }
    function Get-AzContext {}
    function Get-AzAccessToken { param($ResourceUrl) }
    function Get-AzResourceGroup {}
    function Get-AzResource { param($ResourceGroupName) }
    function Invoke-AzRestMethod { param($Method, $Path, $Payload) }
    function Get-MhhStableHash { param($InputString, $Length) }
    function Remove-MhhResourceGroup { param($ResourceGroupName) }
    function Get-AzResourceLock { param($ResourceGroupName) }
    function Get-AzResourceGroupDeployment { param($ResourceGroupName, $Name) }
    function Get-AzRoleAssignment { param($Scope) }
    function Remove-AzRoleAssignment { param($ObjectId, $RoleDefinitionId, $Scope) }
    function New-AzResourceGroup { param($Name, $Location) }
    function New-AzRoleAssignment { param($ObjectId, $RoleDefinitionId, $Scope) }
    function Update-AzTag { param($ResourceId, $Tag, $Operation) }
    function New-AzResourceGroupDeployment {
        param($Name, $ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode)
    }
    function Invoke-MhhDeploymentWithRegionFallback {
        param($PreferredLocations, $ResourceGroupName, $RgOwnerEntraObjectIds, $TemplateFile,
            $TemplateParameterObject, $DeploymentNamePrefix)
    }
    function Get-CompiledCore {
        param([switch]$IncludeLab5, [switch]$IncludeLab4)
        $compiled = Join-Path $TestDrive "core-$([guid]::NewGuid()).json"
        & az bicep build --file (Join-Path $PSScriptRoot '..\..\labautomation\foundry-core.bicep') --outfile $compiled --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw 'Bicep compilation failed' }
        $text = Get-Content $compiled -Raw
        $arm = $text | ConvertFrom-Json -AsHashtable
        if (-not $IncludeLab5) {
            $arm.resources = @($arm.resources | Where-Object { $_['condition'] -notmatch "parameters\('enableLab5'\)" })
        }
        if (-not $IncludeLab4) {
            $arm.resources = @($arm.resources | Where-Object { $_['condition'] -notmatch "parameters\('enableLab4'\)" })
        }
        @{ Text = $text; Arm = $arm }
    }
    function Get-RoleGrants($Arm) {
        foreach ($grant in @($Arm.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments')) {
            $roleId = $grant.properties.roleDefinitionId
            if ($roleId -match "^\[variables\('([^']+)'\)\]$") { $roleId = $Arm.variables[$Matches[1]] }
            [pscustomobject]@{
                Role = $roleId
                Principal = $grant.properties.principalId
                PrincipalType = $grant.properties.principalType
                Scope = $grant.scope
            }
        }
    }
}

Describe 'Shared baseline dataset' {
    It 'packages evaluation inputs and their license byte-for-byte from the participant lab' {
        $source = Join-Path $PSScriptRoot '..\..\labs\03-evaluate'
        $archive = [IO.Compression.ZipFile]::OpenRead(
            (Join-Path $PSScriptRoot '..\..\labautomation\dataset\support-evals-v2.zip'))
        try {
            $expected = @('SOURCE-LICENSE.txt', 'dataset/lab03-support-golden-jsonl-v2.jsonl') +
                @(Get-ChildItem (Join-Path $source 'knowledge') -File | ForEach-Object { "knowledge/$($_.Name)" })
            $archive.Entries.FullName | Sort-Object | Should -Be ($expected | Sort-Object)
            foreach ($path in $expected) {
                $stream = $archive.GetEntry($path).Open()
                $buffer = [IO.MemoryStream]::new()
                try {
                    $stream.CopyTo($buffer)
                    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($buffer.ToArray())) |
                        Should -Be (Get-FileHash (Join-Path $source $path) -Algorithm SHA256).Hash
                } finally {
                    $stream.Dispose()
                    $buffer.Dispose()
                }
            }
        } finally {
            $archive.Dispose()
        }
    }

    It 'provides the complete verified dataset without a Kaggle download' {
        $path = Join-Path $PSScriptRoot '..\..\labautomation\dataset\synthetic-it-support-tickets-v1.zip'
        $path | Should -Exist
        (Get-FileHash -Algorithm SHA256 $path).Hash |
            Should -Be '036A619B419C4CC9DC5D5B8FE776FDF0E74BE456BD053C7080C2AA34E315D909'

        $archive = [System.IO.Compression.ZipFile]::OpenRead($path)
        try {
            $archive.Entries.Count | Should -Be 1
            $archive.Entries[0].FullName | Should -Be 'synthetic_it_support_tickets.csv'
            $archive.Entries[0].Length | Should -Be 34521641
            $reader = [System.IO.StreamReader]::new($archive.Entries[0].Open())
            try {
                $reader.ReadLine() | Should -Match '^ticket_id,created_at,'
                $rows = 0
                while ($null -ne $reader.ReadLine()) { $rows++ }
                $rows | Should -Be 100000
            } finally {
                $reader.Dispose()
            }
        } finally {
            $archive.Dispose()
        }
    }
}

Describe 'Workshop IT support article uploads' {
    BeforeEach {
        $script:Articles = Join-Path $PSScriptRoot '..\..\labautomation\provision-articles.ps1'
        $global:ProvisioningTestDataPlane = New-FakeAzureDataPlane
        Mock Get-AzAccessToken { @{ Token = 'test-token' } }
        Mock Invoke-WebRequest {
            Invoke-FakeAzureDataPlane -Uri $Uri -Method $Method -Headers $Headers -Body $Body -State $global:ProvisioningTestDataPlane
        }
        Mock Start-Sleep {}
    }

    AfterEach {
        Remove-Variable -Name ProvisioningTestDataPlane -Scope Global -ErrorAction SilentlyContinue
    }

    It 'uploads every supplied article byte-for-byte and reuses matching blobs on rerun' {
        & $script:Articles -StorageAccountName stexample -ContainerName shared-articles
        $state = $global:ProvisioningTestDataPlane
        $state.Blobs.Count | Should -Be 17
        $archive = [IO.Compression.ZipFile]::OpenRead(
            (Join-Path $PSScriptRoot '..\..\labautomation\dataset\it-support-articles.zip'))
        try {
            foreach ($entry in $archive.Entries | Where-Object Name) {
                $stream = $entry.Open()
                $buffer = [IO.MemoryStream]::new()
                try {
                    $stream.CopyTo($buffer)
                    $blob = $state.Blobs["/shared-articles/$($entry.FullName)"]
                    $blob.Length | Should -Be $entry.Length
                    $blob.Hash | Should -Be ([Convert]::ToHexString(
                        [Security.Cryptography.SHA256]::HashData($buffer.ToArray())).ToLowerInvariant())
                    $blob.Content | Should -BeExactly ([Text.Encoding]::UTF8.GetString($buffer.ToArray()))
                } finally {
                    $stream.Dispose()
                    $buffer.Dispose()
                }
            }
        } finally {
            $archive.Dispose()
        }
        Should -Invoke Invoke-WebRequest -Times 17 -Exactly -ParameterFilter {
            [string]$Method -eq 'Put' -and $ContentType -eq 'text/markdown; charset=utf-8'
        }
        $before = $state.Requests.Count
        & $script:Articles -StorageAccountName stexample -ContainerName shared-articles
        @($state.Requests | Select-Object -Skip $before | Where-Object Method -ne 'Head').Count |
            Should -Be 0
    }

    It 'refuses a modified article without overwriting participant content' {
        & $script:Articles -StorageAccountName stexample -ContainerName shared-articles
        $state = $global:ProvisioningTestDataPlane
        $key = '/shared-articles/it-support-articles/KB-ANA-007_dashboards-loading-slowly-or-timing-out.md'
        $state.Blobs[$key].Hash = 'participant-edited'
        $before = $state.Requests.Count
        { & $script:Articles -StorageAccountName stexample -ContainerName shared-articles } |
            Should -Throw '*different content*not overwritten*'
        $state.Blobs[$key].Hash | Should -Be 'participant-edited'
        @($state.Requests | Select-Object -Skip $before | Where-Object Method -ne 'Head').Count |
            Should -Be 0
    }

    It 'rejects a changed archive before contacting Storage' {
        Mock Get-FileHash { @{ Hash = 'unexpected' } }
        { & $script:Articles -StorageAccountName stexample -ContainerName shared-articles } |
            Should -Throw '*articles*verified SHA-256*'
        $global:ProvisioningTestDataPlane.Requests.Count | Should -Be 0
    }
}

Describe 'Runner azd bootstrap' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..\..\labautomation\azd-bootstrap.ps1')
    }

    BeforeEach {
        $script:PreviousPath = $env:PATH
        $script:PreviousAzdConfig = $env:AZD_CONFIG_DIR
        $script:PreviousTemp = $env:TEMP
        $script:PreviousTmp = $env:TMP
        $script:PreviousTmpDir = $env:TMPDIR
        $script:PreviousAzdTelemetry = $env:AZURE_DEV_COLLECT_TELEMETRY
    }

    AfterEach {
        $env:PATH = $script:PreviousPath
        $env:AZD_CONFIG_DIR = $script:PreviousAzdConfig
        $env:TEMP = $script:PreviousTemp
        $env:TMP = $script:PreviousTmp
        $env:TMPDIR = $script:PreviousTmpDir
        $env:AZURE_DEV_COLLECT_TELEMETRY = $script:PreviousAzdTelemetry
    }

    It 'keeps an operator-installed azd without downloading' {
        Mock Get-Command { [pscustomobject]@{ Name = 'azd' } } -ParameterFilter { $Name -eq 'azd' }
        Mock Invoke-WebRequest {}
        Initialize-BootcampAzd
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'rejects a tampered download before changing PATH or azd configuration' {
        Mock Get-Command {} -ParameterFilter { $Name -eq 'azd' }
        Mock Get-BootcampAzdPlatform { 'linux-amd64' }
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'tampered' }
        { Initialize-BootcampAzd } | Should -Throw '*SHA-256*No resources were changed*'
        $env:PATH | Should -Be $script:PreviousPath
        $env:AZD_CONFIG_DIR | Should -Be $script:PreviousAzdConfig
    }

    Context 'Parallel runner extension installation' {
        BeforeEach {
            $script:BootstrapRoots = [System.Collections.Generic.List[string]]::new()
            Mock Get-Command {} -ParameterFilter { $Name -eq 'azd' }
            Mock Get-BootcampAzdPlatform { 'linux-amd64' }
            Mock Invoke-WebRequest {
                $script:BootstrapRoots.Add((Split-Path $OutFile))
                Set-Content -LiteralPath $OutFile -Value 'archive'
            }
            Mock Get-FileHash { @{ Hash = $script:BootcampAzdSha256['linux-amd64'] } }
            Mock tar {
                Set-Content -LiteralPath (Join-Path $args[3] 'azd-linux-amd64') -Value 'binary'
                $global:LASTEXITCODE = 0
            }
            $env:TEMP = $env:TMP = $env:TMPDIR = $TestDrive
            $script:InstallTemps = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-BootcampAzd {
                if ($Arguments[0] -eq 'extension') {
                    $env:TMPDIR | Should -Not -Be $TestDrive
                    $env:TMPDIR | Should -Be (Join-Path (Split-Path $env:AZD_CONFIG_DIR) 'tmp')
                    $env:TMP | Should -Be $env:TMPDIR
                    $env:TEMP | Should -Be $env:TMPDIR
                    $env:TMPDIR | Should -Exist
                    $script:InstallTemps.Add($env:TMPDIR)
                }
            }
        }

        AfterEach {
            foreach ($root in $script:BootstrapRoots) {
                Remove-Item -LiteralPath $root -Recurse -Force
            }
        }

        It 'gives each bootstrap private dependency downloads and restores the caller temp environment' {
            Initialize-BootcampAzd
            $env:TEMP | Should -Be $TestDrive
            $env:TMP | Should -Be $TestDrive
            $env:TMPDIR | Should -Be $TestDrive
            Initialize-BootcampAzd
            $script:InstallTemps.Count | Should -Be 8
            @($script:InstallTemps | Select-Object -Unique).Count | Should -Be 2
        }

        It 'installs pinned versions when agents dependencies installed newer versions' {
            $script:InstalledVersions = @{}
            Mock Invoke-BootcampAzd {
                if ($Arguments[0] -ne 'extension') { return }
                if ($Arguments[2] -eq 'azure.ai.agents') {
                    $script:InstalledVersions['azure.ai.projects'] = '1.1.2'
                    $script:InstalledVersions['azure.ai.toolboxes'] = '1.1.1'
                }
                $name = $Arguments[2]
                $requestedVersion = $Arguments[4]
                if ($script:InstalledVersions.ContainsKey($name) -and
                    [version]$script:InstalledVersions[$name] -gt [version]$requestedVersion -and
                    $Arguments -notcontains '--force') {
                    throw "cannot install $name in non-interactive mode: would downgrade"
                }
                $script:InstalledVersions[$name] = $requestedVersion
            }

            Initialize-BootcampAzd
            foreach ($extension in $script:BootcampAzdExtensions.GetEnumerator()) {
                $script:InstalledVersions[$extension.Key] | Should -Be $extension.Value
            }
        }

        It 'restores unset temp variables and propagates an extension install failure' {
            $env:TEMP = $env:TMP = $env:TMPDIR = $null
            Mock Invoke-BootcampAzd {
                if ($Arguments[0] -eq 'extension') {
                    $env:TMPDIR | Should -Be (Join-Path (Split-Path $env:AZD_CONFIG_DIR) 'tmp')
                    $env:TMP | Should -Be $env:TMPDIR
                    $env:TEMP | Should -Be $env:TMPDIR
                    throw 'dependency install failed'
                }
            }
            { Initialize-BootcampAzd } | Should -Throw '*dependency install failed*'
            $env:TEMP | Should -BeNullOrEmpty
            $env:TMP | Should -BeNullOrEmpty
            $env:TMPDIR | Should -BeNullOrEmpty
        }
    }
}

Describe 'MicroHack Foundry provisioning hook' {
    BeforeEach {
        $script:PreviousOptIn = $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING
        $script:PreviousSkipLab5 = $env:BOOTCAMP_SKIP_LAB5
        $env:BOOTCAMP_SKIP_LAB5 = 'true'
        $script:PreviousSkipLab4 = $env:BOOTCAMP_SKIP_LAB4
        $env:BOOTCAMP_SKIP_LAB4 = 'true'
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = 'true'
        $script:Inputs = @{
            DeploymentType = 'resourcegroup'
            SubscriptionId = '00000000-0000-0000-0000-000000000001'
            ResourceGroupName = 'participant'
            PreferredLocation = @('region-first', 'region-second')
            AllowedEntraUserIds = @('00000000-0000-0000-0000-000000000002')
        }
        Mock Get-AzContext { @{ Subscription = @{ Id = '00000000-0000-0000-0000-000000000001' } } }
        Mock Get-AzAccessToken {
            $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(
                '{"oid":"00000000-0000-0000-0000-000000000003"}')).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            @{ Token = ConvertTo-SecureString "e30.$payload.signature" -AsPlainText -Force }
        }
        $global:ProvisioningTestDataPlane = New-FakeAzureDataPlane
        Mock Invoke-WebRequest {
            Invoke-FakeAzureDataPlane -Uri $Uri -Method $Method -Headers $Headers -Body $Body -State $global:ProvisioningTestDataPlane
        }
        Mock Start-Sleep {}
        Mock Get-AzResourceGroup {
            @{
                ResourceGroupName = 'participant'
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant'
                Location = 'region-first'
                ProvisioningState = 'Succeeded'
                Tags = @{ 'bootcamp-disposable-initial-scope' = 'true' }
            }
        }
        Mock Get-AzResource { @() }
        Mock Invoke-AzRestMethod { @{ Content = '{"sku":{"name":"basic"}}' } }
        Mock Get-AzResourceLock { @() }
        Mock Get-AzResourceGroupDeployment { @() }
        Mock Get-AzRoleAssignment {
            @{
                Scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant'
                ObjectId = '00000000-0000-0000-0000-000000000002'
                RoleDefinitionId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
                Condition = $null
            }
        }
        Mock Get-MhhStableHash { 'a1b2c3d4e5f6a1b2c3d4e5f6' }
        Mock New-AzResourceGroup {
            @{
                ResourceGroupName = $Name
                ResourceId = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/$Name"
                Location = $Location
                ProvisioningState = 'Succeeded'
            }
        }
        Mock New-AzRoleAssignment {}
        Mock Update-AzTag {}
        Mock Remove-AzRoleAssignment {}
        Mock Remove-MhhResourceGroup {
            @{ ManifestCaptured = $true; Errors = @(); SoftDeletedResidual = @() }
        }
        Mock New-AzResourceGroupDeployment {
            @{
                ProvisioningState = 'Succeeded'
                Outputs = @{
                    Lab1ProjectEndpoint = @{ Value = 'https://foundry.example/api/projects/lab1' }
                    Lab2ProjectEndpoint = @{ Value = 'https://foundry.example/api/projects/lab2' }
                    Lab3ProjectEndpoint = @{ Value = 'https://foundry.example/api/projects/lab3' }
                    Lab6ProjectEndpoint = @{ Value = 'https://foundry.example/api/projects/lab6' }
                    ChatDeploymentName = @{ Value = 'bootcamp-chat' }
                    JudgeDeploymentName = @{ Value = 'bootcamp-judge' }
                    Lab3ProjectResourceId = @{ Value = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3' }
                    Lab6ProjectResourceId = @{ Value = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab6' }
                    EmbeddingDeploymentName = @{ Value = 'bootcamp-embedding' }
                    McpServerUrl = @{ Value = 'https://mcp.example/mcp' }
                    McpConnectionName = @{ Value = 'bootcamp-date-time' }
                    SearchEndpoint = @{ Value = 'https://srch.example.search.windows.net' }
                    StorageAccountName = @{ Value = 'stexample' }
                    StorageBaselineContainerName = @{ Value = 'shared-baseline' }
                    StorageArticlesContainerName = @{ Value = 'shared-articles' }
                    StorageEvalsContainerName = @{ Value = 'lab3-evaluation' }
                }
            }
        }
        $global:ProvisioningTestCoreDeployment = {
            @{
                Success = $true
                LocationUsed = 'region-second'
                Outputs = @{
                    Lab1ProjectEndpoint = 'https://foundry.example/api/projects/lab1'
                    Lab2ProjectEndpoint = 'https://foundry.example/api/projects/lab2'
                    Lab3ProjectEndpoint = 'https://foundry.example/api/projects/lab3'
                    Lab6ProjectEndpoint = 'https://foundry.example/api/projects/lab6'
                    ChatDeploymentName = 'bootcamp-chat'
                    JudgeDeploymentName = 'bootcamp-judge'
                    Lab3ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3'
                    Lab6ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab6'
                    EmbeddingDeploymentName = 'bootcamp-embedding'
                    McpServerUrl = 'https://mcp.example/mcp'
                    McpConnectionName = 'bootcamp-date-time'
                    SearchEndpoint = 'https://srch.example.search.windows.net'
                    StorageAccountName = 'stexample'
                    StorageBaselineContainerName = 'shared-baseline'
                    StorageArticlesContainerName = 'shared-articles'
                    StorageEvalsContainerName = 'lab3-evaluation'
                }
            }
        }
        Mock Invoke-MhhDeploymentWithRegionFallback { & $global:ProvisioningTestCoreDeployment }
    }

    AfterEach {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $script:PreviousOptIn
        $env:BOOTCAMP_SKIP_LAB5 = $script:PreviousSkipLab5
        $env:BOOTCAMP_SKIP_LAB4 = $script:PreviousSkipLab4
        Remove-Variable -Name ProvisioningTestDataPlane, ProvisioningTestCoreDeployment -Scope Global -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath Function:\global:azd -ErrorAction SilentlyContinue
    }

    It 'rejects missing platform regions before contacting Azure' {
        { & $script:Hook -DeploymentType resourcegroup -SubscriptionId 'sub' -ResourceGroupName 'participant' } |
            Should -Throw '*PreferredLocation must contain at least one platform-supplied region*'
    }

    It 'enables integrated lab5 by default and refuses to publish incomplete deployment outputs' {
        $env:BOOTCAMP_SKIP_LAB5 = $null
        function global:azd {}
        { & $script:Hook @script:Inputs } | Should -Throw '*missing required output*Lab5*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -Exactly -ParameterFilter {
            $TemplateParameterObject.enableLab5 -eq $true
        }
    }

    It 'provisions lab5 exactly once after all evaluation outputs are validated' {
        $env:BOOTCAMP_SKIP_LAB5 = $null
        function global:azd {}
        $staged = Join-Path $TestDrive 'single-lab5'
        Copy-Item (Join-Path $PSScriptRoot '..\..\labautomation') $staged -Recurse
        $global:Lab5ProvisionCount = 0
        Set-Content (Join-Path $staged 'lab5\provision-lab5.ps1') @'
param($Outputs, $SubscriptionId, $ResourceGroupName)
$global:Lab5ProvisionCount++
@{
    Lab5SupportAgentName = 'lab5-support-agent'; Lab5SupportAgentVersion = '1'
    Lab5CopilotAgentName = 'lab5-support-agent-copilot'; Lab5CopilotAgentVersion = '1'
    Lab5HostedAgentName = 'lab5-support-agent-hosted'; Lab5HostedAgentVersion = '1'
    Lab5HostedToolboxMcpEndpoint = 'https://hosted-tools.example/mcp'
    Lab5CopilotChatDeploymentName = $Outputs.Lab5CopilotChatDeploymentName
    Lab5ToolboxName = 'support-toolbox'; Lab5ToolboxVersion = '1'
    Lab5ToolboxMcpEndpoint = 'https://toolbox.example/mcp'
    Lab5KbIndexName = 'kb'; Lab5PolicyIndexName = 'policies'
    Lab5FunctionAppName = 'function'; Lab5KnowledgeMcpEndpoint = 'https://knowledge.example/mcp'
    Lab5CallsMcpEndpoint = 'https://calls.example/mcp'
    Lab5SupportEvaluationId = 'eval_support'; Lab5SupportEvaluationRuleId = 'support-continuous'
    Lab5CopilotEvaluationStatus = 'NotSupportedManagedHarness'
    Lab5EvaluationJudgeDeploymentName = 'bootcamp-judge'
    Lab5EvaluationDatasetName = 'lab5-support-golden-v2'; Lab5EvaluationDatasetVersion = '1'
}
'@
        Mock Invoke-MhhDeploymentWithRegionFallback {
            @{
                Success = $true; LocationUsed = 'region-first'
                Outputs = @{
                    Lab1ProjectEndpoint = 'https://foundry.example/api/projects/lab1'
                    Lab2ProjectEndpoint = 'https://foundry.example/api/projects/lab2'
                    Lab3ProjectEndpoint = 'https://foundry.example/api/projects/lab3'
                    Lab6ProjectEndpoint = 'https://foundry.example/api/projects/lab6'
                    Lab3ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3'
                    Lab6ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab6'
                    ChatDeploymentName = 'bootcamp-chat'; JudgeDeploymentName = 'bootcamp-judge'
                    EmbeddingDeploymentName = 'bootcamp-embedding'
                    McpServerUrl = 'https://mcp.example/mcp'; McpConnectionName = 'bootcamp-date-time'
                    SearchEndpoint = 'https://srch.example.search.windows.net'
                    StorageAccountName = 'stexample'; StorageBaselineContainerName = 'shared-baseline'
                    StorageArticlesContainerName = 'shared-articles'; StorageEvalsContainerName = 'lab3-evaluation'
                    StorageAccountResourceId = '/storage'; FoundryAccountName = 'foundry'
                    Lab5ProjectEndpoint = 'https://foundry.example/api/projects/lab5'; Lab5ProjectResourceId = '/lab5'
                    Lab5FunctionAppName = 'function'; Lab5FunctionAppResourceId = '/function'
                    Lab5CallsMcpEndpoint = 'https://calls.example/mcp'
                    Lab5KnowledgeMcpEndpoint = 'https://knowledge.example/mcp'
                    Lab5CopilotChatDeploymentName = 'bootcamp-chat-test'
                }
            }
        }
        try {
            $credentials = @(& (Join-Path $staged 'deploy-lab.ps1') @script:Inputs)
            $global:Lab5ProvisionCount | Should -Be 1
            @($global:ProvisioningTestDataPlane.Requests |
                Where-Object Uri -like '*/costControls/*').Count | Should -Be 0
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Lab5SupportAgentName' }).HackboxCredential.value |
                Should -Be 'lab5-support-agent'
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Lab5CopilotEvaluationStatus' }).HackboxCredential.value |
                Should -Be 'NotSupportedManagedHarness'
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Lab5CopilotChatDeploymentName' }).HackboxCredential.value |
                Should -Be 'bootcamp-chat-test'
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Lab5ToolboxName' }).HackboxCredential.value |
                Should -Be 'support-toolbox'
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Lab5EvaluationDatasetName' }).HackboxCredential.value |
                Should -Be 'lab5-support-golden-v2'
        } finally {
            Remove-Variable Lab5ProvisionCount -Scope Global
        }
    }

    It 'provisions the lab4 baseline once and publishes its participant values' {
        $env:BOOTCAMP_SKIP_LAB4 = $null
        function global:azd {}
        $staged = Join-Path $TestDrive 'single-lab4'
        Copy-Item (Join-Path $PSScriptRoot '..\..\labautomation') $staged -Recurse
        $global:Lab4ProvisionInputs = @()
        Set-Content (Join-Path $staged 'lab4\provision-lab4.ps1') @'
param($Outputs, $SubscriptionId, $ResourceGroupName)
$global:Lab4ProvisionInputs += $Outputs
@{
    Lab4DevProjectEndpoint = $Outputs.Lab4DevProjectEndpoint; Lab4DevProjectResourceId = $Outputs.Lab4DevProjectResourceId
    Lab4DevAgentName = 'support-agent-dev'; Lab4DevBaselineVersion = '1'
    Lab4ProdProjectEndpoint = $Outputs.Lab4ProdProjectEndpoint; Lab4ProdProjectResourceId = $Outputs.Lab4ProdProjectResourceId
    Lab4ProdAgentName = 'support-agent-prod'; Lab4ProdBaselineVersion = '1'
}
'@
        Mock Invoke-MhhDeploymentWithRegionFallback {
            @{
                Success = $true; LocationUsed = 'region-first'
                Outputs = @{
                    Lab1ProjectEndpoint = 'https://foundry.example/api/projects/lab1'
                    Lab2ProjectEndpoint = 'https://foundry.example/api/projects/lab2'
                    Lab3ProjectEndpoint = 'https://foundry.example/api/projects/lab3'
                    Lab6ProjectEndpoint = 'https://foundry.example/api/projects/lab6'
                    Lab3ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3'
                    Lab6ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab6'
                    ChatDeploymentName = 'bootcamp-chat'; JudgeDeploymentName = 'bootcamp-judge'
                    EmbeddingDeploymentName = 'bootcamp-embedding'
                    McpServerUrl = 'https://mcp.example/mcp'; McpConnectionName = 'bootcamp-date-time'
                    SearchEndpoint = 'https://srch.example.search.windows.net'
                    StorageAccountName = 'stexample'; StorageBaselineContainerName = 'shared-baseline'
                    StorageArticlesContainerName = 'shared-articles'; StorageEvalsContainerName = 'lab3-evaluation'
                    FoundryAccountName = 'foundry'
                    Lab4DevProjectEndpoint = 'https://foundry.example/api/projects/lab4-dev'
                    Lab4DevProjectResourceId = '/lab4-dev'
                    Lab4ProdProjectEndpoint = 'https://foundry.example/api/projects/lab4-prod'
                    Lab4ProdProjectResourceId = '/lab4-prod'
                }
            }
        }
        try {
            $credentials = @(& (Join-Path $staged 'deploy-lab.ps1') @script:Inputs)
            $global:Lab4ProvisionInputs.Count | Should -Be 1
            $global:Lab4ProvisionInputs[0].Region | Should -Be 'region-first'
            Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -Exactly -ParameterFilter {
                $TemplateParameterObject.enableLab4 -eq $true
            }
            foreach ($pair in @(@('Lab4DevAgentName', 'support-agent-dev'), @('Lab4ProdBaselineVersion', '1'),
                @('Lab4ProdProjectEndpoint', 'https://foundry.example/api/projects/lab4-prod'))) {
                ($credentials | Where-Object { $_.HackboxCredential.name -eq $pair[0] }).HackboxCredential.value |
                    Should -Be $pair[1]
            }
        } finally {
            Remove-Variable Lab4ProvisionInputs -Scope Global
        }
    }

    It 'keeps the provisioning copy of the lab4 agent identical apart from participant setup blocks' {
        $participant = Join-Path $PSScriptRoot '..\..\labs\04-deploy'
        $provisioning = Join-Path $PSScriptRoot '..\..\labautomation\lab4\agent'
        $files = @(Get-ChildItem $provisioning -Recurse -File -Force |
            ForEach-Object { [IO.Path]::GetRelativePath($provisioning, $_.FullName) })
        $files | Sort-Object | Should -Be (@('azure.yaml', '.agentignore', 'src/support_agent/main.py',
            'src/support_agent/routing.py', 'src/support_agent/requirements.txt', 'src/support_agent/pyproject.toml',
            'src/support_agent/.azdignore') |
            ForEach-Object { $_.Replace('/', [IO.Path]::DirectorySeparatorChar) } | Sort-Object)
        foreach ($file in $files) {
            if ($file -eq 'azure.yaml') {
                # Tool requirements and deploy guards are participant-only; every other manifest line must match.
                $manifests = foreach ($root in $provisioning, $participant) {
                    $yaml = (Get-Content (Join-Path $root $file) -Raw).Replace("`r`n", "`n")
                    $yaml -replace '(?m)^(?:requiredVersions|hooks):\n(?:[ \t]+[^\n]*(?:\n|$))*', ''
                }
                $manifests[0] | Should -BeExactly $manifests[1] -Because $file
            } else {
                (Get-FileHash (Join-Path $provisioning $file)).Hash |
                    Should -Be (Get-FileHash (Join-Path $participant $file)).Hash -Because $file
            }
        }
    }

    It 'adds two lab4 projects that reuse the shared chat deployment' {
        $compiled = Get-CompiledCore -IncludeLab4
        $arm = $compiled.Arm
        $lab4 = @($arm.variables.labProjects | Where-Object { $_.name -like 'lab4-*' })
        $lab4.name | Should -Be @('lab4-dev', 'lab4-prod')
        foreach ($project in $lab4) { $project.enabled | Should -Be "[parameters('enableLab4')]" }
        @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts').Count | Should -Be 1
        @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/deployments').Count |
            Should -Be @((Get-CompiledCore).Arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/deployments').Count
        foreach ($output in 'Lab4DevProjectEndpoint', 'Lab4DevProjectResourceId', 'Lab4ProdProjectEndpoint', 'Lab4ProdProjectResourceId') {
            $arm.outputs.Keys | Should -Contain $output
        }
        $compiled.Text | Should -Not -Match 'Lab4[A-Za-z]*ConnectionString'
    }

    It 'adds lab5 without duplicating shared services or model deployments' {
        $arm = (Get-CompiledCore -IncludeLab5).Arm
        @($arm.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts').Count | Should -Be 1
        @($arm.resources | Where-Object type -eq 'Microsoft.Search/searchServices').Count | Should -Be 1
        @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/deployments').Count | Should -Be 4
        $project = $arm.variables.labProjects | Where-Object name -eq 'lab5'
        $project.enabled | Should -Be "[parameters('enableLab5')]"
        $clock = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' -and
            $_.name -match "variables\('lab5'\)" -and $_.name -match "'lab5-bootcamp-date-time'"
        })
        $clock.Count | Should -Be 1
        $clock[0].condition | Should -Be "[parameters('enableLab5')]"
        $clock[0].properties.authType | Should -Be 'None'
        $evalStorage = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' -and
            $_.name -match "'lab5-evals-storage'"
        })
        $evalStorage.Count | Should -Be 1
        $evalStorage[0].condition | Should -Be "[parameters('enableLab5')]"
        $evalStorage[0].properties.category | Should -Be 'AzureStorageAccount'
        $evalStorage[0].properties.authType | Should -Be 'AAD'
        @($arm.resources | Where-Object type -eq 'Microsoft.App/containerApps').Count | Should -Be 1
        $policy = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/raiPolicies')
        $policy.Count | Should -Be 1
        $policy[0].condition | Should -Be "[parameters('enableLab5')]"
        $policy[0].properties.mode | Should -Be 'Blocking'
        $policy[0].dependsOn | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/deployments', variables('accountName'), variables('models').lab5CopilotChat.name)]"
        $policy[0].dependsOn | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/projects/connections', variables('accountName'), variables('labProjects')[variables('lab5')].name, 'lab5-bootcamp-date-time')]"
        foreach ($model in @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/deployments')) {
            $model.properties['raiPolicyName'] | Should -Not -Be 'customer-support-guardrail'
        }
        $chat = $arm.resources | Where-Object { $_.type -eq 'Microsoft.CognitiveServices/accounts/deployments' -and $_.name -match "models'\)\.chat\." }
        $chat.dependsOn | Should -Contain 'projects'
        $app = $arm.resources | Where-Object type -eq 'Microsoft.Web/sites'
        $app.properties.functionAppConfig.deployment.storage.value | Should -Match "lab5-function-deployments.*Microsoft.Storage/storageAccounts"
        $app.properties.functionAppConfig.deployment.storage.authentication.type | Should -Be 'SystemAssignedIdentity'
        $app.properties.httpsOnly | Should -BeTrue
        $app.tags | Should -Match 'existingFunctionAppTags'
        $tableGrant = @(Get-RoleGrants $arm | Where-Object { $_.Role -match '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3' })
        $tableGrant.Count | Should -Be 2
        foreach ($grant in $tableGrant) { $grant.Scope | Should -Match 'tableServices/tables.*SupportCalls' }
        $skillBlobGrant = @(Get-RoleGrants $arm | Where-Object {
            $_.Role -match 'ba92f5b4-2d11-453d-a403-e96b0029c9fe' -and $_.Principal -match 'accounts/projects'
        })
        $skillBlobGrant.Count | Should -Be 1 -Because 'one loop covers every project, lab5 included'
        $skillBlobGrant[0].Scope | Should -Be "[resourceId('Microsoft.Storage/storageAccounts', variables('storageName'))]"
        $skillBlobGrant[0].PrincipalType | Should -Be 'ServicePrincipal'
        ($arm.outputs.Keys -join ',') | Should -Not -Match 'Key|Secret|Token'
    }

    It 'uses the platform helper in priority order for opted-in empty initial provisioning and publishes only successful public values' {
        $credentials = @(& $script:Hook @script:Inputs)
        @($global:ProvisioningTestDataPlane.Requests |
            Where-Object Uri -like '*/costControls/*').Count | Should -Be 0
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -Exactly -ParameterFilter {
            ($PreferredLocations -join ',') -eq 'region-first,region-second' -and
            $ResourceGroupName -eq 'participant' -and
            $RgOwnerEntraObjectIds[0] -eq '00000000-0000-0000-0000-000000000002' -and
            $TemplateParameterObject.participantObjectIds[0] -eq '00000000-0000-0000-0000-000000000002' -and
            $TemplateParameterObject.existingSearchServiceSkus.Count -eq 0
        }
        $credentials.Count | Should -Be 22
        $values = @{}
        foreach ($credential in $credentials) {
            $credential | Should -BeOfType [hashtable]
            $values[$credential.HackboxCredential.name] = $credential.HackboxCredential.value
        }
        $values.ResourceGroupName | Should -Be 'participant'
        $values.Region | Should -Be 'region-second'
        foreach ($lab in 'lab1', 'lab2', 'lab3', 'lab6') {
            $values["$((Get-Culture).TextInfo.ToTitleCase($lab))ProjectEndpoint"] | Should -Be "https://foundry.example/api/projects/$lab"
        }
        $values.Keys | Should -Not -Contain 'FoundryProjectEndpoint'
        $values.ChatDeploymentName | Should -Be 'bootcamp-chat'
        $values.JudgeDeploymentName | Should -Be 'bootcamp-judge'
        $values.EmbeddingDeploymentName | Should -Be 'bootcamp-embedding'
        $values.McpServerUrl | Should -Be 'https://mcp.example/mcp'
        $values.McpConnectionName | Should -Be 'bootcamp-date-time'
        $values.SearchEndpoint | Should -Be 'https://srch.example.search.windows.net'
        $values.StorageAccountName | Should -Be 'stexample'
        $values.StorageBaselineContainerName | Should -Be 'shared-baseline'
        $values.BaselineIndexName | Should -Be 'bootcamp-baseline-v1'
    }

    It 'keeps running from its own copy when the shared lab content is replaced mid-run' {
        $staged = Join-Path $TestDrive 'shared-content'
        Copy-Item (Join-Path $PSScriptRoot '..\..\labautomation') $staged -Recurse
        $global:SharedContent = $staged
        Mock Invoke-MhhDeploymentWithRegionFallback {
            Remove-Item -LiteralPath $global:SharedContent -Recurse -Force
            & $global:ProvisioningTestCoreDeployment
        }
        try {
            $credentials = @(& (Join-Path $staged 'deploy-lab.ps1') @script:Inputs)
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'BaselineIndexName' }).HackboxCredential.value |
                Should -Be 'bootcamp-baseline-v1'
            $env:BOOTCAMP_CONTENT_SNAPSHOT | Should -BeNullOrEmpty
        } finally {
            Remove-Variable SharedContent -Scope Global
        }
    }

    It 'never calls destructive fallback on a populated RG even with organizer opt-in' {
        Mock Get-AzResource {
            @(
                @{ ResourceType = 'Microsoft.CognitiveServices/accounts'; Name = 'foundry-bootcamp-abcdefghijklm' }
            )
        }
        $credentials = @(& $script:Hook @script:Inputs)
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
            $Mode -eq 'Incremental' -and $ResourceGroupName -eq 'participant' -and
            $TemplateParameterObject.location -eq 'region-first' -and
            -not $TemplateParameterObject.ContainsKey('existingFoundryAccountNames')
        }
        ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Region' }).HackboxCredential.value |
            Should -Be 'region-first'
    }

    It 'preserves an existing <Sku> Search service instead of migrating it in place' -ForEach @(
        @{ Sku = 'basic' }
        @{ Sku = 'serverless' }
    ) {
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-example' } }
        Mock Invoke-AzRestMethod { @{ Content = "{`"sku`":{`"name`":`"$Sku`"}}" } }
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke Invoke-AzRestMethod -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Path -eq '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant/providers/Microsoft.Search/searchServices/srch-example?api-version=2026-11-01'
        }
        Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
            $Mode -eq 'Incremental' -and $TemplateParameterObject.existingSearchServiceSkus['srch-example'] -eq $Sku
        }
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
    }

    It 'records each finished step on the lab resource group as it completes (#106)' {
        $global:LabStepTags = [Collections.Generic.List[string]]::new()
        Mock Update-AzTag { $global:LabStepTags.Add($Tag['lab-steps']) } -ParameterFilter {
            $ResourceId -eq '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant' -and
            $Operation -eq 'Merge'
        }
        & $script:Hook @script:Inputs | Out-Null
        $steps = @($global:LabStepTags)
        Remove-Variable -Name LabStepTags -Scope Global
        $steps | Should -Be @('core', 'core,baseline', 'core,baseline,lab3', 'core,baseline,lab3,credentials')
    }

    It 'does not fail the lab when the step tag cannot be written' {
        Mock Update-AzTag { throw 'tag write denied' }
        $credentials = @(& $script:Hook @script:Inputs 3>$null | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('HackboxCredential') })
        $credentials.Count | Should -BeGreaterThan 0
    }

    Context 'resume from step records (#106)' {
        BeforeAll {
            function Get-PublishedValue($Credentials, $Name) {
                ($Credentials | Where-Object { $_.HackboxCredential.name -eq $Name }).HackboxCredential.value
            }
        }

        BeforeEach {
            $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
            $script:PreviousForce = $env:BOOTCAMP_FORCE_STEPS
            $env:BOOTCAMP_FORCE_STEPS = $null
            $global:StepRecords = @{}
            $global:LabResources = @(
                @{ ResourceType = 'Microsoft.CognitiveServices/accounts'; Name = 'foundry-bootcamp-x'
                   ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry-bootcamp-x' }
            )
            Mock Get-AzResource { $global:LabResources }
            Mock Invoke-AzRestMethod {
                $global:StepRecords[($Path -split '/deployments/')[1].Split('?')[0]] =
                    ($Payload | ConvertFrom-Json).properties.parameters.record.value
                @{ StatusCode = 201; Content = '{}' }
            } -ParameterFilter { $Method -eq 'PUT' -and $Path -like '*/deployments/bootcamp-step-*' }
            Mock Get-AzResourceGroupDeployment {
                if (-not $global:StepRecords.ContainsKey($Name)) { throw "Deployment '$Name' could not be found." }
                @{ DeploymentName = $Name; ProvisioningState = 'Succeeded'; Outputs = @{ record = @{ Value = $global:StepRecords[$Name] } } }
            } -ParameterFilter { $Name -like 'bootcamp-step-*' }
        }

        AfterEach {
            $env:BOOTCAMP_FORCE_STEPS = $script:PreviousForce
            Remove-Variable -Name StepRecords, LabResources -Scope Global -ErrorAction SilentlyContinue
        }

        It 'records each verified step and reruns nothing on the first retry once every step is recorded' {
            $first = @(& $script:Hook @script:Inputs)
            @($global:StepRecords.Keys | Sort-Object) | Should -Be @('bootcamp-step-baseline', 'bootcamp-step-core', 'bootcamp-step-lab3')
            ($global:StepRecords['bootcamp-step-core'] | ConvertFrom-Json).resourceIds | Should -Be $global:LabResources[0].ResourceId

            # Core created the Search service, so the retry's inventory now finds and reuses it.
            $global:LabResources += @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-example'
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant/providers/Microsoft.Search/searchServices/srch-example' }
            Mock Invoke-WebRequest { throw "unexpected data-plane call $Method $Uri" }
            $second = @(& $script:Hook @script:Inputs)
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter { $TemplateFile }
            Should -Invoke Invoke-AzRestMethod -Times 3 -Exactly -ParameterFilter { $Method -eq 'PUT' }
            foreach ($name in @('Lab1ProjectEndpoint', 'BaselineIndexName', 'EvalsAgentName', 'EvalsDatasetVersion', 'Region')) {
                Get-PublishedValue $second $name | Should -Be (Get-PublishedValue $first $name)
            }
            $second.Count | Should -Be $first.Count
        }

        It 'reruns a step whose files or inputs changed, and only that step' {
            & $script:Hook @script:Inputs | Out-Null
            $lab3 = $global:StepRecords['bootcamp-step-lab3'] | ConvertFrom-Json -AsHashtable
            $lab3.fingerprint = 'older-code'
            $global:StepRecords['bootcamp-step-lab3'] = $lab3 | ConvertTo-Json -Depth 10 -Compress
            & $script:Hook @script:Inputs | Out-Null
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter { $TemplateFile }
            Should -Invoke Invoke-AzRestMethod -Times 1 -Exactly -ParameterFilter { $Path -like '*/bootcamp-step-baseline?*' }
            Should -Invoke Invoke-AzRestMethod -Times 2 -Exactly -ParameterFilter { $Path -like '*/bootcamp-step-lab3?*' }
            ($global:StepRecords['bootcamp-step-lab3'] | ConvertFrom-Json).fingerprint | Should -Not -Be 'older-code'
        }

        It 'redeploys core and reruns every later step when a core resource is gone' {
            & $script:Hook @script:Inputs | Out-Null
            $global:LabResources = @(@{ ResourceType = 'Microsoft.CognitiveServices/accounts'; Name = 'other'; ResourceId = '/subscriptions/x/other' })
            & $script:Hook @script:Inputs | Out-Null
            Should -Invoke New-AzResourceGroupDeployment -Times 2 -Exactly -ParameterFilter { $TemplateFile }
            Should -Invoke Invoke-AzRestMethod -Times 2 -Exactly -ParameterFilter { $Path -like '*/bootcamp-step-lab3?*' }
        }

        It 'reruns steps named in BOOTCAMP_FORCE_STEPS: <Force>' -ForEach @(
            @{ Force = 'all'; CoreRuns = 2; Lab3Records = 2 }
            @{ Force = 'lab3'; CoreRuns = 1; Lab3Records = 2 }
        ) {
            & $script:Hook @script:Inputs | Out-Null
            $env:BOOTCAMP_FORCE_STEPS = $Force
            & $script:Hook @script:Inputs | Out-Null
            Should -Invoke New-AzResourceGroupDeployment -Times $CoreRuns -Exactly -ParameterFilter { $TemplateFile }
            Should -Invoke Invoke-AzRestMethod -Times $Lab3Records -Exactly -ParameterFilter { $Path -like '*/bootcamp-step-lab3?*' }
        }

        It 'still completes the lab when step records cannot be written' {
            Mock Invoke-AzRestMethod { @{ StatusCode = 403; Content = 'denied' } } -ParameterFilter { $Method -eq 'PUT' }
            $credentials = @(& $script:Hook @script:Inputs 3>$null)
            Get-PublishedValue $credentials 'EvalsAgentName' | Should -Not -BeNullOrEmpty
        }
    }

    It 'reuses a replacement Search service under a non-default name' {
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-exampler1' } }
        Mock Invoke-AzRestMethod { @{ Content = '{"sku":{"name":"serverless"}}' } }
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
            $TemplateParameterObject.searchServiceName -eq 'srch-exampler1'
        }
    }

    It 'fails before deployment when an existing Search SKU cannot be read: <Response>' -ForEach @(
        @{ Response = '{}' }
        @{ Response = '{"sku":null}' }
        @{ Response = '{"sku":{}}' }
    ) {
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-example' } }
        Mock Invoke-AzRestMethod { @{ Content = $Response } }
        { & $script:Hook @script:Inputs } | Should -Throw '*no readable SKU*No tier change was attempted*'
        Should -Invoke New-AzResourceGroupDeployment -Times 0
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
    }

    It 'keeps an existing RG in its own region when that region is a supplied preference' {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        $script:Inputs.PreferredLocation = @('region-second', 'region-first')
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
        Should -Invoke New-AzResourceGroup -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 1 -ParameterFilter {
            $TemplateParameterObject.location -eq 'region-first' -and $Mode -eq 'Incremental'
        }
    }

    It 'fails clearly when an existing RG is outside the supplied regions' {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        $script:Inputs.PreferredLocation = @('region-second')
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-example' } }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw "*'region-first'*not among the supplied regions*region-second*"
        $published.Count | Should -Be 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
    }

    It 'starts an empty organizer scope at the first preference instead of letting helper reuse reorder it' {
        Mock Get-AzResourceGroup {
            @{
                ResourceGroupName = 'participant'
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant'
                Location = 'region-second'
                ProvisioningState = 'Succeeded'
                Tags = @{ 'bootcamp-disposable-initial-scope' = 'true' }
            }
        }
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke Remove-MhhResourceGroup -Times 1 -Exactly -ParameterFilter { $ResourceGroupName -eq 'participant' }
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -Exactly -ParameterFilter {
            ($PreferredLocations -join ',') -eq 'region-first,region-second'
        }
    }

    It 'does not deploy after an incomplete empty-scope cleanup' {
        Mock Get-AzResourceGroup {
            @{
                ResourceGroupName = 'participant'
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant'
                Location = 'region-second'
                ProvisioningState = 'Succeeded'
                Tags = @{ 'bootcamp-disposable-initial-scope' = 'true' }
            }
        }
        Mock Remove-MhhResourceGroup {
            @{ ManifestCaptured = $true; Errors = @('cleanup failed'); SoftDeletedResidual = @() }
        }
        { & $script:Hook @script:Inputs } | Should -Throw '*cleanup was incomplete*cleanup failed*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
    }

    It 'treats a failed resource inventory as an error rather than an empty scope' {
        Mock Get-AzResource { Write-Error 'Resource inventory denied' }
        { & $script:Hook @script:Inputs } | Should -Throw '*Resource inventory denied*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
    }

    It 'provisions a standard first run in the first supplied region without opt-in, fallback or deletion: <DeploymentMode>' -ForEach @(
        @{ DeploymentMode = 'subscription'; Group = 'lab-a1b2c3d4e5f6a1b2c3d4e5f6' }
        @{ DeploymentMode = 'resourcegroup'; Group = 'participant' }
    ) {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        Mock Get-AzResourceGroup { @() }
        Mock Get-AzRoleAssignment { @() }
        $script:Inputs.DeploymentType = $DeploymentMode
        if ($DeploymentMode -eq 'subscription') { $script:Inputs.ResourceGroupName = '' }
        $credentials = @(& $script:Hook @script:Inputs)
        Should -Invoke New-AzResourceGroup -Times 1 -Exactly -ParameterFilter {
            $Name -eq $Group -and $Location -eq 'region-first'
        }
        Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter {
            $ObjectId -eq '00000000-0000-0000-0000-000000000002' -and
            $RoleDefinitionId -eq '8e3af657-a8ff-443c-a75c-2fe8c4bcb635' -and
            $Scope -eq "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/$Group"
        }
        Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
            $ResourceGroupName -eq $Group -and $Mode -eq 'Incremental' -and
            $TemplateParameterObject.location -eq 'region-first'
        }
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
        ($credentials | Where-Object { $_.HackboxCredential.name -eq 'Region' }).HackboxCredential.value |
            Should -Be 'region-first'
        ($credentials | Where-Object { $_.HackboxCredential.name -eq 'ResourceGroupName' }).HackboxCredential.value |
            Should -Be $Group
    }

    It 'does not duplicate an existing participant RG Owner grant on a standard run' {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke New-AzRoleAssignment -Times 0
        Should -Invoke New-AzResourceGroup -Times 0
    }

    It 'removes only participants direct subscription Reader grants' {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        $subscriptionScope = '/subscriptions/00000000-0000-0000-0000-000000000001'
        Mock Get-AzRoleAssignment {
            @(
                @{
                    Scope = $subscriptionScope
                    ObjectId = '00000000-0000-0000-0000-000000000002'
                    RoleDefinitionId = "$subscriptionScope/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
                }
                @{
                    Scope = $subscriptionScope
                    ObjectId = '00000000-0000-0000-0000-000000000002'
                    RoleDefinitionId = "$subscriptionScope/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
                }
                @{
                    Scope = $subscriptionScope
                    ObjectId = '00000000-0000-0000-0000-000000000099'
                    RoleDefinitionId = "$subscriptionScope/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
                }
                @{
                    Scope = "$subscriptionScope/resourceGroups/participant"
                    ObjectId = '00000000-0000-0000-0000-000000000002'
                    RoleDefinitionId = "$subscriptionScope/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
                }
                @{
                    Scope = "$subscriptionScope/resourceGroups/participant"
                    ObjectId = '00000000-0000-0000-0000-000000000002'
                    RoleDefinitionId = "$subscriptionScope/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
                    Condition = $null
                }
            )
        }

        & $script:Hook @script:Inputs | Out-Null

        Should -Invoke Remove-AzRoleAssignment -Times 1 -Exactly -ParameterFilter {
            $ObjectId -eq '00000000-0000-0000-0000-000000000002' -and
            $RoleDefinitionId -eq 'acdd72a7-3385-48ef-bd42-f606fba81ae7' -and
            $Scope -eq $subscriptionScope
        }
        Should -Invoke New-AzRoleAssignment -Times 0
    }

    It 'accepts comma-separated platform preferences without adding a fallback region' {
        $script:Inputs.PreferredLocation = @(' region-first, region-second, ')
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -ParameterFilter {
            ($PreferredLocations -join ',') -eq 'region-first,region-second'
        }
    }

    It 'refuses destructive initial fallback without an organizer disposable-scope tag' {
        Mock Get-AzResourceGroup {
            @{
                ResourceGroupName = 'participant'
                Location = 'region-first'
                ProvisioningState = 'Succeeded'
                Tags = @{}
            }
        }
        { & $script:Hook @script:Inputs } | Should -Throw '*not explicitly marked disposable*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
    }

    It 'preserves existing RG metadata instead of treating resource-empty as disposable: <Metadata>' -ForEach @(
        @{ Metadata = 'tags' }
        @{ Metadata = 'locks' }
        @{ Metadata = 'deployment history' }
        @{ Metadata = 'extra access grants' }
        @{ Metadata = 'conditional Owner access' }
    ) {
        switch ($Metadata) {
            'tags' {
                Mock Get-AzResourceGroup {
                    @{
                        ResourceGroupName = 'participant'
                        Location = 'region-first'
                        ProvisioningState = 'Succeeded'
                        Tags = @{ 'bootcamp-disposable-initial-scope' = 'true'; 'platform-allocation' = 'keep' }
                    }
                }
            }
            'locks' { Mock Get-AzResourceLock { @{ Name = 'keep-platform-scope' } } }
            'deployment history' { Mock Get-AzResourceGroupDeployment { @{ DeploymentName = 'prior-work' } } }
            'extra access grants' {
                Mock Get-AzRoleAssignment {
                    @{
                        Scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant'
                        ObjectId = '00000000-0000-0000-0000-000000000099'
                        RoleDefinitionId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
                    }
                }
            }
            'conditional Owner access' {
                Mock Get-AzRoleAssignment {
                    @{
                        Scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant'
                        ObjectId = '00000000-0000-0000-0000-000000000002'
                        RoleDefinitionId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
                        Condition = 'a platform access constraint'
                    }
                }
            }
        }
        { & $script:Hook @script:Inputs } | Should -Throw '*not disposable*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke Remove-MhhResourceGroup -Times 0
    }

    It 'rejects a wrong authenticated subscription without switching context' {
        Mock Get-AzContext { @{ Subscription = @{ Id = 'wrong-subscription' } } }
        { & $script:Hook @script:Inputs } | Should -Throw '*authenticated subscription*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'requires the platform RG name for <Mode>' -ForEach @(
        @{ Mode = 'resourcegroup' }
        @{ Mode = 'resourcegroup-with-subscriptionowner' }
    ) {
        $script:Inputs.DeploymentType = $Mode
        $script:Inputs.ResourceGroupName = ''
        { & $script:Hook @script:Inputs } | Should -Throw '*ResourceGroupName must be provided*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
    }

    It 'requires participant object IDs before it can grant workload access' {
        $script:Inputs.AllowedEntraUserIds = @()
        { & $script:Hook @script:Inputs } | Should -Throw '*AllowedEntraUserIds must contain*'
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 0
    }

    It 'derives a stable participant RG in subscription mode without a pre-created RG' {
        Mock Get-AzResourceGroup { @() }
        $script:Inputs.DeploymentType = 'subscription'
        $script:Inputs.ResourceGroupName = ''
        $credentials = @(& $script:Hook @script:Inputs)
        Should -Invoke Get-MhhStableHash -Times 1
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -ParameterFilter {
            $ResourceGroupName -eq 'lab-a1b2c3d4e5f6a1b2c3d4e5f6'
        }
        ($credentials | Where-Object { $_.HackboxCredential.name -eq 'ResourceGroupName' }).HackboxCredential.value |
            Should -Be 'lab-a1b2c3d4e5f6a1b2c3d4e5f6'
    }

    It 'publishes nothing when an incremental deployment fails' {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        Mock New-AzResourceGroupDeployment { @{ ProvisioningState = 'Failed'; Outputs = @{} } }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*Foundry core deployment did not succeed*'
        $published.Count | Should -Be 0
    }

    It 'publishes nothing when the provisioner cannot upload the baseline dataset' {
        Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = 403; Content = 'Forbidden'; Headers = @{} } }
        Mock Start-Sleep {}
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*baseline*403*'
        $published.Count | Should -Be 0
    }

    It 'uploads every ticket and publishes a queryable keyless baseline index: <Path>' -ForEach @(
        @{ Path = 'incremental' }
        @{ Path = 'initial fallback' }
    ) {
        if ($Path -eq 'incremental') { $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null }
        $legacyBlob = @{ Rows = 0; Length = 12; Content = 'keep legacy' }
        $global:ProvisioningTestDataPlane.Blobs['/baseline/participant.txt'] = $legacyBlob
        $credentials = @(& $script:Hook @script:Inputs)
        $indexName = ($credentials | Where-Object { $_.HackboxCredential.name -eq 'BaselineIndexName' }).HackboxCredential.value
        $indexName | Should -Be 'bootcamp-baseline-v1'
        @($global:ProvisioningTestDataPlane.Blobs.Keys | Where-Object { $_ -like '/shared-baseline/dataset-v1/*' }).Count |
            Should -Be 10
        @($global:ProvisioningTestDataPlane.Blobs.Keys | Where-Object { $_ -like '/shared-articles/it-support-articles/*.md' }).Count |
            Should -Be 17
        $global:ProvisioningTestDataPlane.Foundry.Datasets['lab03-support-golden-jsonl-v2/1'].dataUri |
            Should -Be 'https://stexample.blob.core.windows.net/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl'
        @($global:ProvisioningTestDataPlane.Blobs.Keys | Where-Object { $_ -like '/lab3-evaluation/evals/*' }).Count |
            Should -Be 1
        $global:ProvisioningTestDataPlane.Blobs['/baseline/participant.txt'] | Should -Be $legacyBlob
        @($global:ProvisioningTestDataPlane.Requests | Where-Object {
            ([uri]$_.Uri).AbsolutePath -match '^/baseline(?:/|$)'
        }).Count | Should -Be 0
        ($global:ProvisioningTestDataPlane.Blobs.Values | Measure-Object -Property Rows -Sum).Sum | Should -Be 100000
        @($global:ProvisioningTestDataPlane.Blobs.Values | Where-Object { $_.Length -gt 15MB }).Count | Should -Be 0
        $global:ProvisioningTestDataPlane.IndexedRows | Should -Be 100000
        $source = $global:ProvisioningTestDataPlane.Search.datasources['bootcamp-baseline-v1-source']
        $source.container.name | Should -Be 'shared-baseline'
        $source.container.query | Should -Be 'dataset-v1/'
        $source.credentials.connectionString |
            Should -Be 'ResourceId=/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/participant/providers/Microsoft.Storage/storageAccounts/stexample;'
        $source.identity | Should -BeNullOrEmpty
        $indexer = $global:ProvisioningTestDataPlane.Search.indexers['bootcamp-baseline-v1-indexer']
        $indexer.parameters.configuration.parsingMode | Should -Be 'delimitedText'
        $indexer.parameters.configuration.firstLineContainsHeaders | Should -BeTrue
        $indexer.targetIndexName | Should -Be $indexName
        $state = $global:ProvisioningTestDataPlane
        $searchRequests = @($state.Requests | Where-Object { ([uri]$_.Uri).Host -eq 'srch.example.search.windows.net' })
        $searchRequests.Count | Should -BeGreaterThan 0
        @($searchRequests | Where-Object { ([uri]$_.Uri).Query -notmatch 'api-version=2026-10-01(?:&|$)' }).Count |
            Should -Be 0
        $fields = $state.Search.indexes['bootcamp-baseline-v1'].fields
        ($fields.name -join ',') | Should -Be (
            'ticket_id,created_at,customer_id,customer_segment,channel,product_area,issue_type,priority,status,sla_plan,' +
            'initial_message,agent_first_reply,resolution_summary,resolution_time_hours,reopened,customer_sentiment,' +
            'csat_score,has_attachment,platform,region'
        )
        @($fields | Where-Object key -eq $true).name | Should -Be 'ticket_id'
        @($fields | Where-Object { $_.type -ne 'Edm.String' -or -not $_.retrievable }).Count | Should -Be 0
        $query = @($state.Requests | Where-Object { $_.Uri -match '/docs/search\.post\.search\?' })[-1].Body |
            ConvertFrom-Json -AsHashtable
        $query.search | Should -Be 'password'
        $query.filter | Should -Be "ticket_id eq 'TCKT_000001'"
        $query.searchFields | Should -Be 'initial_message'
    }

    It 'publishes nothing when an article upload fails' {
        Mock Invoke-WebRequest {
            if ($Uri -like '*/shared-articles/it-support-articles/*' -and [string]$Method -eq 'Put') {
                return [pscustomobject]@{ StatusCode = 400; Content = 'Article upload rejected'; Headers = @{} }
            }
            Invoke-FakeAzureDataPlane -Uri $Uri -Method $Method -Headers $Headers -Body $Body -State $global:ProvisioningTestDataPlane
        }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*it-support-articles*400*Article upload rejected*'
        $published.Count | Should -Be 0
    }

    It 'preserves existing Storage tags while replacing the security control tag' {
        Mock Get-AzResource {
            @(
                @{ ResourceType = 'Microsoft.Storage/storageAccounts'; Name = 'stexample'; Tags = @{ owner = 'team'; securitycontrol = 'Enforce' } }
                @{ ResourceType = 'Microsoft.Storage/storageAccounts'; Name = 'stuntagged'; Tags = $null }
            )
        }
        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
            $tags = $TemplateParameterObject.existingStorageAccountTags
            $tags['stexample']['owner'] -eq 'team' -and
            -not $tags['stexample'].ContainsKey('securitycontrol') -and
            $tags['stuntagged'].Count -eq 0
        }
    }

    It 'does not publish a baseline when policy still blocks Storage network access' {
        $global:ProvisioningTestDataPlane.StoragePublicNetworkAccess = 'Disabled'
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*Storage public network access is disabled by policy*'
        $published.Count | Should -Be 0
        $global:ProvisioningTestDataPlane.Search.indexes.Count | Should -Be 0
    }

    It 'refuses an unexpected blob in the reserved dataset prefix without deleting it' {
        $foreignBlob = @{ Length = 42; Rows = 1; Hash = 'participant-data'; Md5 = 'participant-data' }
        $global:ProvisioningTestDataPlane.Blobs['/shared-baseline/dataset-v1/participant.csv'] = $foreignBlob
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*unexpected blob*'
        $published.Count | Should -Be 0
        $global:ProvisioningTestDataPlane.Blobs['/shared-baseline/dataset-v1/participant.csv'] | Should -Be $foreignBlob
        $global:ProvisioningTestDataPlane.Search.indexers.Count | Should -Be 0
    }

    It 'does not publish credentials and reports the indexing error when retries cannot recover' {
        $global:ProvisioningTestDataPlane.IndexerResult = @{
            status = 'transientFailure'
            startTime = '2026-11-25T13:00:00Z'
            errorMessage = 'Search identity cannot read the baseline container'
            itemsFailed = 1
            errors = @()
        }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*Search identity cannot read the baseline container*'
        $published.Count | Should -Be 0
    }

    It 'recovers from a transient indexer failure with only item-level diagnostics' {
        $state = $global:ProvisioningTestDataPlane
        $state.IndexerResult = @{
            status = 'transientFailure'
            startTime = '2026-11-25T13:00:00Z'
            itemsFailed = 1
            errors = @(@{ statusCode = 403; errorMessage = 'Role assignment is not effective yet' })
        }
        $state.RecoveryResult = @{ status = 'success'; itemsFailed = 0; errors = @() }
        $credentials = @(& $script:Hook @script:Inputs)
        ($credentials | Where-Object { $_.HackboxCredential.name -eq 'BaselineIndexName' }).HackboxCredential.value |
            Should -Be 'bootcamp-baseline-v1'
        @($state.Requests | Where-Object { $_.Uri -match '/search\.run\?' }).Count | Should -Be 1
    }

    It 'preserves existing participant work on a <Scenario> rerun' -ForEach @(
        @{ Scenario = 'compatible' }
        @{ Scenario = 'modified key mapping' }
    ) {
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-example' } }
        & $script:Hook @script:Inputs | Out-Null
        $state = $global:ProvisioningTestDataPlane
        $state.Search.indexes['participant-lab-index'] = @{ name = 'participant-lab-index'; custom = 'keep' }
        $state.Search.indexes['bootcamp-baseline-v1'].fields += @{
            name = 'participant_notes'; type = 'Edm.String'; searchable = $true; retrievable = $true
        }
        if ($Scenario -eq 'modified key mapping') {
            $state.Search.indexers['bootcamp-baseline-v1-indexer'].fieldMappings[0].mappingFunction = @{ name = 'base64Encode' }
        }
        $before = $state.Requests.Count
        if ($Scenario -eq 'compatible') {
            $credentials = @(& $script:Hook @script:Inputs)
            ($credentials | Where-Object { $_.HackboxCredential.name -eq 'BaselineIndexName' }).HackboxCredential.value |
                Should -Be 'bootcamp-baseline-v1'
        } else {
            $published = [System.Collections.Generic.List[object]]::new()
            { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
                Should -Throw '*incompatible*not overwritten*'
            $published.Count | Should -Be 0
        }
        $state.Search.indexes['participant-lab-index'].custom | Should -Be 'keep'
        @($state.Search.indexes['bootcamp-baseline-v1'].fields | Where-Object name -eq 'participant_notes').Count |
            Should -Be 1
        @($state.Requests | Select-Object -Skip $before | Where-Object {
            $_.Method -in @('Put', 'Delete') -or $_.Uri -match '/search\.run\?'
        }).Count | Should -Be 0
    }

    It 'does not recreate a missing indexer over a populated baseline index on rerun' {
        & $script:Hook @script:Inputs | Out-Null
        $state = $global:ProvisioningTestDataPlane
        $state.Search.indexers.Remove('bootcamp-baseline-v1-indexer')
        $state.Search.indexes['bootcamp-baseline-v1'].fields += @{
            name = 'participant_notes'; type = 'Edm.String'; searchable = $true; retrievable = $true
        }
        $before = $state.Requests.Count
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*indexer*missing*populated*'
        $published.Count | Should -Be 0
        @($state.Search.indexes['bootcamp-baseline-v1'].fields | Where-Object name -eq 'participant_notes').Count |
            Should -Be 1
        @($state.Requests | Select-Object -Skip $before | Where-Object {
            $_.Method -in @('Put', 'Delete') -or $_.Uri -match '/search\.run\?'
        }).Count | Should -Be 0
    }

    It 'repairs an incomplete baseline index on rerun without replacing Search objects or participant fields' {
        & $script:Hook @script:Inputs | Out-Null
        $env:BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING = $null
        Mock Get-AzResource { @{ ResourceType = 'Microsoft.Search/searchServices'; Name = 'srch-example' } }
        $state = $global:ProvisioningTestDataPlane
        $state.IndexedRows = 40000
        $state.Search.indexes['bootcamp-baseline-v1'].fields += @{
            name = 'participant_notes'; type = 'Edm.String'; searchable = $true; retrievable = $true
        }
        $before = $state.Requests.Count
        $credentials = @(& $script:Hook @script:Inputs)
        ($credentials | Where-Object { $_.HackboxCredential.name -eq 'BaselineIndexName' }).HackboxCredential.value |
            Should -Be 'bootcamp-baseline-v1'
        $state.IndexedRows | Should -Be 100000
        $rerun = @($state.Requests | Select-Object -Skip $before)
        $repair = @($rerun | Where-Object { $_.Uri -match '/search\.(reset|run)\?' } | ForEach-Object { $_.Uri -replace '.*/search\.(\w+)\?.*', '$1' })
        ($repair -join ',') | Should -Be 'reset,run'
        @($rerun | Where-Object { $_.Method -in @('Put', 'Delete') }).Count | Should -Be 0
        @($state.Search.indexes['bootcamp-baseline-v1'].fields | Where-Object name -eq 'participant_notes').Count |
            Should -Be 1
    }

    It 'fails fast with a clear message when a repaired baseline index is still incomplete' {
        & $script:Hook @script:Inputs | Out-Null
        $state = $global:ProvisioningTestDataPlane
        $state.IndexedRows = 40000
        $state.RepairRows = 90000
        $before = $state.Requests.Count
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*repair*90000 of 100000*'
        $published.Count | Should -Be 0
        @($state.Requests | Select-Object -Skip $before | Where-Object { $_.Uri -match '/search\.status\?' }).Count |
            Should -BeLessThan 10
    }

    It 'rejects an incompatible existing <Resource> without replacing it' -ForEach @(
        @{ Resource = 'blob'; Message = '*different content*not overwritten*' }
        @{ Resource = 'data source'; Message = '*datasources*incompatible*not overwritten*' }
        @{ Resource = 'legacy data source'; Message = '*datasources*incompatible*not overwritten*' }
    ) {
        & $script:Hook @script:Inputs | Out-Null
        $state = $global:ProvisioningTestDataPlane
        if ($Resource -eq 'blob') {
            $state.Blobs['/shared-baseline/dataset-v1/part-000.csv'].Hash = 'participant-edited'
        } elseif ($Resource -eq 'legacy data source') {
            $state.Search.datasources['bootcamp-baseline-v1-source'].container.name = 'baseline'
        } else {
            $state.Search.datasources['bootcamp-baseline-v1-source'].Remove('credentials')
        }
        $before = $state.Requests.Count
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } | Should -Throw $Message
        $published.Count | Should -Be 0
        @($state.Requests | Select-Object -Skip $before | Where-Object { $_.Method -in @('Put', 'Delete') }).Count |
            Should -Be 0
    }

    It 'publishes nothing if a successful deployment omits required output' {
        Mock Invoke-MhhDeploymentWithRegionFallback {
            @{ Success = $true; LocationUsed = 'region-first'; Outputs = @{ ChatDeploymentName = 'chat' } }
        }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*missing required output*'
        $published.Count | Should -Be 0
    }

    It 'uploads the golden dataset separately, verifies binary knowledge file responses, and attaches the toolbox to a prompt agent' {
        $assets = Invoke-TestEvals
        $state = $global:ProvisioningTestDataPlane
        $assets.EvalsDatasetName | Should -Be 'lab03-support-golden-jsonl-v2'
        $dataset = $state.Foundry.Datasets['lab03-support-golden-jsonl-v2/1']
        $dataset.type | Should -Be 'uri_file'
        $dataset.connectionName | Should -Be 'bootcamp-evals-storage'
        $dataset.dataUri | Should -Be 'https://stexample.blob.core.windows.net/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl'
        @($state.Blobs['/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl'].Content -split "`n" | Where-Object { $_ }) |
            Should -HaveCount 8
        $state.Foundry.Files.Count | Should -Be 3
        @($state.Foundry.Files.Values | Where-Object { $_.filename -like '*golden*' }).Count | Should -Be 0
        $state.Foundry.Stores[$assets.EvalsVectorStoreId].file_ids.Count | Should -Be 3
        $toolbox = $state.Foundry.toolboxes[$assets.EvalsToolboxName][0]
        $toolbox.tools[0].type | Should -Be 'file_search'
        $toolbox.tools[0].vector_store_ids[0] | Should -Be $assets.EvalsVectorStoreId
        $agent = $state.Foundry.agents[$assets.EvalsAgentName][0]
        $agent.definition.kind | Should -Be 'prompt'
        $agent.definition.model | Should -Be 'bootcamp-chat'
        $agent.definition.instructions | Should -Match 'Routing override:.*wait until Monday'
        $agent.definition.tools[0].type | Should -Be 'mcp'
        $agent.definition.tools[0].server_url | Should -BeLike '*/toolboxes/bootcamp-support-evals/versions/1/mcp?api-version=v1'
        $agent.definition.tools[0].project_connection_id | Should -Be 'bootcamp-evals-toolbox'
        $state.Foundry.Connections['bootcamp-evals-toolbox'].properties.authType | Should -Be 'UserEntraToken'
        $state.Foundry.Connections['bootcamp-evals-toolbox'].properties.audience | Should -Be 'https://ai.azure.com'
    }

    It 'publishes a separate JSONL dataset without touching a conflicting legacy CSV dataset' {
        $state = $global:ProvisioningTestDataPlane
        $legacy = @{
            id = 'legacy-csv-dataset'
            type = 'uri_file'
            dataUri = 'https://stexample.blob.core.windows.net/baseline/evals/support-golden-v2.csv'
            tags = @{ sha256 = 'legacy-csv' }
        }
        $state.Foundry.Datasets['support-golden-v2/1'] = $legacy.Clone()

        $assets = Invoke-TestEvals

        $assets.EvalsDatasetName | Should -Be 'lab03-support-golden-jsonl-v2'
        $preservedLegacy = $state.Foundry.Datasets['support-golden-v2/1']
        $preservedLegacy.id | Should -Be $legacy.id
        $preservedLegacy.type | Should -Be $legacy.type
        $preservedLegacy.dataUri | Should -Be $legacy.dataUri
        $preservedLegacy.tags.sha256 | Should -Be $legacy.tags.sha256
        $state.Foundry.Datasets['lab03-support-golden-jsonl-v2/1'].dataUri |
            Should -Be 'https://stexample.blob.core.windows.net/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl'
        @($state.Requests | Where-Object {
            $_.Method -in @('Put', 'Patch', 'Delete') -and $_.Uri -like '*/datasets/support-golden-v2/*'
        }) | Should -BeNullOrEmpty
        (Get-FileHash (Join-Path $PSScriptRoot '..\..\labs\03-evaluate\dataset\lab03-support-golden-jsonl-v2.jsonl')).Hash |
            Should -Be (Get-FileHash (Join-Path $PSScriptRoot '..\..\labs\03-evaluate\dataset\support-golden-v2.jsonl')).Hash
    }

    It 'also accepts text responses when verifying evaluation knowledge files' {
        $global:ProvisioningTestDataPlane.EvalsFileContentAsString = $true
        $assets = Invoke-TestEvals
        $global:ProvisioningTestDataPlane.Foundry.Stores[$assets.EvalsVectorStoreId].file_ids | Should -HaveCount 3
    }

    It 'reuses a project toolbox connection when sharing is reported as <Shared>' -ForEach @(
        @{ Shared = $false }
        @{ Shared = $true }
    ) {
        $state = $global:ProvisioningTestDataPlane
        $state.EvalsConnectionSharedToAll = $Shared
        $assets = Invoke-TestEvals
        $state.Foundry.Connections['bootcamp-evals-toolbox'].properties.isSharedToAll | Should -Be $Shared
        $create = @($state.Requests | Where-Object {
            $_.Method -eq 'Put' -and $_.Uri -like '*/connections/bootcamp-evals-toolbox?*'
        })
        $create | Should -HaveCount 1
        ($create[0].Body | ConvertFrom-Json -AsHashtable).properties.isSharedToAll | Should -BeTrue
        $before = $state.Requests.Count
        (Invoke-TestEvals).EvalsAgentVersion | Should -Be $assets.EvalsAgentVersion
        @($state.Requests | Select-Object -Skip $before | Where-Object {
            $_.Method -in @('Put', 'Patch', 'Delete') -and $_.Uri -like '*/connections/bootcamp-evals-toolbox?*'
        }).Count | Should -Be 0
    }

    It 'rejects a project toolbox connection with a <Problem> sharing value' -ForEach @(
        @{ Problem = 'missing' }
        @{ Problem = 'non-Boolean' }
    ) {
        $null = Invoke-TestEvals
        $state = $global:ProvisioningTestDataPlane
        $properties = $state.Foundry.Connections['bootcamp-evals-toolbox'].properties
        if ($Problem -eq 'missing') { $properties.Remove('isSharedToAll') } else { $properties.isSharedToAll = 'invalid' }
        $before = $state.Requests.Count
        { Invoke-TestEvals } | Should -Throw '*toolbox connection*incompatible*not overwritten*'
        @($state.Requests | Select-Object -Skip $before | Where-Object {
            $_.Method -in @('Put', 'Patch', 'Delete') -and $_.Uri -like '*/connections/bootcamp-evals-toolbox?*'
        }).Count | Should -Be 0
    }

    It 'provisions evaluation assets when the ARM project has no amlWorkspace property' {
        $state = $global:ProvisioningTestDataPlane
        $state.ProjectProperties.ContainsKey('amlWorkspace') | Should -BeFalse
        $assets = Invoke-TestEvals
        $assets.EvalsDatasetName | Should -Be 'lab03-support-golden-jsonl-v2'
        $fileRequests = @($state.Requests | Where-Object { $_.Uri -like '*/openai/v1/*' })
        $fileRequests.Count | Should -BeGreaterThan 0
        foreach ($request in $fileRequests) {
            $request.Uri | Should -BeLike 'https://foundry.example/api/projects/lab3/openai/v1/*'
            $request.Headers.ContainsKey('x-aml-project-id') | Should -BeFalse
        }
        @($state.Requests | Where-Object {
            ([uri]$_.Uri).Host -eq 'management.azure.com' -and
                ([uri]$_.Uri).AbsolutePath.EndsWith('/projects/lab3')
        }).Count | Should -Be 0
        $state.Foundry.Files.Count | Should -Be 3
        $state.Foundry.Stores[$assets.EvalsVectorStoreId].file_ids | Should -HaveCount 3
    }

    It 'provisions evaluation assets from the isolated MicroHack lab directory without sibling participant labs' {
        $runner = Join-Path $TestDrive 'microhack'
        $null = New-Item -ItemType Directory -Path $runner -Force
        Copy-Item (Join-Path $PSScriptRoot '..\..\labautomation') (Join-Path $runner 'lab') -Recurse
        (Join-Path $runner 'labs') | Should -Not -Exist

        $assets = & (Join-Path $runner 'lab\provision-evals.ps1') `
            -ProjectEndpoint 'https://foundry.example/api/projects/lab3' `
            -ProjectResourceId '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3' `
            -ChatDeploymentName 'bootcamp-chat' -StorageAccountName 'stexample' -ContainerName 'lab3-evaluation'

        $assets.EvalsDatasetName | Should -Be 'lab03-support-golden-jsonl-v2'
        $state = $global:ProvisioningTestDataPlane
        $source = Join-Path $PSScriptRoot '..\..\labs\03-evaluate'
        $state.Blobs['/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl'].Content |
            Should -BeExactly ([IO.File]::ReadAllText((Join-Path $source 'dataset\lab03-support-golden-jsonl-v2.jsonl')))
        $state.Foundry.Files.Count | Should -Be 3
        foreach ($file in Get-ChildItem (Join-Path $source 'knowledge') -File) {
            $uploaded = @($state.Foundry.Files.Values | Where-Object { $_.filename.EndsWith("-$($file.Name)") })
            $uploaded | Should -HaveCount 1
            $uploaded[0].Content | Should -BeExactly ([IO.File]::ReadAllText($file.FullName))
        }
        $state.Foundry.Stores[$assets.EvalsVectorStoreId].file_ids | Should -HaveCount 3
    }

    It 'reuses the pinned baseline through paginated listings and preserves participant agent and toolbox versions' {
        $original = Invoke-TestEvals
        $state = $global:ProvisioningTestDataPlane
        foreach ($kind in @('agents', 'toolboxes')) {
            $name = if ($kind -eq 'agents') { $original.EvalsAgentName } else { $original.EvalsToolboxName }
            $participant = $state.Foundry[$kind][$name][0] | ConvertTo-Json -Depth 50 | ConvertFrom-Json -AsHashtable
            $participant.version = '2'
            $participant.id = "participant-$kind"
            if ($kind -eq 'agents') { $participant.definition.instructions = 'Participant fixed routing.' } else {
                $participant.tools = @(@{ type = 'web_search' })
            }
            $state.Foundry[$kind][$name] += $participant
        }
        $state.EvalsPageSize = 1
        $state.EvalsMcpSse = $true
        $before = $state.Requests.Count
        $rerun = Invoke-TestEvals
        $rerun.EvalsAgentVersion | Should -Be $original.EvalsAgentVersion
        $rerun.EvalsToolboxVersion | Should -Be $original.EvalsToolboxVersion
        $rerun.EvalsVectorStoreId | Should -Be $original.EvalsVectorStoreId
        @($state.Requests | Select-Object -Skip $before | Where-Object {
            $_.Method -in @('Put', 'Patch', 'Delete') -or
            ($_.Method -eq 'Post' -and $_.Uri -notlike '*/search' -and $_.Uri -notlike '*/mcp?*')
        }).Count | Should -Be 0
        $state.Foundry.agents[$original.EvalsAgentName][1].definition.instructions | Should -Be 'Participant fixed routing.'
        $state.Foundry.toolboxes[$original.EvalsToolboxName][1].tools[0].type | Should -Be 'web_search'
    }

    It 'stops on incompatible existing eval <Resource> without overwriting it' -ForEach @(
        @{ Resource = 'dataset'; Message = '*dataset*incompatible*not overwritten*' }
        @{ Resource = 'legacy dataset URI'; Message = '*dataset*incompatible*not overwritten*' }
        @{ Resource = 'file'; Message = '*file*different content*not replaced*' }
        @{ Resource = 'store'; Message = '*vector store*incompatible*not modified*' }
        @{ Resource = 'toolbox'; Message = '*toolboxes*no compatible*not modified*' }
        @{ Resource = 'connection'; Message = '*connection*incompatible*not overwritten*' }
        @{ Resource = 'agent'; Message = '*agents*no compatible*not modified*' }
    ) {
        $assets = Invoke-TestEvals
        $state = $global:ProvisioningTestDataPlane
        switch ($Resource) {
            dataset { $state.Foundry.Datasets['lab03-support-golden-jsonl-v2/1'].tags.sha256 = 'participant' }
            'legacy dataset URI' {
                $state.Foundry.Datasets['lab03-support-golden-jsonl-v2/1'].dataUri =
                    'https://stexample.blob.core.windows.net/baseline/evals/lab03-support-golden-jsonl-v2.jsonl'
            }
            file {
                $file = $state.Foundry.Files['file-1']
                $firstCharacter = if ($file.Content[0] -eq 'X') { 'Y' } else { 'X' }
                $file.Content = $firstCharacter + $file.Content.Substring(1)
                [Text.Encoding]::UTF8.GetByteCount($file.Content) | Should -Be $file.bytes
            }
            store { $state.Foundry.Stores[$assets.EvalsVectorStoreId].metadata['bootcamp-source-sha256'] = 'participant' }
            toolbox { $state.Foundry.toolboxes[$assets.EvalsToolboxName][0].tools = @(@{ type = 'web_search' }) }
            connection { $state.Foundry.Connections['bootcamp-evals-toolbox'].properties.authType = 'None' }
            agent { $state.Foundry.agents[$assets.EvalsAgentName][0].definition.model = 'participant-model' }
        }
        $before = $state.Requests.Count
        { Invoke-TestEvals } | Should -Throw $Message
        @($state.Requests | Select-Object -Skip $before | Where-Object {
            $_.Method -in @('Put', 'Patch', 'Delete') -or
            ($_.Method -eq 'Post' -and $_.Uri -notlike '*/search' -and $_.Uri -notlike '*/mcp?*')
        }).Count | Should -Be 0
    }

    It 'does not replay an uncertain file create and reconciles the partial upload on rerun' {
        Mock Invoke-WebRequest {
            if ($Uri -eq 'https://foundry.example/api/projects/lab3/openai/v1/files' -and $Method -eq 'Post' -and
                $global:ProvisioningTestDataPlane.Foundry.Files.Count -eq 2) {
                return [pscustomobject]@{ StatusCode = 500; Content = 'Uncertain create'; Headers = @{} }
            }
            Invoke-FakeAzureDataPlane -Uri $Uri -Method $Method -Headers $Headers -Body $Body -State $global:ProvisioningTestDataPlane
        }
        { Invoke-TestEvals } | Should -Throw '*HTTP 500*'
        Should -Invoke Invoke-WebRequest -Times 3 -Exactly -ParameterFilter {
            $Uri -eq 'https://foundry.example/api/projects/lab3/openai/v1/files' -and $Method -eq 'Post'
        }
        Mock Invoke-WebRequest {
            Invoke-FakeAzureDataPlane -Uri $Uri -Method $Method -Headers $Headers -Body $Body -State $global:ProvisioningTestDataPlane
        }
        Invoke-TestEvals | Out-Null
        $global:ProvisioningTestDataPlane.Foundry.Files.Count | Should -Be 3
        $global:ProvisioningTestDataPlane.Foundry.Stores.Count | Should -Be 1
    }

    It 'does not provision the toolbox before <Status> knowledge ingestion is resolved' -ForEach @(
        @{ Status = 'failed'; Message = '*ingestion failed*' }
        @{ Status = 'in_progress'; Message = '*ingestion did not finish*' }
    ) {
        $state = $global:ProvisioningTestDataPlane
        $state.EvalsIngestionStatus = $Status
        { Invoke-TestEvals } | Should -Throw $Message
        $state.Foundry.toolboxes.Count | Should -Be 0
        $state.Foundry.agents.Count | Should -Be 0
    }

    It 'refuses an incomplete existing store rather than silently replacing it' {
        $assets = Invoke-TestEvals
        $state = $global:ProvisioningTestDataPlane
        $state.Foundry.Stores[$assets.EvalsVectorStoreId].file_ids = @('file-1', 'file-2')
        { Invoke-TestEvals } | Should -Throw '*exactly the three expected knowledge files*'
        $state.Foundry.Stores.Count | Should -Be 1
    }

    It 'publishes no credentials when eval knowledge is not queryable' {
        $global:ProvisioningTestDataPlane.EvalsSearchEmpty = $true
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*did not retrieve the urgent support policy*'
        $published.Count | Should -Be 0
    }

    It 'does not create an agent when toolbox discovery returns a JSON-RPC error' {
        $global:ProvisioningTestDataPlane.EvalsMcpError = $true
        { Invoke-TestEvals } | Should -Throw '*toolbox MCP initialize failed*Toolbox denied*'
        $global:ProvisioningTestDataPlane.Foundry.agents.Count | Should -Be 0
    }

    It 'publishes nothing when the new required <Output> is missing' -ForEach @(
        @{ Output = 'Lab1ProjectEndpoint' }
        @{ Output = 'Lab6ProjectEndpoint' }
        @{ Output = 'McpServerUrl' }
        @{ Output = 'McpConnectionName' }
        @{ Output = 'JudgeDeploymentName' }
        @{ Output = 'Lab3ProjectResourceId' }
        @{ Output = 'Lab6ProjectResourceId' }
        @{ Output = 'StorageArticlesContainerName' }
        @{ Output = 'StorageEvalsContainerName' }
    ) {
        Mock Invoke-MhhDeploymentWithRegionFallback {
            $outputs = @{
                Lab1ProjectEndpoint = 'https://foundry.example/api/projects/lab1'
                Lab2ProjectEndpoint = 'https://foundry.example/api/projects/lab2'
                Lab3ProjectEndpoint = 'https://foundry.example/api/projects/lab3'
                Lab6ProjectEndpoint = 'https://foundry.example/api/projects/lab6'
                ChatDeploymentName = 'bootcamp-chat'
                JudgeDeploymentName = 'bootcamp-judge'
                Lab3ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab3'
                Lab6ProjectResourceId = '/subscriptions/sub/resourceGroups/participant/providers/Microsoft.CognitiveServices/accounts/foundry/projects/lab6'
                EmbeddingDeploymentName = 'bootcamp-embedding'
                McpServerUrl = 'https://mcp.example/mcp'
                McpConnectionName = 'bootcamp-date-time'
                SearchEndpoint = 'https://srch.example.search.windows.net'
                StorageAccountName = 'stexample'
                StorageBaselineContainerName = 'shared-baseline'
                StorageArticlesContainerName = 'shared-articles'
                StorageEvalsContainerName = 'lab3-evaluation'
            }
            $outputs.Remove($Output)
            @{ Success = $true; LocationUsed = 'region-first'; Outputs = $outputs }
        }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw "*missing required output '$Output'*"
        $published.Count | Should -Be 0
        $global:ProvisioningTestDataPlane.Requests.Count | Should -Be 0
    }

    It 'publishes nothing if the deployment omits the Search or Storage values' {
        Mock Invoke-MhhDeploymentWithRegionFallback {
            @{
                Success = $true
                LocationUsed = 'region-first'
                Outputs = @{
                    Lab1ProjectEndpoint = 'https://foundry.example/api/projects/lab1'
                    Lab2ProjectEndpoint = 'https://foundry.example/api/projects/lab2'
                    Lab3ProjectEndpoint = 'https://foundry.example/api/projects/lab3'
                    Lab6ProjectEndpoint = 'https://foundry.example/api/projects/lab6'
                    Lab3ProjectResourceId = '/subscriptions/s/resourceGroups/r/providers/Microsoft.CognitiveServices/accounts/a/projects/lab3'
                    Lab6ProjectResourceId = '/subscriptions/s/resourceGroups/r/providers/Microsoft.CognitiveServices/accounts/a/projects/lab6'
                    ChatDeploymentName = 'bootcamp-chat'
                    EmbeddingDeploymentName = 'bootcamp-embedding'
                    StorageAccountName = 'stexample'
                    StorageBaselineContainerName = 'shared-baseline'
                    StorageArticlesContainerName = 'shared-articles'
                    StorageEvalsContainerName = 'lab3-evaluation'
                }
            }
        }
        $published = [System.Collections.Generic.List[object]]::new()
        { & $script:Hook @script:Inputs | ForEach-Object { $published.Add($_) } } |
            Should -Throw "*missing required output 'SearchEndpoint'*"
        $published.Count | Should -Be 0
    }

    It 'submits a compilable keyless Foundry account and project with participant workload access' {
        $template = Join-Path $PSScriptRoot '..\..\labautomation\foundry-core.bicep'
        $template | Should -Exist
        $compiled = Join-Path $TestDrive 'foundry-core.json'
        & az bicep build --file $template --outfile $compiled --only-show-errors
        $LASTEXITCODE | Should -Be 0
        $arm = Get-Content $compiled -Raw | ConvertFrom-Json -AsHashtable
        $account = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts')
        $account.Count | Should -Be 1
        $account[0].name | Should -Be "[variables('accountName')]"
        $arm.variables.accountName | Should -Be "[format('foundry-bootcamp-{0}', variables('suffix'))]"
        foreach ($item in $account) {
            $item.kind | Should -Be 'AIServices'
            $item.properties.allowProjectManagement | Should -BeTrue
            $item.properties.disableLocalAuth | Should -BeTrue
            $item.identity.type | Should -Be 'SystemAssigned'
        }
        $project = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/projects')
        $project.Count | Should -Be 1
        $project[0].identity.type | Should -Be 'SystemAssigned'
        $project[0].copy.count | Should -Be "[length(variables('labProjects'))]"
        $project[0].copy.batchSize | Should -Be 1 -Because 'project writes on one account must be serialized'
        $project[0].condition | Should -Be "[variables('labProjects')[copyIndex()].enabled]"
        $arm.variables.labProjects.name | Should -Be @('lab1', 'lab2', 'lab3', 'lab4-dev', 'lab4-prod', 'lab5', 'lab6')
        for ($i = 0; $i -lt $arm.variables.labProjects.Count; $i++) {
            $variable = ($arm.variables.labProjects[$i].name -replace '-(\w)', { $_.Groups[1].Value.ToUpper() })
            $arm.variables[$variable] | Should -Be $i -Because "resources reference $variable by index"
        }
        $grant = @(Get-RoleGrants $arm | Where-Object {
            $_.Role -match '53ca6127-db72-4b80-b1b0-d745d6d5456d' -and $_.Principal -match 'participantObjectIds'
        })
        $grant.Count | Should -Be 1
        $grant[0].PrincipalType | Should -Be 'User'
        $grant[0].Scope | Should -Match 'Microsoft.CognitiveServices/accounts'
        foreach ($lab in 'Lab1', 'Lab2', 'Lab3', 'Lab4Dev', 'Lab4Prod', 'Lab5', 'Lab6') {
            $arm.outputs["${lab}ProjectEndpoint"].type | Should -Be 'string'
            $arm.outputs["${lab}ProjectResourceId"].type | Should -Be 'string'
        }
        $arm.parameters.Keys | Should -Not -Contain 'existingFoundryAccountNames'
        $arm.parameters.location.defaultValue | Should -Be '[resourceGroup().location]'
    }

    It 'names every per-project connection uniquely across the shared account' {
        # Foundry rejects a connection name already created by another project on the same account.
        $arm = (Get-CompiledCore).Arm
        $tracing = @($arm.variables.labProjects.tracingConnectionName)
        $tracing.Count | Should -Be $arm.variables.labProjects.Count
        @($tracing | Sort-Object -Unique).Count | Should -Be $tracing.Count
        $search = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' -and $_.properties.category -eq 'CognitiveSearch'
        })
        $search.Count | Should -Be 1
        $search[0].copy | Should -Not -BeNullOrEmpty
        $search[0].name | Should -Match "labProjects'\)\[.*\]\.name"
    }

    It 'sizes every model deployment from lab-config.json within the shared subscription quota' {
        $config = Get-Content (Join-Path $PSScriptRoot '..\..\labautomation\lab-config.json') -Raw | ConvertFrom-Json
        $defaults = Get-Content (Join-Path $PSScriptRoot '..\..\labautomation\lab-defaults.json') -Raw | ConvertFrom-Json
        $config.labsPerSubscription | Should -Be $defaults.labsPerSubscription
        $config.labsPerSubscription | Should -BeGreaterThan 0
        foreach ($entry in $config.modelDeployments.PSObject.Properties) {
            $model = $entry.Value
            $model.sku | Should -Be 'GlobalStandard'
            $model.capacity | Should -BeGreaterThan 10 -Because "$($entry.Name) at 10K TPM caused 429s"
            ($model.capacity * 1000 * $config.labsPerSubscription) | Should -BeLessOrEqual $model.subscriptionQuotaTpm -Because "$($entry.Name) must fit $($config.labsPerSubscription) participants in one subscription"
        }
    }

    It 'adds keyless AI Search and Storage with private shared and lab-owned content containers' {
        $core = Get-CompiledCore
        $arm = $core.Arm
        $search = @($arm.resources | Where-Object type -eq 'Microsoft.Search/searchServices')
        $search.Count | Should -Be 1
        $search[0].apiVersion | Should -Be '2026-11-01'
        $arm.parameters.existingSearchServiceSkus.defaultValue.Count | Should -Be 0
        $arm.variables.existingSearchSku | Should -Match "contains\(parameters\('existingSearchServiceSkus'\), variables\('searchName'\)\)"
        $arm.variables.existingSearchSku | Should -Match ", 'serverless'\)"
        $search[0].sku.name | Should -Be "[variables('searchSku')]"
        $search[0].properties | Should -Match "if\(equals\(variables\('searchSku'\), 'basic'\), createObject\('replicaCount', 1, 'partitionCount', 1\), createObject\(\)\)"
        $search[0].properties | Should -Match "'disableLocalAuth', true"
        $search[0].properties | Should -Not -Match 'authOptions'
        $search[0].identity.type | Should -Be 'SystemAssigned'
        $storage = @($arm.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts')
        $storage.Count | Should -Be 1
        $storage[0].tags | Should -Match 'existingStorageAccountTags'
        $storage[0].tags | Should -Match "'SecurityControl', 'Ignore'"
        $storage[0].properties.publicNetworkAccess | Should -Be 'Enabled'
        $storage[0].properties.networkAcls.defaultAction | Should -Be 'Allow'
        $storage[0].properties.allowSharedKeyAccess | Should -BeFalse
        $storage[0].properties.allowBlobPublicAccess | Should -BeFalse
        $storage[0].properties.defaultToOAuthAuthentication | Should -BeTrue
        @($arm.resources | Where-Object type -eq 'Microsoft.Authorization/policyExemptions').Count | Should -Be 0
        $container = @($arm.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts/blobServices/containers')
        $container.Count | Should -Be 3
        foreach ($output in @('StorageBaselineContainerName', 'StorageArticlesContainerName', 'StorageEvalsContainerName')) {
            $name = $arm.outputs[$output].value
            $declared = @($container | Where-Object { $_.name.EndsWith("'$name')]") })
            $declared.Count | Should -Be 1
            $declared[0].properties.publicAccess | Should -Be 'None'
        }
        $arm.outputs.StorageBaselineContainerName.value | Should -Be 'shared-baseline'
        $arm.outputs.StorageArticlesContainerName.value | Should -Be 'shared-articles'
        $arm.outputs.StorageEvalsContainerName.value | Should -Be 'lab3-evaluation'
        $arm.outputs.SearchEndpoint.type | Should -Be 'string'
        $arm.outputs.StorageAccountName.type | Should -Be 'string'
        $core.Text | Should -Not -Match 'listKeys|listAdminKeys|listQueryKeys|InstrumentationKey'
        $tracing = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' -and
            $_.properties.category -eq 'AppInsights'
        })
        $tracing.Count | Should -Be 1
        $tracing[0].properties.metadata.Remove('ApplicationInsightsConnectionString')
        ($arm | ConvertTo-Json -Depth 100) | Should -Not -Match 'ConnectionString|InstrumentationKey'
    }

    It 'connects workspace-based Application Insights to the Foundry project for keyless tracing' {
        $arm = (Get-CompiledCore).Arm
        $workspace = @($arm.resources | Where-Object type -eq 'Microsoft.OperationalInsights/workspaces')
        $workspace.Count | Should -Be 1
        $workspace[0].properties.features.disableLocalAuth | Should -BeTrue
        $insights = @($arm.resources | Where-Object type -eq 'Microsoft.Insights/components')
        $insights.Count | Should -Be 1
        $insights[0].properties.WorkspaceResourceId | Should -Match 'Microsoft.OperationalInsights/workspaces'
        $insights[0].properties.DisableLocalAuth | Should -BeFalse
        $connection = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' |
            Where-Object { $_.properties.category -eq 'AppInsights' })
        $connection.Count | Should -Be 1
        $connection[0].properties.authType | Should -Be 'ProjectManagedIdentity'
        $connection[0].properties.Keys | Should -Not -Contain 'credentials'
        $connection[0].properties.target | Should -Match 'Microsoft.Insights/components'
        $connection[0].properties.metadata.ApplicationInsightsConnectionString |
            Should -Match "reference\(resourceId\('Microsoft\.Insights/components'.*\.ConnectionString"
        $publisher = @(Get-RoleGrants $arm | Where-Object { $_.Role -match '3913510d-42f4-4e42-8a64-420c390055eb' -and $_.PrincipalType -eq 'ServicePrincipal' })
        $publisher.Count | Should -Be 1
        $publisher[0].Principal | Should -Match 'accounts/projects'
        $publisher[0].PrincipalType | Should -Be 'ServicePrincipal'
        $publisher[0].Scope | Should -Match 'Microsoft.Insights/components'
        $reader = @(Get-RoleGrants $arm | Where-Object Role -Match '43d0d8ad-25c7-4714-9337-8ba259a9fe05')
        $reader.Count | Should -Be 1
        $reader[0].Principal | Should -Be $publisher[0].Principal
        $reader[0].PrincipalType | Should -Be 'ServicePrincipal'
        $reader[0].Scope | Should -Be $publisher[0].Scope
    }

    It 'grants every enabled lab project trace reading only on its connected Application Insights resource' {
        $arm = (Get-CompiledCore -IncludeLab5).Arm
        $reader = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.Authorization/roleAssignments' -and
            $_.properties.roleDefinitionId -eq "[variables('monitoringReaderRoleId')]"
        })
        $reader.Count | Should -Be 1
        $reader[0].copy.count | Should -Be "[length(variables('labProjects'))]"
        $reader[0].condition | Should -Be "[variables('labProjects')[copyIndex()].enabled]"
        $reader[0].properties.principalId | Should -Match "accounts/projects'.*labProjects'\)\[copyIndex\(\)\].*identity.principalId"
        $reader[0].properties.principalType | Should -Be 'ServicePrincipal'
        $reader[0].scope | Should -Match 'Microsoft.Insights/components'
    }

    It 'grants every enabled lab project Blob Data Contributor on the lab storage, so portal File Search uploads work' {
        $arm = (Get-CompiledCore -IncludeLab5).Arm
        $blob = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.Authorization/roleAssignments' -and
            $_.properties.roleDefinitionId -eq "[variables('storageBlobDataContributorRoleId')]" -and
            "$($_.properties.principalId)" -match 'accounts/projects'
        })
        $blob.Count | Should -Be 1
        $blob[0].copy.count | Should -Be "[length(variables('labProjects'))]"
        $blob[0].condition | Should -Be "[variables('labProjects')[copyIndex()].enabled]"
        $blob[0].scope | Should -Match 'Microsoft.Storage/storageAccounts'
    }

    It 'grants participants the agreed Search, Storage and telemetry data-plane roles' {
        $grants = @(Get-RoleGrants (Get-CompiledCore).Arm | Where-Object PrincipalType -eq 'User')
        foreach ($expected in @(
            @{ Role = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'; Scope = 'Microsoft.Storage/storageAccounts' }
            # Portal trace annotations write telemetry with the participant's token (#81).
            @{ Role = '3913510d-42f4-4e42-8a64-420c390055eb'; Scope = 'Microsoft.Insights/components' }
        )) {
            $grant = @($grants | Where-Object Role -Match $expected.Role)
            $grant.Count | Should -Be 1 -Because "participant role $($expected.Role)"
            $grant[0].Principal | Should -Match 'participantObjectIds'
            $grant[0].Scope | Should -Match $expected.Scope
        }
        $grants.Count | Should -Be 5
    }

    It 'grants the authenticated provisioner the scoped access needed to load and verify the baseline' {
        $grants = @(Get-RoleGrants (Get-CompiledCore).Arm |
            Where-Object Principal -Match "parameters\('provisionerObjectId'\)")
        foreach ($expected in @(
            @{ Role = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'; Scope = 'Microsoft.Storage/storageAccounts' }
            @{ Role = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = '1407120a-92aa-4202-b7e9-c0e197c71c8f'; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = '53ca6127-db72-4b80-b1b0-d745d6d5456d'; Scope = 'Microsoft.CognitiveServices/accounts' }
        )) {
            @($grants | Where-Object { $_.Role -match $expected.Role -and $_.Scope -match $expected.Scope }).Count |
                Should -Be 1
        }

        & $script:Hook @script:Inputs | Out-Null
        Should -Invoke Invoke-MhhDeploymentWithRegionFallback -Times 1 -Exactly -ParameterFilter {
            $TemplateParameterObject.provisionerObjectId -eq '00000000-0000-0000-0000-000000000003'
        }
    }

    It 'binds workload managed identities to scoped Search, Foundry and Storage roles' {
        $arm = (Get-CompiledCore).Arm
        $grants = @(Get-RoleGrants $arm | Where-Object PrincipalType -eq 'ServicePrincipal')
        $expected = @(
            # Foundry account and project identities call the Search index from agent tools.
            @{ Role = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'; Principal = "accounts', variables\('accountName'\)\), '[^']+', 'full'\)\.identity"; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'; Principal = "accounts', variables\('accountName'\)\), '[^']+', 'full'\)\.identity"; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = '7ca78c08-252a-4471-8644-bb5ff32d4ba0'; Principal = 'accounts/projects'; Scope = 'Microsoft.Search/searchServices' }
            @{ Role = '8ebe5a00-799e-43f5-93ac-243d3dce84a7'; Principal = 'accounts/projects'; Scope = 'Microsoft.Search/searchServices' }
            # Search reads the baseline container; the full-text baseline needs no Foundry access.
            @{ Role = '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'; Principal = 'Microsoft.Search/searchServices'; Scope = 'Microsoft.Storage/storageAccounts' }
            @{ Role = '3913510d-42f4-4e42-8a64-420c390055eb'; Principal = 'accounts/projects'; Scope = 'Microsoft.Insights/components' }
            @{ Role = '43d0d8ad-25c7-4714-9337-8ba259a9fe05'; Principal = 'accounts/projects'; Scope = 'Microsoft.Insights/components' }
            # File Search creates backing blobs through the project identity.
            @{ Role = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'; Principal = 'accounts/projects'; Scope = 'Microsoft.Storage/storageAccounts' }
            # Every lab project calls the shared account model deployments.
            @{ Role = '53ca6127-db72-4b80-b1b0-d745d6d5456d'; Principal = 'accounts/projects'; Scope = 'Microsoft.CognitiveServices/accounts' }
        )
        foreach ($binding in $expected) {
            @($grants | Where-Object { $_.Role -match $binding.Role -and $_.Principal -match $binding.Principal -and
                $_.Scope -match $binding.Scope }).Count | Should -Be 1 -Because "$($binding.Principal) needs $($binding.Role)"
        }
        $storageConnection = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' -and
            $_.properties.category -eq 'AzureStorageAccount'
        })
        $storageConnection.Count | Should -Be 1
        $storageConnection[0].name | Should -Match 'bootcamp-evals-storage'
        $storageConnection[0].properties.authType | Should -Be 'AAD' -Because 'Foundry datasets support only AAD or AccountKey storage connections'
        $storageConnection[0].properties.Keys | Should -Not -Contain 'credentials'
        $grants.Count | Should -Be $expected.Count
        @(Get-RoleGrants $arm | Where-Object Role -Match '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd').Count | Should -Be 0
        $search = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' |
            Where-Object { $_.properties.category -eq 'CognitiveSearch' })
        $search.Count | Should -Be 1
        $search[0].properties.authType | Should -Be 'ProjectManagedIdentity'
        $search[0].properties.Keys | Should -Not -Contain 'credentials'
    }

    It 'deploys the declared GA chat and embedding models from lab-config.json' {
        $config = Get-Content (Join-Path $PSScriptRoot '..\..\labautomation\lab-config.json') -Raw | ConvertFrom-Json
        $expected = @{
            chat = @{ Name = 'bootcamp-chat'; Model = 'gpt-5.4-mini'; Version = '2026-03-17' }
            embedding = @{ Name = 'bootcamp-embedding'; Model = 'text-embedding-3-small'; Version = '1' }
            judge = @{ Name = 'bootcamp-judge'; Model = 'gpt-5.4-nano'; Version = '2026-03-17' }
            lab5CopilotChat = @{ Name = 'bootcamp-chat-test'; Model = 'gpt-6.1-terra'; Version = '2026-10-26' }
        }
        $config.modelDeployments.PSObject.Properties.Name | Sort-Object | Should -Be ($expected.Keys | Sort-Object)
        foreach ($key in $expected.Keys) {
            $config.modelDeployments.$key.name | Should -Be $expected[$key].Name
            $config.modelDeployments.$key.model | Should -Be $expected[$key].Model
            $config.modelDeployments.$key.version | Should -Be $expected[$key].Version
        }
        $arm = (Get-CompiledCore -IncludeLab5).Arm
        $arm.variables.models | Should -Match 'modelDeployments'
        $models = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/deployments')
        $models.Count | Should -Be 4
        foreach ($key in $expected.Keys) {
            $model = @($models | Where-Object { $_.name -match "models'\)\.$key\.name" })
            $model.Count | Should -Be 1 -Because $key
            $model[0].properties.model.name | Should -Be "[variables('models').$key.model]"
            $model[0].properties.model.version | Should -Be "[variables('models').$key.version]"
            $model[0].sku.name | Should -Be "[variables('models').$key.sku]"
            $model[0].sku.capacity | Should -Be "[variables('models').$key.capacity]"
            $model[0].properties.model.format | Should -Be 'OpenAI'
            $model[0].properties.versionUpgradeOption | Should -Be 'NoAutoUpgrade'
        }
        ($models | Where-Object { $_.name -match 'lab5CopilotChat' }).condition | Should -Be "[parameters('enableLab5')]"
        $arm.outputs.ChatDeploymentName.value | Should -Be "[variables('models').chat.name]"
        $arm.outputs.EmbeddingDeploymentName.value | Should -Be "[variables('models').embedding.name]"
        $arm.outputs.JudgeDeploymentName.value | Should -Be "[variables('models').judge.name]"
        $arm.outputs.Lab5CopilotChatDeploymentName.value | Should -Be "[if(parameters('enableLab5'), variables('models').lab5CopilotChat.name, '')]"
    }
    It 'assigns tested model governance after all models with lab5=<IncludeLab5>' -ForEach @(
        @{ IncludeLab5 = $false }
        @{ IncludeLab5 = $true }
    ) {
        $arm = (Get-CompiledCore -IncludeLab5:$IncludeLab5).Arm
        $policies = @($arm.resources | Where-Object type -eq 'Microsoft.Authorization/policyAssignments')
        $policies.Count | Should -Be 2
        $eligibility = $policies | Where-Object name -eq 'foundry-model-eligibility'
        $eligibility.properties.policyDefinitionId | Should -Match '8791d062-ba96-4c34-b604-8538f7e30ca0'
        $eligibility.properties.parameters.effect.value | Should -Be 'Deny'
        $eligibility.properties.parameters.denyPreviewModels.value | Should -BeTrue
        $eligibility.properties.parameters.onlyAllowDirectFromAzure.value | Should -BeTrue
        $approved = $policies | Where-Object name -eq 'foundry-approved-models'
        $approved.properties.policyDefinitionId | Should -Match 'aafe3651-cb78-4f68-9f81-e7e41509110f'
        $approved.properties.parameters.effect.value | Should -Be 'Audit'
        $approved.properties.parameters.allowedPublishers.value | Should -Be @('OpenAI', 'Mistral AI')
        $approved.properties.parameters.allowedAssetIds.value.Count | Should -Be 0
        foreach ($policy in $policies) {
            $policy.ContainsKey('scope') | Should -BeFalse -Because 'top-level assignments must use the deployment resource group'
            $policy.properties.enforcementMode | Should -Be 'Default'
            $policy['dependsOn'] | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/deployments', variables('accountName'), variables('models').judge.name)]"
            $policy['dependsOn'] | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/deployments', variables('accountName'), variables('models').lab5CopilotChat.name)]"
            foreach ($account in @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts')) {
                $account['dependsOn'] | Should -Not -Contain "[resourceId('Microsoft.Authorization/policyAssignments', '$($policy.name)')]"
            }
        }
    }

    It 'serializes Foundry project and model updates on the shared account' {
        $arm = (Get-CompiledCore -IncludeLab5).Arm
        $models = @($arm.resources | Where-Object type -eq 'Microsoft.CognitiveServices/accounts/deployments')
        function Get-Model($Key) { $models | Where-Object { $_.name -match "models'\)\.$Key\.name" } }
        (Get-Model chat).dependsOn | Should -Contain 'projects'
        (Get-Model embedding).dependsOn | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/deployments', variables('accountName'), variables('models').chat.name)]"
        (Get-Model judge).dependsOn | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/deployments', variables('accountName'), variables('models').embedding.name)]"
        (Get-Model lab5CopilotChat).dependsOn | Should -Contain "[resourceId('Microsoft.CognitiveServices/accounts/deployments', variables('accountName'), variables('models').judge.name)]"
    }
    It 'hosts one scale-to-zero HTTPS MCP service and exposes it only in the primary Foundry Tools' {
        $arm = (Get-CompiledCore).Arm
        $apps = @($arm.resources | Where-Object type -eq 'Microsoft.App/containerApps')
        $apps.Count | Should -Be 1
        $app = $apps[0]
        $app.properties.configuration.ingress.external | Should -BeTrue
        $app.properties.configuration.ingress.allowInsecure | Should -BeFalse
        $app.properties.configuration.ingress.targetPort | Should -Be 8000
        $app.properties.template.scale.minReplicas | Should -Be 0
        $app.properties.template.scale.maxReplicas | Should -Be 1
        $container = $app.properties.template.containers[0]
        $container.resources.cpu | Should -Be "[json('0.25')]"
        $container.resources.memory | Should -Be '0.5Gi'
        @($container.probes | Where-Object { $_.httpGet.path -eq '/healthz' }).Count | Should -Be 3
        $container.args[0] | Should -Match 'set -e'
        ($arm.variables.Values -join "`n") | Should -Match 'mcp==1\.26\.0'
        $connection = @($arm.resources | Where-Object {
            $_.type -eq 'Microsoft.CognitiveServices/accounts/projects/connections' -and
            $_.properties.category -eq 'RemoteTool'
        })
        $connection.Count | Should -Be 1
        $connection[0].name | Should -Match "variables\('accountName'\)"
        $connection[0].properties.authType | Should -Be 'None'
        $connection[0].properties.metadata.type | Should -Be 'generic_mcp'
        $connection[0].properties.target | Should -Match 'https://\{0\}/mcp'
        $connection[0].properties.target | Should -Match '\.configuration\.ingress\.fqdn'
        $connection[0].properties.Keys | Should -Not -Contain 'credentials'
        $arm.outputs.McpConnectionName.value | Should -Be 'bootcamp-date-time'
        $arm.outputs.McpServerUrl.value | Should -Match 'accounts/projects/connections.*bootcamp-date-time.*\.target'
        $environment = @($arm.resources | Where-Object type -eq 'Microsoft.App/managedEnvironments')
        $environment.Count | Should -Be 1
        $environment[0].properties.appLogsConfiguration.destination | Should -Be 'azure-monitor'
    }
}
