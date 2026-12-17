#Requires -Version 7.2
<#
.SYNOPSIS
    Runs the repository readiness validator (labautomation/validation/Test-AllLabs.ps1) on many labs in parallel.
.DESCRIPTION
    Read-only. One pwsh child per lab, at most -Throttle at a time. Tokens are fetched once here and passed to the
    children as READINESS_TOKEN_* environment variables with their expiry; a child that outlives them falls back to
    the az CLI.
    Writes one JSON per lab plus summary.json to -OutDir and prints progress every -ProgressSeconds.
    Input: -Labs as objects with rg and subscriptionId (for example from an events.json), or -ResourceGroup
    names, which are resolved through Resource Graph.
#>
[CmdletBinding()]
param(
    [object[]]$Labs,
    [string[]]$ResourceGroup,
    [string]$ValidationRoot = (Join-Path $PSScriptRoot '..\..\..\..\labautomation\validation'),
    [string]$OutDir = (Join-Path $env:TEMP "bootcamp-doctor-validate-$(Get-Date -Format yyyyMMdd-HHmmss)"),
    [int]$Throttle = 10,
    [int]$ProgressSeconds = 60
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'doctor-progress.ps1')

if (-not $Labs) {
    if (-not $ResourceGroup) { throw 'Pass -Labs or -ResourceGroup.' }
    $names = ($ResourceGroup | ForEach-Object { "'$_'" }) -join ','
    $query = "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup in~ ($names) | distinct rg=resourceGroup, subscriptionId"
    $Labs = @(az graph query -q $query --first 1000 -o json | ConvertFrom-Json).data
}
$Labs = @($Labs | Sort-Object rg)
$testAll = (Resolve-Path (Join-Path $ValidationRoot 'Test-AllLabs.ps1')).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Write-Host "Validating $($Labs.Count) labs, throttle $Throttle, output $OutDir"

# Fetch each audience's token once and hand it to every child (validators that honour READINESS_TOKEN_*), with its
# expiry in READINESS_TOKEN_*_EXPIRES_ON; a child falls back to the az CLI once a handed-in token is close to expiry.
# A dozen concurrent az processes contend on the MSAL cache lock and take about a minute per token.
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
foreach ($audience in 'management', 'ai', 'search', 'storage') {
    $resource = @{ management = 'arm'; ai = 'foundry'; search = 'search'; storage = 'storage' }[$audience]
    $token = Get-DoctorTokenInfo $resource
    [Environment]::SetEnvironmentVariable("READINESS_TOKEN_$($audience.ToUpperInvariant())", $token.Token)
    [Environment]::SetEnvironmentVariable("READINESS_TOKEN_$($audience.ToUpperInvariant())_EXPIRES_ON", [string]$token.ExpiresOn.ToUnixTimeSeconds())
}

$job = $Labs | ForEach-Object -AsJob -ThrottleLimit $Throttle -Parallel {
    $lab = $_
    $file = Join-Path $using:OutDir "$($lab.rg)-$($lab.subscriptionId).json"
    $started = Get-Date
    $raw = & pwsh -NoProfile -File $using:testAll -SubscriptionId $lab.subscriptionId -ResourceGroupName $lab.rg -Json 2>&1 | Out-String
    $start = $raw.IndexOf('{')
    try { $report = $raw.Substring($start) | ConvertFrom-Json -Depth 20 }
    catch { $report = [pscustomobject]@{ Status = 'Crashed'; ResourceGroupName = $lab.rg; SubscriptionId = $lab.subscriptionId; Checks = @(); Raw = $raw } }
    $report | ConvertTo-Json -Depth 20 | Set-Content $file
    [pscustomobject]@{ rg = $lab.rg; subscriptionId = $lab.subscriptionId; File = $file; Status = $report.Status; Result = $report.Status; Seconds = [int]((Get-Date) - $started).TotalSeconds }
}
$results = @(Watch-DoctorJob -Job $job -Total $Labs.Count -Label 'validate' -IntervalSeconds $ProgressSeconds -ProgressFile (Join-Path $OutDir 'progress.json'))

$failures = foreach ($result in $results) {
    $report = Get-Content -LiteralPath $result.File -Raw | ConvertFrom-Json -Depth 20
    foreach ($check in @($report.Checks | Where-Object { $_.Status -in 'Fail', 'Error' })) {
        [pscustomobject]@{ rg = $report.ResourceGroupName; subscriptionId = $result.subscriptionId; Lab = $check.Lab; Check = $check.Check; Status = $check.Status; Detail = $check.Detail }
    }
}
$summary = [ordered]@{
    CheckedAtUtc = [DateTime]::UtcNow.ToString('o')
    Total = $Labs.Count
    ByStatus = @($results | Group-Object Status | ForEach-Object { [ordered]@{ Status = $_.Name; Count = $_.Count } })
    NotPassed = @($results | Where-Object Status -notin 'Passed', 'Incomplete' | ForEach-Object rg)
    ByCheck = @($failures | Group-Object Lab, Check, Status | Sort-Object Count -Descending | ForEach-Object {
        [ordered]@{ Check = $_.Name; Count = $_.Count; Labs = @($_.Group.rg | Sort-Object -Unique); Sample = $_.Group[0].Detail }
    })
}
$summary | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $OutDir 'summary.json')
Write-Host "`nReady (Passed or Incomplete = only Manual left): $(@($results | Where-Object Status -in 'Passed','Incomplete').Count)/$($Labs.Count)"
$summary.ByCheck | ForEach-Object { Write-Host ("{0,4}  {1}  e.g. {2}" -f $_.Count, $_.Check, (($_.Labs | Select-Object -First 4) -join ',')) }
Write-Host "Summary: $(Join-Path $OutDir 'summary.json')"
