BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\labautomation\lab5\Lab5Deployment.psm1') -Force
    function Get-AzContext {}
    function Get-AzResource { param($ResourceGroupName, $ResourceType) }
    function Get-AzRoleAssignment { param($ObjectId, $Scope, $RoleDefinitionId) }
    function New-AzRoleAssignment { param($ObjectId, $Scope, $RoleDefinitionId) }
    function Invoke-TestCostTelemetry([string]$Insights = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.Insights/components/appi',
        [switch]$BestEffort) {
        & (Get-Module Lab5Deployment) {
            param($Insights, $BestEffort)
            Sync-LabCostTelemetry -AccountResourceId '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/primary' `
                -ApplicationInsightsResourceId $Insights -BestEffort:$BestEffort
        } $Insights $BestEffort
    }
}

Describe 'Bootcamp cost usage telemetry' {
    BeforeEach {
        $global:CostTelemetryTestState = @{
            Account = @{
                identity = @{ principalId = 'account-principal' }
                properties = @{ provisioningState = 'Succeeded'; disableLocalAuth = $true; costControlConnections = @{} }
            }
            Connection = $null; Role = $false
        }
        Mock Get-AzResource -ModuleName Lab5Deployment {
            @{ ResourceId = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.Insights/components/appi' }
        }
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {
            if ($Uri -like '*/connections/*') {
                if ($Method -eq 'PUT') {
                    $global:CostTelemetryTestState.Connection = $Definition | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable
                }
                return $global:CostTelemetryTestState.Connection
            }
            if ($Uri -like '*Microsoft.Insights/components/*') {
                return @{ properties = @{ ConnectionString = 'test-telemetry-routing' } }
            }
            if ($Method -eq 'PATCH') {
                $global:CostTelemetryTestState.Account.properties.costControlConnections = $Definition.properties.costControlConnections
            }
            return $global:CostTelemetryTestState.Account
        }
        Mock Get-AzRoleAssignment -ModuleName Lab5Deployment {
            if ($global:CostTelemetryTestState.Role) { @{ ObjectId = 'account-principal' } }
        }
        Mock New-AzRoleAssignment -ModuleName Lab5Deployment { $global:CostTelemetryTestState.Role = $true }
        Mock Start-Sleep -ModuleName Lab5Deployment {}
    }

    AfterEach { Remove-Variable CostTelemetryTestState -Scope Global }

    It 'connects the account cost setting and grants scoped ingestion once, preserving other account properties on reruns' {
        Invoke-TestCostTelemetry
        Invoke-TestCostTelemetry
        $state = $global:CostTelemetryTestState
        $state.Connection.properties.authType | Should -Be 'ProjectManagedIdentity'
        $state.Connection.properties.category | Should -Be 'AppInsights'
        $state.Connection.properties.metadata.ApplicationInsightsConnectionString | Should -Be 'test-telemetry-routing'
        $state.Account.properties.disableLocalAuth | Should -BeTrue
        $state.Account.properties.costControlConnections.appInsightsConnectionId |
            Should -Be '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/primary/connections/bootcamp-cost-telemetry'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PATCH' -and $Definition.properties.Count -eq 1 -and $Uri -like '*api-version=2026-11-15-preview'
        }
        Should -Invoke New-AzRoleAssignment -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $ObjectId -eq 'account-principal' -and
            $Scope -eq '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.Insights/components/appi' -and
            $RoleDefinitionId -eq '3913510d-42f4-4e42-8a64-420c390055eb'
        }
    }

    It 'discovers the single existing Application Insights resource without creating another one' {
        Invoke-TestCostTelemetry -Insights ''
        Should -Invoke Get-AzResource -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $ResourceGroupName -eq 'lab' -and $ResourceType -eq 'Microsoft.Insights/components'
        }
        $global:CostTelemetryTestState.Connection.properties.target |
            Should -Be '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.Insights/components/appi'
    }

    It 'rejects ambiguous telemetry discovery before any writes' {
        Mock Get-AzResource -ModuleName Lab5Deployment { @(@{ ResourceId = 'one' }, @{ ResourceId = 'two' }) }
        { Invoke-TestCostTelemetry -Insights '' } | Should -Throw '*exactly one Application Insights*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0
        Should -Invoke New-AzRoleAssignment -ModuleName Lab5Deployment -Times 0
    }

    It 'refuses a telemetry resource outside the bootcamp group' {
        { Invoke-TestCostTelemetry -Insights '/subscriptions/sub/resourceGroups/other/providers/Microsoft.Insights/components/appi' } |
            Should -Throw '*same bootcamp resource group*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0
    }

    It 'fails if the account update does not retain the telemetry pointer' {
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {} -ParameterFilter { $Method -eq 'PATCH' }
        { Invoke-TestCostTelemetry } | Should -Throw '*did not retain*'
    }

    It 'waits for the asynchronous account update before checking its saved telemetry pointer' {
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {
            $global:CostTelemetryTestState.Pending = $Definition
            $global:CostTelemetryTestState.Polls = 0
            $global:CostTelemetryTestState.Account.properties.provisioningState = 'Accepted'
        } -ParameterFilter { $Method -eq 'PATCH' }
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {
            $state = $global:CostTelemetryTestState
            if ($state['Pending']) {
                $state.Polls++
                if ($state.Polls -eq 2) {
                    $state.Account.properties.costControlConnections = $state.Pending.properties.costControlConnections
                    $state.Account.properties.provisioningState = 'Succeeded'
                }
            }
            $state.Account
        } -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*/accounts/primary?api-version=*' }
        Invoke-TestCostTelemetry
        Should -Invoke Start-Sleep -ModuleName Lab5Deployment -Times 1 -Exactly
    }

    It 'submits best-effort telemetry without polling or reading back connection and account writes' {
        $global:CostTelemetryTestState.Account.properties.provisioningState = 'Accepted'
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {} -ParameterFilter { $Method -eq 'PATCH' }
        Mock Write-Host -ModuleName Lab5Deployment {}
        { Invoke-TestCostTelemetry -BestEffort } | Should -Not -Throw
        Should -Invoke Start-Sleep -ModuleName Lab5Deployment -Times 0
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Uri -like '*/accounts/primary?api-version=*'
        }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Uri -like '*/connections/*'
        }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PATCH' -and $NoRetry
        }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0 -ParameterFilter { -not $NoRetry }
        Should -Invoke Write-Host -ModuleName Lab5Deployment -Times 0
    }
}

Describe 'Best-effort cost request transport' {
    It 'forwards the no-retry option to the HTTP helper' {
        Mock Invoke-ProvisioningRequest -ModuleName Lab5Deployment {
            @{ StatusCode = 200; Content = '{}' }
        }
        Invoke-LabRequest @{} GET 'https://management.azure.com/test' -NoRetry
        Should -Invoke Invoke-ProvisioningRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $NoRetry
        }
    }
}

Describe 'Cost deployment in an existing PowerShell terminal' {
    It 'reloads a cached helper module that predates the cost-control command' {
        $root = Join-Path $TestDrive 'warm-cost-deployment'
        $null = New-Item -ItemType Directory -Path $root
        $module = Join-Path $root 'Lab5Deployment.psm1'
        Copy-Item (Join-Path $PSScriptRoot '..\..\labautomation\lab5\deploy-cost-controls.ps1') $root
        Set-Content -LiteralPath $module "function Get-OldLabHelper {}; Export-ModuleMember -Function Get-OldLabHelper"
        Set-Content -LiteralPath (Join-Path $root 'updated.psm1') @'
function Sync-LabCostControls {
    param($ProjectResourceId, $EndDate, $ApplicationInsightsResourceId)
    $global:WarmCostDeploymentArguments = $PSBoundParameters
}
Export-ModuleMember -Function Sync-LabCostControls
'@
        $runner = Join-Path $root 'run-warm-deployment.ps1'
        Set-Content -LiteralPath $runner @'
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1')
Copy-Item (Join-Path $PSScriptRoot 'updated.psm1') (Join-Path $PSScriptRoot 'Lab5Deployment.psm1') -Force
& (Join-Path $PSScriptRoot 'deploy-cost-controls.ps1') -ProjectResourceId '/existing/project'
if ($global:WarmCostDeploymentArguments.ProjectResourceId -ne '/existing/project' -or
    $global:WarmCostDeploymentArguments.ContainsKey('EndDate') -or
    $global:WarmCostDeploymentArguments.ContainsKey('ApplicationInsightsResourceId')) {
    throw 'The reloaded deployment did not receive the original explicit arguments.'
}
'@
        & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $runner
        $LASTEXITCODE | Should -Be 0
    }
}

Describe 'Bootcamp project cost controls' {
    BeforeEach {
        $script:Primary = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/primary'
        $script:ProjectResourceId = "$script:Primary/projects/$([guid]::NewGuid().ToString('N'))"
        $script:ProjectResourceIds = @($script:ProjectResourceId,
            "$script:Primary/projects/$([guid]::NewGuid().ToString('N'))")
        $global:CostControlTestState = @{}
        Mock Sync-LabCostTelemetry -ModuleName Lab5Deployment {}
        Mock Get-AzContext -ModuleName Lab5Deployment { @{ Subscription = @{ Id = 'sub' } } }
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {
            if ($Method -eq 'PUT') {
                $global:CostControlTestState[$Uri] = $Definition | ConvertTo-Json -Depth 20 |
                    ConvertFrom-Json -AsHashtable
            }
            $global:CostControlTestState[$Uri]
        }
    }

    AfterEach { Remove-Variable CostControlTestState -Scope Global }

    It 'creates one account-level block for arbitrary projects sharing an account' {
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceIds
        $global:CostControlTestState.Count | Should -Be 1
        foreach ($uri in $global:CostControlTestState.Keys) {
            $uri | Should -Match '/accounts/[^/]+/costControls/bootcamp-project-monthly-15usd\?api-version=2026-11-15-preview$'
            $properties = $global:CostControlTestState[$uri].properties
            $properties.category | Should -Be 'Cost'
            $properties.amount | Should -Be 15
            $properties.timeGrain | Should -Be 'Monthly'
            $properties.grouping.Count | Should -Be 1
            $properties.grouping[0].name | Should -Be 'project'
            $properties.grouping[0].type | Should -Be 'AdditionalInfoKey'
            $properties.ContainsKey('filter') | Should -BeFalse
            $properties.timePeriod.endDate | Should -Be '2027-12-03T00:00:00Z'
            $block = $properties.providerProperties.actions.Block_GreaterThanOrEqualTo_100_Percent
            $block.type | Should -Be 'Block'
            $block.operator | Should -Be 'GreaterThanOrEqualTo'
            $block.threshold | Should -Be 100
            $block.thresholdType | Should -Be 'Percentage'
        }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $Headers['If-None-Match'] -eq '*'
        }
    }

    It 'preserves existing dates and makes no writes on an unchanged rerun' {
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId
        $saved = @($global:CostControlTestState.Values)[0]
        $oldStart = [datetime]::UtcNow.Date.AddDays(-10).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $saved.properties.timePeriod.startDate = $oldStart
        $saved.properties.timePeriod.endDate = '2028-01-01T00:00:00.0000000+00:00'
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId
        $saved.properties.timePeriod.startDate | Should -Be $oldStart
        $saved.properties.timePeriod.endDate | Should -Be '2028-01-01T00:00:00Z'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    }

    It 'restores an unfiltered block without resetting the original start date' {
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId
        $saved = @($global:CostControlTestState.Values)[0]
        $oldStart = [datetime]::UtcNow.Date.AddDays(-10).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $saved.properties.timePeriod.startDate = $oldStart
        $saved.properties.amount = 50
        $saved.properties.filter = @{ additionalInfo = @{
            name = 'project'; operator = 'In'; values = @(($script:ProjectResourceId -split '/')[-1])
        } }
        $saved.properties.providerProperties.actions = @{}
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId
        $restored = @($global:CostControlTestState.Values)[0].properties
        $restored.timePeriod.startDate | Should -Be $oldStart
        $restored.amount | Should -Be 15
        $restored.ContainsKey('filter') | Should -BeFalse
        $restored.providerProperties.actions.Block_GreaterThanOrEqualTo_100_Percent.type | Should -Be 'Block'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $Headers.Count -eq 0
        }
    }

    It 'extends the end date only when explicitly requested' {
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId -EndDate '2028-01-01T00:00:00Z'
        @($global:CostControlTestState.Values)[0].properties.timePeriod.endDate | Should -Be '2028-01-01T00:00:00Z'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 2 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    }

    It 'rejects a mixed-subscription target before changing either account' {
        { Sync-LabCostControls -ProjectResourceId @($script:ProjectResourceId,
            '/subscriptions/other/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/foreign/projects/foreign-project') } |
            Should -Throw '*target subscription*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0
    }

    It 'rejects an expired end date before contacting ARM' {
        { Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId -EndDate ([datetimeoffset]::UtcNow.AddDays(-1)) } |
            Should -Throw '*end date must be in the future*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0
    }

    It 'does not silently reset the counter of a different reset period' {
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId
        @($global:CostControlTestState.Values)[0].properties.timeGrain = 'Daily'
        { Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId } |
            Should -Throw '*different budget type or reset period*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    }

    It 'fails when ARM rejects the control' {
        Mock Invoke-LabRequest -ModuleName Lab5Deployment { throw 'ARM rejected the block' } -ParameterFilter { $Method -eq 'PUT' }
        { Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId } | Should -Throw '*ARM rejected the block*'
    }

    It 'fails when readback does not contain the saved block' {
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {}
        { Sync-LabCostControls -ProjectResourceId $script:ProjectResourceId } | Should -Throw '*readback differs*'
    }

    It 'submits best-effort budgets without readback and opts telemetry into the same fast mode' {
        Mock Write-Host -ModuleName Lab5Deployment {}
        Sync-LabCostControls -ProjectResourceId $script:ProjectResourceIds -BestEffort
        $global:CostControlTestState.Count | Should -Be 1
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $AllowMissing -and $NoRetry
        }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $NoRetry
        }
        Should -Invoke Sync-LabCostTelemetry -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter { $BestEffort }
        Should -Invoke Write-Host -ModuleName Lab5Deployment -Times 0
    }

    It 'warns on a rejected best-effort budget but still attempts telemetry and the other account' {
        $otherProjectId = $script:ProjectResourceId -replace '/accounts/primary/', '/accounts/additional/'
        Mock Invoke-LabRequest -ModuleName Lab5Deployment { throw 'Budget rejected' } -ParameterFilter {
            $Method -eq 'PUT' -and $Uri -like '*/accounts/primary/*'
        }
        Mock Write-Warning -ModuleName Lab5Deployment {}
        { Sync-LabCostControls -ProjectResourceId @($script:ProjectResourceId, $otherProjectId) -BestEffort } |
            Should -Not -Throw
        $global:CostControlTestState.Count | Should -Be 1
        Should -Invoke Sync-LabCostTelemetry -ModuleName Lab5Deployment -Times 2 -Exactly
        Should -Invoke Write-Warning -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Message -like '*Budget rejected*'
        }
    }

    It 'does not let best-effort telemetry failures block budgets or the other account' {
        $otherProjectId = $script:ProjectResourceId -replace '/accounts/primary/', '/accounts/additional/'
        Mock Sync-LabCostTelemetry -ModuleName Lab5Deployment { throw 'Telemetry rejected' }
        Mock Write-Warning -ModuleName Lab5Deployment {}
        { Sync-LabCostControls -ProjectResourceId @($script:ProjectResourceId, $otherProjectId) -BestEffort } |
            Should -Not -Throw
        $global:CostControlTestState.Count | Should -Be 2
        Should -Invoke Write-Warning -ModuleName Lab5Deployment -Times 2 -Exactly -ParameterFilter {
            $Message -like '*Telemetry rejected*'
        }
    }
}
