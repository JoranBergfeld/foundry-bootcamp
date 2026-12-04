BeforeAll {
    $script:Automation = Join-Path $PSScriptRoot '..\..\labautomation'
    $script:Platform = Join-Path $script:Automation 'ai-platform'
    $script:ProjectId = '/subscriptions/participant-sub/resourceGroups/lab-rg/providers/Microsoft.CognitiveServices/accounts/foundry-x/projects/lab6'

    function Get-AzContext {}
    function Invoke-AzRestMethod { param($Method, $Path, $Payload) }
    function New-AzResourceGroupDeployment {
        param($Name, $ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode, [switch]$AsJob)
    }
    function Get-AzResourceGroupDeployment { param($ResourceGroupName, $Name) }
    function Test-AzResourceGroupDeployment { param($ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode) }
    function Get-AzRoleAssignment { param($Scope) }
    function Update-AzTag { param($ResourceId, $Tag, $Operation) }
    function Update-MhhToken {}
    function Get-MhhStableHash { param($Value, $Length) }

    # Function definitions from deploy-ai-platform.ps1, whose top level needs a live Azure context.
    function Get-DeployFunctionText([string[]]$Name) {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Platform 'deploy-ai-platform.ps1'), [ref]$null, [ref]$null)
        @($Name | ForEach-Object {
            $n = $_
            $ast.Find({ param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $n }, $true).Extent.Text
        }) -join "`n"
    }

    function Build-Template([string]$Name) {
        $out = Join-Path $TestDrive "$Name-$([guid]::NewGuid()).json"
        & az bicep build --file (Join-Path $script:Platform "$Name.bicep") --outfile $out --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw "Bicep compilation of $Name failed" }
        Get-Content $out -Raw | ConvertFrom-Json -AsHashtable
    }
    function Get-TemplateResources($Arm) {
        if ($Arm.resources -is [Collections.IDictionary]) { @($Arm.resources.Values) } else { @($Arm.resources) }
    }
    # Role definition IDs of the template's role assignments, with variable references expanded to their GUIDs.
    function Get-GrantedRoles($Arm, [scriptblock]$Where = { $true }) {
        $variables = $Arm.variables
        @(Get-TemplateResources $Arm | Where-Object { $_.type -eq 'Microsoft.Authorization/roleAssignments' } | Where-Object $Where |
            ForEach-Object {
                $role = "$($_.properties.roleDefinitionId)"
                $role = [regex]::Replace($role, "variables\('roles'\)\.(\w+)", { param($m) "'$($variables.roles[$m.Groups[1].Value])'" })
                [regex]::Replace($role, "variables\('(\w+)'\)", { param($m) "$($variables[$m.Groups[1].Value])" })
            }) -join "`n"
    }
    function Use-MhhEvent {
        function global:Get-MhhGroupName { [pscustomobject]@{ GroupName = 'winter-bootcamp' } }
    }
    function Clear-MhhEvent {
        while (Test-Path Function:\Get-MhhGroupName) { Remove-Item -LiteralPath Function:\Get-MhhGroupName }
    }
    function New-ArmResponse([int]$Status, $Body) {
        [pscustomobject]@{ StatusCode = $Status; Content = ($Body | ConvertTo-Json -Depth 10) }
    }
}

AfterAll { Clear-MhhEvent }

