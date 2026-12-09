<#
.SYNOPSIS
Runs MicroHack Hub's renameAndOrganizeSubscriptions.ps1 pinned to one tenant, with an optional dry run.
.DESCRIPTION
The vendored upstream script (scripts/upstream/renameAndOrganizeSubscriptions.ps1) runs unmodified. This
wrapper intercepts its Az calls to make it safe on an operator account:
  1. verifies the vendored script still matches the recorded upstream Git blob;
  2. pins the Az context and every Get-AzSubscription call to -TenantId (upstream lists every tenant);
  3. only moves subscriptions that are not yet anywhere under the microhack-hub management group
     (upstream would pull in-use traininglab subscriptions out of microhack-hub-available into dirty);
  4. with -DryRun, replaces every mutating call with a log line and reports the plan.
.PARAMETER TenantId
The MicroHack lab tenant to onboard. Required.
.PARAMETER ManagementGroupId
Passed through to the upstream script. Leave empty: the upstream filter only reads the group's direct
subscription children, so a nested hierarchy (microhack-hub/*) yields a wrong traininglab numbering.
.PARAMETER HubRootGroupName
Management group whose (recursive) subscriptions are already onboarded and must not be moved.
.PARAMETER DryRun
Plan only: no renames, management group changes or provider registrations.
.EXAMPLE
./Invoke-SubscriptionOnboarding.ps1 -TenantId 6cfcaa71-12a2-4915-a3df-6a1493f4892d -DryRun
#>
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
    [string]$TenantId,
    [string]$ManagementGroupId = "",
    [string]$HubRootGroupName = "microhack-hub",
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

# Provenance of the vendored script; see SKILL.md.
$upstreamPath = Join-Path $PSScriptRoot 'upstream/renameAndOrganizeSubscriptions.ps1'
$upstreamBlobSha = '009cffbdb2473c9050a66d6544c03f8284c9df2a'

$bytes = [IO.File]::ReadAllBytes($upstreamPath)
$header = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)`0")
$sha1 = [Security.Cryptography.SHA1]::Create()
$actualBlobSha = -join ($sha1.ComputeHash([byte[]]($header + $bytes)) | ForEach-Object { $_.ToString('x2') })
if ($actualBlobSha -ne $upstreamBlobSha) {
    throw "Vendored upstream script blob $actualBlobSha does not match recorded upstream blob $upstreamBlobSha. Re-sync it from microsoft/microhack-hub and update SKILL.md."
}

if (-not (Get-Module -ListAvailable -Name Az)) {
    throw "The Az PowerShell module is required (the upstream script imports it). Install it with: Install-Module Az -Scope CurrentUser"
}
# Import before installing the interceptors, so upstream's own Import-Module Az is a no-op that cannot
# re-register the module's aliases over them.
Write-Host "Importing Az (takes a few minutes)..."
Import-Module Az

try {
    Set-AzContext -Tenant $TenantId -WarningAction SilentlyContinue | Out-Null
    $tenantSubscriptions = @(Az.Accounts\Get-AzSubscription -TenantId $TenantId -WarningAction SilentlyContinue)
}
catch {
    throw "No usable Az PowerShell session for tenant $TenantId. Run: Connect-AzAccount -Tenant $TenantId  ($($_.Exception.Message))"
}
if ((Get-AzContext).Tenant.Id -ne $TenantId) {
    throw "Az context is on tenant $((Get-AzContext).Tenant.Id), expected $TenantId. Run: Connect-AzAccount -Tenant $TenantId"
}
Write-Host "Tenant $TenantId as $((Get-AzContext).Account.Id): $($tenantSubscriptions.Count) subscriptions visible."

$onboardedIds = @{}
# Fail closed: without the hub hierarchy the move guard cannot protect running labs.
try {
    $hubRoot = Az.Resources\Get-AzManagementGroup -GroupName $HubRootGroupName -Expand -Recurse -ErrorAction Stop
}
catch {
    throw "Could not read management group '$HubRootGroupName' needed to protect onboarded subscriptions; refusing to run. ($($_.Exception.Message))"
}
if (-not $hubRoot) {
    throw "Management group '$HubRootGroupName' was not found; refusing to run without the move guard."
}
$pending = [Collections.Generic.Stack[object]]::new()
$pending.Push($hubRoot)
while ($pending.Count) {
    foreach ($child in @($pending.Pop().Children | Where-Object { $_ })) {
        if ($child.Type -eq '/subscriptions') { $onboardedIds[$child.Name.ToLower()] = $true }
        else { $pending.Push($child) }
    }
}
Write-Host "$($onboardedIds.Count) subscriptions already under management group '$HubRootGroupName' will not be moved."

$tenant = $TenantId
$isDryRun = [bool]$DryRun
$plannedRenames = @{}
$simulatedGroups = @{}
$moves = [Collections.Generic.List[string]]::new()

# Interceptors. Each is installed as an alias (aliases take precedence over functions and cmdlets; several
# Az commands, e.g. Invoke-AzRest, are themselves aliases) pointing at a closure over the state above.
$interceptors = [ordered]@{
    'Get-AzSubscription'                = {
        Az.Accounts\Get-AzSubscription -TenantId $tenant -WarningAction SilentlyContinue @args | ForEach-Object {
            if ($plannedRenames.ContainsKey($_.Id)) { $_.Name = $plannedRenames[$_.Id] }
            $_
        }
    }
    'New-AzManagementGroupSubscription' = {
        param($GroupName, $SubscriptionId)
        if ($onboardedIds.ContainsKey($SubscriptionId.ToLower())) {
            Write-Host "  [wrapper] skip move of ${SubscriptionId}: already under '$HubRootGroupName'" -ForegroundColor DarkGray
            return
        }
        $moves.Add("$SubscriptionId -> $GroupName")
        if ($isDryRun) { Write-Host "  [dry run] would move $SubscriptionId into $GroupName" -ForegroundColor Yellow; return }
        Az.Resources\New-AzManagementGroupSubscription -GroupName $GroupName -SubscriptionId $SubscriptionId -ErrorAction Stop
    }
    'Connect-AzAccount'                 = { throw "Upstream asked for Connect-AzAccount; the wrapper should already have a context for $tenant." }
    'Install-Module'                    = { throw "Upstream tried to install a module; install Az yourself first." }
}
if ($DryRun) {
    $renameStub = {
        param($Uri, $Method, $Payload)
        if ($Uri -notmatch '/subscriptions/([^/]+)/providers/Microsoft.Subscription/rename') {
            throw "Dry run: unexpected REST call $Method $Uri"
        }
        $plannedRenames[$Matches[1]] = ($Payload | ConvertFrom-Json).subscriptionName
        Write-Host "  [dry run] would rename $($Matches[1]) -> $($plannedRenames[$Matches[1]])" -ForegroundColor Yellow
        [pscustomobject]@{ StatusCode = 200 }
    }
    $interceptors['Invoke-AzRest'] = $renameStub
    $interceptors['Invoke-AzRestMethod'] = $renameStub
    # Record groups "created" during the dry run so upstream's follow-up lookup sees them instead of failing.
    $interceptors['New-AzManagementGroup'] = {
        param($GroupName, $DisplayName, $ParentId)
        $simulatedGroups[$GroupName] = [pscustomobject]@{
            Name        = $GroupName
            DisplayName = $DisplayName
            Id          = "/providers/Microsoft.Management/managementGroups/$GroupName"
            Type        = '/providers/Microsoft.Management/managementGroups'
            Children    = @()
        }
        Write-Host "  [dry run] would create management group $GroupName" -ForegroundColor Yellow
        $simulatedGroups[$GroupName]
    }
    $interceptors['Get-AzManagementGroup'] = {
        [CmdletBinding()]
        param($GroupName, [switch]$Recurse, [switch]$Expand)
        if ($GroupName -and $simulatedGroups.ContainsKey($GroupName)) { return $simulatedGroups[$GroupName] }
        Az.Resources\Get-AzManagementGroup @PSBoundParameters
    }
    foreach ($name in 'Register-AzProviderFeature', 'Register-AzResourceProvider', 'Set-AzContext', 'Select-AzSubscription') {
        $interceptors[$name] = [scriptblock]::Create("Write-Host '  [dry run] skipped $name' -ForegroundColor Yellow")
    }
    $interceptors['Start-Sleep'] = {}
}
foreach ($name in $interceptors.Keys) {
    $impl = "Invoke-OnboardingInterceptor_$($name -replace '-', '_')"
    Set-Item -Path "function:script:$impl" -Value $interceptors[$name].GetNewClosure()
    Set-Alias -Name $name -Value $impl -Scope Script -Force
}
foreach ($name in $interceptors.Keys) {
    $resolved = Get-Command $name
    if ($resolved.CommandType -ne 'Alias' -or $resolved.Definition -notlike 'Invoke-OnboardingInterceptor_*') {
        throw "Interceptor for $name is not in effect (resolves to $($resolved.CommandType) $($resolved.Definition)); refusing to run."
    }
}

if ($DryRun) { Write-Host "DRY RUN: no changes will be made." -ForegroundColor Yellow }
$upstreamParams = @{}
if ($ManagementGroupId) { $upstreamParams.managementGroupId = $ManagementGroupId }
& $upstreamPath @upstreamParams

Write-Host ""
$verb = if ($DryRun) { "DRY RUN planned" } else { "Done" }
Write-Host "${verb}: $($plannedRenames.Count) renames (dry run only counts renames), $($moves.Count) management group moves." -ForegroundColor Cyan
$moves | ForEach-Object { Write-Host "  $_" }
