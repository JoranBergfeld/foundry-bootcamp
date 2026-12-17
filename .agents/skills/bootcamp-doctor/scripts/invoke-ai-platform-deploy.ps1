# Runs labautomation/ai-platform/deploy-ai-platform.ps1 outside the MicroHack runtime. It stands in for the three
# MicroHack helpers that script needs and signs Az PowerShell in with the az CLI's token. fix-lab6-ai-platform.ps1
# starts it as a background job; it can also be run on its own.
param(
    [Parameter(Mandatory)] [string]$ManagementGroup,
    [Parameter(Mandatory = $true)] [string]$SubscriptionId,
    [Parameter(Mandatory = $true)] [string]$EventName,
    [Parameter(Mandatory = $true)] [string[]]$Regions,
    [Parameter(Mandatory = $true)] [string[]]$ViewerObjectIds,
    # 8-character suffix of an existing platform, so a rerun updates it instead of creating a second one.
    [string]$NameSuffix
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path

Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1')
$eventScope = Get-DoctorLabScope -ManagementGroup $ManagementGroup -Fix
if ($SubscriptionId -notin $eventScope.Subscriptions) { throw 'Platform outside selected event.' }
$bicepDir = Join-Path $HOME '.azure\bin'
if (-not (Get-Command bicep -ErrorAction SilentlyContinue) -and (Test-Path (Join-Path $bicepDir 'bicep.exe'))) {
    $env:PATH = "$bicepDir;$env:PATH"
}
if (-not (Get-Command bicep -ErrorAction SilentlyContinue)) { throw 'bicep.exe is not on PATH. Run: az bicep install' }

$global:DoctorEvent = $EventName
$global:DoctorSuffix = $NameSuffix
$global:DoctorSubscription = $SubscriptionId
$global:DoctorConnectedAt = [DateTime]::MinValue

function global:Get-MhhGroupName { [pscustomobject]@{ GroupName = $global:DoctorEvent } }

# MicroHack's own helper is not public. An existing platform's suffix always wins; otherwise SHA-256 of the
# '|'-joined values, as in MicroHack's run-local.ps1.
function global:Get-MhhStableHash {
    param([object[]]$Value, [int]$Length = 12)
    if ($global:DoctorSuffix) { return $global:DoctorSuffix.PadRight($Length, '0').Substring(0, $Length) }
    $joined = (@($Value) -join '|')
    if ([string]::IsNullOrEmpty($joined)) { $joined = 'default' }
    $bytes = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($joined))
    (-join ($bytes | ForEach-Object { $_.ToString('x2') })).Substring(0, $Length)
}

# az CLI tokens last about an hour; the platform deployment can take longer, so reconnect every 30 minutes.
function global:Update-MhhToken {
    if (([DateTime]::UtcNow - $global:DoctorConnectedAt).TotalMinutes -lt 30) { return }
    $account = az account show -o json | ConvertFrom-Json
    $arm = (az account get-access-token --resource https://management.azure.com/ -o json | ConvertFrom-Json).accessToken
    $graph = (az account get-access-token --resource-type ms-graph -o json | ConvertFrom-Json).accessToken
    if (-not $arm) { throw 'az CLI returned no token. Run az login.' }
    $null = Connect-AzAccount -AccessToken $arm -MicrosoftGraphAccessToken $graph -AccountId $account.user.name `
        -Tenant $account.tenantId -Subscription $global:DoctorSubscription -WarningAction SilentlyContinue
    $global:DoctorConnectedAt = [DateTime]::UtcNow
}

Update-MhhToken
& (Join-Path $repo 'labautomation\ai-platform\deploy-ai-platform.ps1') `
    -SubscriptionId $SubscriptionId -Regions $Regions -ViewerObjectIds $ViewerObjectIds