Describe 'AI platform templates' {
    It 'compiles <_>' -ForEach @(
        'ai-platform', 'ai-platform-access', 'ai-platform-connections', 'ai-platform-participant-access',
        'ai-platform-telemetry', 'ai-platform-viewer-role', 'ai-platform-viewers'
    ) {
        { Build-Template $_ } | Should -Not -Throw
    }

    It 'batches viewer role assignments below the 800-resources-per-template limit' {
        $arm = Build-Template 'ai-platform'
        Get-GrantedRoles $arm { "$($_.properties.principalId)" -match "parameters\('viewers'\)" } | Should -BeNullOrEmpty
        $batchSize = [int]$arm.variables.viewerBatchSize
        $perViewer = @(Get-TemplateResources (Build-Template 'ai-platform-viewers') |
            Where-Object { $_.type -eq 'Microsoft.Authorization/roleAssignments' }).Count
        $batchSize * $perViewer | Should -BeLessOrEqual 800
        (Get-TemplateResources $arm | Where-Object { $_.type -eq 'Microsoft.Resources/deployments' -and "$($_.name)" -match 'ai-platform-viewers' }).copy.count |
            Should -Match 'viewerBatchSize'
    }

    It 'gives participants read-only views and never an inference or write role' {
        $arm = Build-Template 'ai-platform-viewers'
        $roles = Get-GrantedRoles $arm { "$($_.properties.principalId)" -match "parameters\('viewers'\)" }
        $roles | Should -Match 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
        $roles | Should -Match 'e71899cc-9858-44a9-a0e3-7b95f671540f'
        $roles | Should -Match 'foundryViewerRoleId'
        $roles | Should -Match '73c42c96-874c-492b-b04d-ab87d138a893'
        foreach ($forbidden in @('53ca6127-db72-4b80-b1b0-d745d6d5456d', 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea',
                'b24988ac-6180-42a0-ab88-20f7382dd24c', '8e3af657-a8ff-443c-a75c-2fe8c4bcb635')) {
            $roles | Should -Not -Match $forbidden
        }
    }

    It 'grants participants Reader once, on the platform resource group, not per resource' {
        $arm = Build-Template 'ai-platform-viewers'
        $arm.variables.roles.reader | Should -Be 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
        $readers = @(Get-TemplateResources $arm | Where-Object {
                $_.type -eq 'Microsoft.Authorization/roleAssignments' -and "$($_.properties.roleDefinitionId)" -match "variables\('roles'\)\.reader" })
        $readers.Count | Should -Be 1
        $readers[0].ContainsKey('scope') | Should -BeFalse
    }

    It 'keeps the viewer role free of inference, write and secret actions' {
        $arm = Build-Template 'ai-platform-viewer-role'
        $permissions = (Get-TemplateResources $arm | Where-Object type -eq 'Microsoft.Authorization/roleDefinitions').properties.permissions[0]
        @($permissions.actions + $permissions.dataActions) | ForEach-Object { $_ | Should -Match '/read$' }
        $permissions.dataActions | Should -Not -Contain 'Microsoft.CognitiveServices/*'
    }

    It 'grants participant projects call rights on the gateway only' {
        $roles = Get-GrantedRoles (Build-Template 'ai-platform-access')
        $roles | Should -Match 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea'
        $roles | Should -Match 'dce03f8d-857f-4e40-a90d-67770fa6ecd2'
        $roles | Should -Not -Match '53ca6127-db72-4b80-b1b0-d745d6d5456d'
    }

    It 'uses connection names that cannot collide with the bootcamp and lab5 connections' {
        $catalog = Get-Content (Join-Path $script:Platform 'ai-platform-catalog.json') -Raw | ConvertFrom-Json
        $catalog.connections.models | Should -BeLike 'ai-platform-*'
        $catalog.connections.toolPrefix | Should -Be 'ai-platform-'
        foreach ($alias in $catalog.aliases) { $alias.backend | Should -BeIn $catalog.models.deployment }
    }

    It 'exposes upstream tools and governs them by their namespaced names' {
        $catalog = Get-Content (Join-Path $script:Platform 'ai-platform-catalog.json') -Raw | ConvertFrom-Json
        $servers = Get-TemplateResources (Build-Template 'ai-platform') | Where-Object type -eq 'Microsoft.ApiManagement/aigateways/workspaces/toolServers'
        "$($servers.properties.endpoints | ConvertTo-Json -Depth 5)" | Should -Match '"tools":'
        foreach ($server in $catalog.toolServers) {
            @($server.upstreamTools).Count | Should -BeGreaterThan 0
            foreach ($tool in $server.allowList) { $tool | Should -BeLike "$($server.namespace)_*" }
        }
    }
}

Describe 'AI platform names' {
    It 'fits the gateway name limit and is stable per subscription and event' {
        Mock Get-MhhStableHash { 'abcdef0123456789abcdef01'.Substring(0, $Length) }
        . (Join-Path $script:Platform 'ai-platform-names.ps1')
        $names = Get-AiPlatformNames -SubscriptionId 'SUB' -EventName 'winter-bootcamp'
        $names.GatewayName | Should -Be 'aigw-platform-abcdef01'
        $names.GatewayName.Length | Should -BeLessOrEqual 24
        $names.ResourceGroupName | Should -Be 'rg-ai-platform'
        Should -Invoke Get-MhhStableHash -ParameterFilter { $Length -eq 12 -and $Value[0] -ceq 'sub' }
    }
}

