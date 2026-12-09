#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$SubscriptionId,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_().-]+$')][string]$ResourceGroupName,
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Readiness.psm1')
$context = $null
$discoveryError = $null
try { $context = New-ReadinessContext $SubscriptionId $ResourceGroupName }
catch { $discoveryError = $_.Exception.Message }
$results = @(
    foreach ($lab in 1..6) {
        if ($discoveryError) {
            [pscustomobject]@{
                Lab = $lab; Check = 'Resource group discovery'; Status = 'Error'; Detail = $discoveryError
                SubscriptionId = $SubscriptionId; ResourceGroupName = $ResourceGroupName
            }
        } else {
            Test-LabReadiness -Lab $lab -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName -Context $context
        }
    }
)
$failed = @($results | Where-Object { $_.Status -in 'Fail', 'Error' }).Count
$manual = @($results | Where-Object Status -eq 'Manual').Count
$status = if ($failed) { 'Failed' } elseif ($manual) { 'Incomplete' } else { 'Passed' }
if ($Json) {
    [ordered]@{
        SchemaVersion = 1; Status = $status; SubscriptionId = $SubscriptionId; ResourceGroupName = $ResourceGroupName
        CheckedAtUtc = [DateTime]::UtcNow.ToString('o'); FailedChecks = $failed; ManualChecks = $manual; Checks = $results
    } | ConvertTo-Json -Depth 10
} else {
    $results | Format-Table Lab, Check, Status, Detail -Wrap
    Write-Host "Overall: $status ($failed failed/error checks, $manual manual checks)."
}
if ($failed) { exit 1 }
if ($manual) { exit 2 }
exit 0
