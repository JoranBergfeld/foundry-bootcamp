# Fast check of a few named labs: every read-only detector at once, then the readiness validator.
# Accepts resource groups (rg-labuser-0480), lab numbers (480) or participant logins (labuser-0480@<tenant>).
# The console's hacker-NNN name is not the lab number; ask for the labuser-NNNN login.
param(
    [Parameter(Mandatory = $true)] [string[]]$Lab,
    [string]$ValidationRoot = (Join-Path $PSScriptRoot '..\..\..\..\labautomation\validation'),
    [switch]$SkipValidation
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$groups = @($Lab | ForEach-Object { $_ -split ',' } | Where-Object { $_ } | ForEach-Object {
    if ($_ -match '^rg-labuser-\d+$') { $_.ToLowerInvariant() }
    elseif ($_ -match '^(?:labuser-)?0*(\d{1,4})(?:@.*)?$') { 'rg-labuser-{0:D4}' -f [int]$Matches[1] }
    else { throw "Can't map '$_' to a lab resource group." }
} | Select-Object -Unique)

if (!$groups.Count) { throw 'Specify at least one lab.' }
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1')
$found = @((Get-DoctorLabScope -ResourceGroup $groups).Labs | ForEach-Object resourceGroup)
if ($found | Group-Object | Where-Object Count -gt 1) { throw 'Ambiguous lab names. Use doctor.ps1 lab with -ManagementGroup.' }
$missing = @($groups | Where-Object { $_ -notin $found })
if ($missing.Count) { Write-Warning "Not found: $($missing -join ', ')" }
$groups = @($groups | Where-Object { $_ -in $found })
if (-not $groups.Count) { return }
Write-Host "[doctor] Checking $($groups -join ', ')"

$scripts = $PSScriptRoot
$detectors = [ordered]@{
    'check-labs'          = { param($s, $g) & "$s\check-labs.ps1" -Only $g }
    'support-calls-seed'  = { param($s, $g) & "$s\fix-support-calls-seed.ps1" -ResourceGroup $g }
    'mcp-image'           = { param($s, $g) & "$s\fix-mcp-image.ps1" -ResourceGroup $g }
    'subscription-reader' = { param($s, $g) & "$s\fix-subscription-reader.ps1" -ResourceGroup $g }
    'project-storage'     = { param($s, $g) & "$s\fix-project-storage.ps1" -ResourceGroup $g }
}
$jobs = foreach ($d in $detectors.GetEnumerator()) {
    Start-ThreadJob -Name $d.Key -ScriptBlock $d.Value -ArgumentList $scripts, $groups
}
$validation = if (-not $SkipValidation) {
    Start-ThreadJob -Name 'validate-labs' -ScriptBlock { param($s, $g, $v) & "$s\validate-labs.ps1" -ResourceGroup $g -ValidationRoot $v } `
        -ArgumentList $scripts, $groups, (Resolve-Path $ValidationRoot).Path
}

foreach ($j in @($jobs) + @($validation | Where-Object { $_ })) {
    $null = Wait-Job $j
    Write-Host "===== $($j.Name) [$($j.State)]"
    $out = @(Receive-Job $j *>&1 | ForEach-Object { "$_" } | Where-Object { $_ -match '\S' -and $_ -notmatch 'done \(\d+%\)' })
    $out | Select-Object -Last 15 | ForEach-Object { Write-Host $_ }
    Remove-Job $j
}
Write-Host '[doctor] Read-only. Fix with the matching fix-*.ps1 -Fix, or fix-lab-rerun.ps1 for partial labs.'