Describe 'Global event hook' {
    BeforeEach {
        $script:Stage = Join-Path $TestDrive ([guid]::NewGuid())
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Stage 'ai-platform')
        Copy-Item (Join-Path $script:Automation 'global-event-deploy.ps1') $script:Stage
        $env:BOOTCAMP_SKIP_AI_PLATFORM = $null
    }
    AfterEach { $env:BOOTCAMP_SKIP_AI_PLATFORM = $null }

    It 'never fails the event when the platform cannot be deployed' {
        Set-Content (Join-Path $script:Stage 'ai-platform\deploy-ai-platform.ps1') "param(`$SubscriptionId, `$Regions, `$ViewerObjectIds) throw 'no quota'"
        $out = @(& (Join-Path $script:Stage 'global-event-deploy.ps1') -SubscriptionId 'sub' -PreferredLocation 'swedencentral' `
            -AllowedEntraUserIds @('11111111-1111-1111-1111-111111111111') 3>$null)
        $out.Count | Should -Be 1
        $out[0].HackboxCredential.name | Should -Be 'AiPlatformStatus'
        $out[0].HackboxCredential.value | Should -Be 'Unavailable'
        $out[0].HackboxCredential.note | Should -Match 'no quota'
    }

    It 'publishes the platform values when ready' {
        Set-Content (Join-Path $script:Stage 'ai-platform\deploy-ai-platform.ps1') @'
param($SubscriptionId, $Regions, $ViewerObjectIds)
if ($Regions -join ',' -ne 'swedencentral,eastus2') { throw "regions: $($Regions -join ',')" }
[ordered]@{ AiPlatformGatewayUrl = 'https://gw.example'; AiPlatformModelsConnection = 'ai-platform-models' }
'@
        $out = @(& (Join-Path $script:Stage 'global-event-deploy.ps1') -SubscriptionId 'sub' -PreferredLocation 'SwedenCentral, eastus2' `
            -AllowedEntraUserIds @('11111111-1111-1111-1111-111111111111'))
        $values = @{}
        foreach ($item in $out) { $values[$item.HackboxCredential.name] = $item.HackboxCredential.value }
        $values.AiPlatformStatus | Should -Be 'Ready'
        $values.AiPlatformGatewayUrl | Should -Be 'https://gw.example'
    }

    It 'can be switched off' {
        $env:BOOTCAMP_SKIP_AI_PLATFORM = 'true'
        $out = @(& (Join-Path $script:Stage 'global-event-deploy.ps1') -SubscriptionId 'sub' -PreferredLocation 'swedencentral')
        $out.Count | Should -Be 1
        $out[0].HackboxCredential.value | Should -Be 'Disabled'
    }

    It 'keeps MicroHack''s exact global hook parameter contract' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Automation 'global-event-deploy.ps1'), [ref]$null, [ref]$null)
        ($ast.ParamBlock.Extent.Text -replace '\s+', ' ') | Should -Be ('param( [Parameter(Mandatory=$true)] [string]$SubscriptionId, ' +
            '[Parameter(Mandatory=$true)] [string[]]$PreferredLocation = @(), [Parameter(Mandatory=$false)] [string[]]$AllowedEntraUserIds = @() )')
    }
}

Describe 'Platform deployment' {
    BeforeEach {
        $SubscriptionId = 'platform-sub'
        $scope = '/subscriptions/platform-sub/resourceGroups/rg-ai-platform'
        $viewerIds = @('participant-1')
        $names = @{ ResourceGroupName = 'rg-ai-platform' }
        . (Join-Path $script:Platform 'ai-platform-names.ps1')
        . ([scriptblock]::Create((Get-DeployFunctionText 'Test-AiPlatformSameDeployment', 'Assert-AiPlatformParticipantsCannotWrite',
            'Invoke-AiPlatformDeployment', 'Write-AiPlatformProgress', 'Get-AiPlatformDeploymentFailure')))
        Mock Start-Sleep {}
        Mock Update-MhhToken {}
    }

    It 'does not accept an earlier run''s success when the new submission is rejected' {
        Mock Test-AzResourceGroupDeployment {}
        Mock Get-AzResourceGroupDeployment {
            [pscustomobject]@{ ProvisioningState = 'Succeeded'; CorrelationId = 'earlier-run'; Timestamp = [datetime]'2026-11-30'; Outputs = @{} }
        }
        Mock New-AzResourceGroupDeployment {
            [pscustomobject]@{ State = 'Failed'; ChildJobs = @(); Error = @([pscustomobject]@{ Exception = [Exception]::new('QuotaExceeded') }) }
        }
        { Invoke-AiPlatformDeployment -Name 'ai-platform' -TemplateFile 'x.bicep' -Parameters @{} -TimeoutMinutes 5 } |
            Should -Throw '*was not accepted*QuotaExceeded*'
    }

    It 'refuses a subscription where participants inherit write access and marks its platform rejected' {
        Mock Get-AzRoleAssignment {
            [pscustomobject]@{ ObjectId = 'participant-1'; Scope = '/subscriptions/platform-sub'
                RoleDefinitionId = '/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635' }
        }
        Mock Update-AzTag {}
        { Assert-AiPlatformParticipantsCannotWrite ([pscustomobject]@{ ResourceId = 'platform-group' }) } | Should -Throw '*participant-1*'
        Should -Invoke Update-AzTag -Times 1 -Exactly -ParameterFilter {
            $ResourceId -eq 'platform-group' -and $Tag['ai-platform-state'] -eq 'rejected'
        }
    }

    It 'accepts participants who own only their own resource group' {
        Mock Get-AzRoleAssignment {
            [pscustomobject]@{ ObjectId = 'participant-1'; Scope = '/subscriptions/platform-sub/resourceGroups/lab-rg'
                RoleDefinitionId = '/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635' }
            [pscustomobject]@{ ObjectId = 'participant-1'; Scope = '/subscriptions/platform-sub'
                RoleDefinitionId = '/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7' }
        }
        { Assert-AiPlatformParticipantsCannotWrite } | Should -Not -Throw
    }
}

