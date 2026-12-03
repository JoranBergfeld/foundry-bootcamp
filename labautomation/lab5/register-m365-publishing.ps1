<#
.SYNOPSIS
Registers Microsoft.BotService before manually publishing a Foundry agent to M365.
.DESCRIPTION
Requires Az.Accounts, Az.Resources and an existing Azure PowerShell sign-in.
Select the target subscription with Set-AzContext first. Provider registration
requires subscription-level /register/action permission (for example Contributor).
The resource group must exist. No resource group, Azure Bot or agent is created.
Foundry handles bot registration when you publish from its portal.
.EXAMPLE
.\labautomation\lab5\register-m365-publishing.ps1 -ResourceGroupName 'foundry-lab016'
.LINK
https://learn.microsoft.com/azure/foundry/agents/how-to/publish-copilot
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ResourceGroupName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$context = Get-AzContext
if (-not $context -or -not $context.Subscription.Id) {
    throw 'Sign in with Connect-AzAccount and select the target subscription with Set-AzContext first.'
}
try {
    $null = Get-AzResourceGroup -Name $ResourceGroupName -DefaultProfile $context -ErrorAction Stop
} catch {
    throw "Resource group '$ResourceGroupName' was not found or is inaccessible in subscription '$($context.Subscription.Id)'. No resource group was created. $($_.Exception.Message)"
}

$namespace = 'Microsoft.BotService'
Write-Host "Using existing resource group '$ResourceGroupName' in subscription '$($context.Subscription.Id)'."
$provider = Get-AzResourceProvider -ProviderNamespace $namespace -DefaultProfile $context -ErrorAction Stop
if ($provider.RegistrationState -notin @('Registered', 'Registering')) {
    Write-Host "Registering $namespace for this subscription; this can take several minutes."
    $provider = Register-AzResourceProvider -ProviderNamespace $namespace -DefaultProfile $context -ErrorAction Stop
}

for ($attempt = 0; $provider.RegistrationState -ne 'Registered' -and $attempt -lt 120; $attempt++) {
    Start-Sleep -Seconds 5
    $provider = Get-AzResourceProvider -ProviderNamespace $namespace -DefaultProfile $context -ErrorAction Stop
}
if ($provider.RegistrationState -ne 'Registered') {
    throw "$namespace registration is still pending after 10 minutes. Registration continues in Azure; run this script again before publishing."
}

Write-Host "$namespace is registered. Retry publishing your agent to M365 / Teams in Foundry."
