BeforeAll {
    $script:RegistrationScript = Join-Path $PSScriptRoot '..\..\labautomation\lab5\register-m365-publishing.ps1'
    function Get-AzContext {}
    function Get-AzResourceGroup {
        [CmdletBinding()]
        param($Name, $DefaultProfile)
    }
    function Get-AzResourceProvider {
        [CmdletBinding()]
        param($ProviderNamespace, $DefaultProfile)
    }
    function Register-AzResourceProvider {
        [CmdletBinding()]
        param($ProviderNamespace, $DefaultProfile)
    }
}

Describe 'Manual Lab5 M365 publishing prerequisites' {
    BeforeEach {
        $global:M365RegistrationTestState = @{ Started = $false; Reads = 0 }
        Mock Get-AzContext { @{ Subscription = @{ Id = 'selected-subscription' } } }
        Mock Get-AzResourceGroup { @{ ResourceGroupName = 'existing-lab' } }
        Mock Get-AzResourceProvider { @{ RegistrationState = 'Registered' } }
        Mock Register-AzResourceProvider { @{ RegistrationState = 'Registered' } }
        Mock Start-Sleep {}
        Mock Write-Host {}
    }

    AfterEach { Remove-Variable M365RegistrationTestState -Scope Global }

    It 'rejects a missing sign-in before accessing resources or registering providers' {
        Mock Get-AzContext { $null }
        { & $script:RegistrationScript -ResourceGroupName 'existing-lab' } | Should -Throw '*Connect-AzAccount*'
        Should -Invoke Get-AzResourceGroup -Times 0
        Should -Invoke Register-AzResourceProvider -Times 0
    }

    It 'rejects a missing or inaccessible resource group before subscription changes' {
        Mock Get-AzResourceGroup { throw 'ResourceGroupNotFound' }
        { & $script:RegistrationScript -ResourceGroupName 'missing-lab' } |
            Should -Throw '*No resource group was created*'
        Should -Invoke Get-AzResourceProvider -Times 0
        Should -Invoke Register-AzResourceProvider -Times 0
    }

    It 'reuses a registered provider in the selected subscription' {
        & $script:RegistrationScript -ResourceGroupName 'existing-lab'
        Should -Invoke Get-AzResourceGroup -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'existing-lab' -and $DefaultProfile.Subscription.Id -eq 'selected-subscription'
        }
        Should -Invoke Get-AzResourceProvider -Times 1 -Exactly -ParameterFilter {
            $ProviderNamespace -eq 'Microsoft.BotService' -and
            $DefaultProfile.Subscription.Id -eq 'selected-subscription'
        }
        Should -Invoke Register-AzResourceProvider -Times 0
        Should -Invoke Start-Sleep -Times 0
    }

    It 'registers only BotService and waits for registration to finish' {
        Mock Get-AzResourceProvider {
            if ($global:M365RegistrationTestState.Started) { @{ RegistrationState = 'Registered' } }
            else { @{ RegistrationState = 'NotRegistered' } }
        }
        Mock Register-AzResourceProvider {
            $global:M365RegistrationTestState.Started = $true
            @{ RegistrationState = 'Registering' }
        }
        & $script:RegistrationScript -ResourceGroupName 'existing-lab'
        Should -Invoke Register-AzResourceProvider -Times 1 -Exactly -ParameterFilter {
            $ProviderNamespace -eq 'Microsoft.BotService' -and
            $DefaultProfile.Subscription.Id -eq 'selected-subscription'
        }
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 5 }
        Should -Invoke Get-AzResourceProvider -Times 2 -Exactly
    }

    It 'waits for registration already in progress without submitting it again' {
        Mock Get-AzResourceProvider {
            $global:M365RegistrationTestState.Reads++
            @{ RegistrationState = $(if ($global:M365RegistrationTestState.Reads -eq 1) { 'Registering' } else { 'Registered' }) }
        }
        & $script:RegistrationScript -ResourceGroupName 'existing-lab'
        Should -Invoke Register-AzResourceProvider -Times 0
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'surfaces registration permission failures without retrying writes' {
        Mock Get-AzResourceProvider { @{ RegistrationState = 'NotRegistered' } }
        Mock Register-AzResourceProvider { throw 'AuthorizationFailed' }
        { & $script:RegistrationScript -ResourceGroupName 'existing-lab' } | Should -Throw '*AuthorizationFailed*'
        Should -Invoke Register-AzResourceProvider -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }

    It 'bounds the wait for registration and gives a safe rerun instruction' {
        Mock Get-AzResourceProvider { @{ RegistrationState = 'Registering' } }
        { & $script:RegistrationScript -ResourceGroupName 'existing-lab' } |
            Should -Throw '*still pending after 10 minutes*run this script again*'
        Should -Invoke Start-Sleep -Times 120 -Exactly
        Should -Invoke Register-AzResourceProvider -Times 0
    }
}