Describe 'Participant hook' {
    BeforeEach {
        $script:Connect = Join-Path $script:Platform 'connect-ai-platform.ps1'
        $env:BOOTCAMP_SKIP_AI_PLATFORM = $null
        Mock Invoke-AzRestMethod { throw 'unexpected call' }
        Mock New-AzResourceGroupDeployment { throw 'unexpected deployment' }
        Mock Start-Sleep {}
    }
    AfterEach { Clear-MhhEvent; $env:BOOTCAMP_SKIP_AI_PLATFORM = $null }

    It 'does nothing outside the MicroHack platform' {
        Clear-MhhEvent
        & $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId
        Should -Invoke Invoke-AzRestMethod -Times 0 -Exactly
    }

    It 'does nothing when switched off' {
        Use-MhhEvent
        $env:BOOTCAMP_SKIP_AI_PLATFORM = 'true'
        & $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId
        Should -Invoke Invoke-AzRestMethod -Times 0 -Exactly
    }

    It 'warns when the event has no visible platform' {
        Use-MhhEvent
        Mock Invoke-AzRestMethod { New-ArmResponse 200 @{ data = @() } } -ParameterFilter { $Method -eq 'POST' }
        $warnings = @(& $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>&1 |
            Where-Object { $_ -is [Management.Automation.WarningRecord] })
        ($warnings -join ' ') | Should -Match 'not connected'
        Should -Invoke New-AzResourceGroupDeployment -Times 0 -Exactly
    }

    Context 'with a platform' {
        BeforeEach {
            Use-MhhEvent
            # Shared with the mock bodies, which run outside this script scope. Successive reads of the platform
            # deployment take the next of DeploymentStates; the last one repeats.
            $global:AiPlatformFake = @{
                State = 'ready'
                DeploymentStates = [Collections.Generic.Queue[string]]::new([string[]]@('Succeeded'))
                SearchCalls = 0
            }
            Mock Invoke-AzRestMethod { New-ArmResponse 200 @{ data = @(@{ subscriptionId = 'platform-sub' }) } } -ParameterFilter { $Method -eq 'POST' }
            Mock Invoke-AzRestMethod { New-ArmResponse 200 @{ tags = @{ 'ai-platform-state' = $global:AiPlatformFake.State } } } -ParameterFilter {
                $Path -like '/subscriptions/platform-sub/resourceGroups/rg-ai-platform?*'
            }
            Mock Invoke-AzRestMethod {
                $states = $global:AiPlatformFake.DeploymentStates
                $state = if ($states.Count -gt 1) { $states.Dequeue() } else { $states.Peek() }
                $properties = @{ provisioningState = $state }
                if ($state -eq 'Succeeded') {
                    $properties.outputs = @{
                        gatewayName = @{ value = 'aigw-platform-abcdef01' }
                        gatewayId = @{ value = '/subscriptions/platform-sub/resourceGroups/rg-ai-platform/providers/Microsoft.ApiManagement/aigateways/aigw-platform-abcdef01' }
                        gatewayUrl = @{ value = 'https://gw.example' }
                        gatewayLocation = @{ value = 'swedencentral' }
                    }
                }
                New-ArmResponse 200 @{ properties = $properties }
            } -ParameterFilter { $Path -like '*/deployments/ai-platform?*' }
            Mock Invoke-AzRestMethod { New-ArmResponse 200 @{ identity = @{ principalId = 'project-mi' } } } -ParameterFilter {
                $Method -eq 'GET' -and $Path -like '*/accounts/foundry-x/projects/lab6?api-version=*'
            }
            Mock New-AzResourceGroupDeployment { [pscustomobject]@{ ProvisioningState = 'Succeeded' } } -ParameterFilter {
                $Name -in @('ai-platform-connections', 'ai-platform-access')
            }
        }

        AfterAll { Remove-Variable -Name AiPlatformFake -Scope Global -ErrorAction SilentlyContinue }

        It 'connects the lab6 project in its own resource group and grants its identity gateway access' {
            & $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>$null
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
                $Name -eq 'ai-platform-connections' -and $ResourceGroupName -eq 'lab-rg' -and
                $TemplateParameterObject.accountName -eq 'foundry-x' -and $TemplateParameterObject.projectName -eq 'lab6' -and
                $TemplateParameterObject.gatewayUrl -eq 'https://gw.example'
            }
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter {
                $Name -eq 'ai-platform-access' -and $TemplateParameterObject.platformSubscriptionId -eq 'platform-sub' -and
                $TemplateParameterObject.principalId -eq 'project-mi'
            }
        }

        It 'reports a refused cross-subscription grant as evidence, not as a failure' {
            Mock New-AzResourceGroupDeployment { throw 'AuthorizationFailed' } -ParameterFilter { $Name -eq 'ai-platform-access' }
            $warnings = @(& $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>&1 |
                Where-Object { $_ -is [Management.Automation.WarningRecord] })
            ($warnings -join ' ') | Should -Match 'AI platform evidence:.*AuthorizationFailed'
        }

        It 'retries a throttled request with a refreshed credential' {
            Mock Update-MhhToken {}
            Mock Invoke-AzRestMethod {
                $global:AiPlatformFake.SearchCalls++
                if ($global:AiPlatformFake.SearchCalls -eq 1) { New-ArmResponse 429 @{ error = @{ code = 'RateLimiting' } } }
                else { New-ArmResponse 200 @{ data = @(@{ subscriptionId = 'platform-sub' }) } }
            } -ParameterFilter { $Method -eq 'POST' }
            & $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>$null
            Should -Invoke Invoke-AzRestMethod -Times 2 -Exactly -ParameterFilter { $Method -eq 'POST' }
            Should -Invoke Update-MhhToken -Times 2
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter { $Name -eq 'ai-platform-connections' }
        }

        It 'connects to a platform still marked deploying by a rerun that did not finish' {
            $global:AiPlatformFake.State = 'deploying'
            & $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>$null
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter { $Name -eq 'ai-platform-connections' }
            Should -Invoke Start-Sleep -Times 0 -Exactly
        }

        It 'never connects to a platform the event hook rejected, even after an earlier deployment succeeded' {
            $global:AiPlatformFake.State = 'rejected'
            $warnings = @(& $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>&1 |
                Where-Object { $_ -is [Management.Automation.WarningRecord] })
            ($warnings -join ' ') | Should -Match "not connected to project 'lab6'.*can write to its subscription"
            Should -Invoke New-AzResourceGroupDeployment -Times 0 -Exactly
        }

        It 'waits while the platform deploys, then connects' {
            $global:AiPlatformFake.State = 'deploying'
            $global:AiPlatformFake.DeploymentStates = [Collections.Generic.Queue[string]]::new([string[]]@('Running', 'Running', 'Succeeded'))
            & $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>$null
            Should -Invoke Start-Sleep -Times 2 -Exactly -ParameterFilter { $Seconds -eq 30 }
            Should -Invoke New-AzResourceGroupDeployment -Times 1 -Exactly -ParameterFilter { $Name -eq 'ai-platform-connections' }
        }

        It 'warns instead of connecting to a platform without a successful deployment' {
            $global:AiPlatformFake.State = 'deploying'
            $global:AiPlatformFake.DeploymentStates = [Collections.Generic.Queue[string]]::new([string[]]@('Failed'))
            $warnings = @(& $script:Connect -SubscriptionId 'participant-sub' -ResourceGroupName 'lab-rg' -ProjectResourceId $script:ProjectId 3>&1 |
                Where-Object { $_ -is [Management.Automation.WarningRecord] })
            ($warnings -join ' ') | Should -Match "not connected to project 'lab6'.*'Failed'"
            Should -Invoke New-AzResourceGroupDeployment -Times 0 -Exactly
        }
    }
}
