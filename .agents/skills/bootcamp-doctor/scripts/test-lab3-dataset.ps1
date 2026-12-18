#Requires -Version 7.2
<#
.SYNOPSIS
    Read-only Lab 3 dataset check, using Foundry-issued download credentials.
.DESCRIPTION
    Tracks the unresolved portal-preview incident in GitHub issue #131.
    Uses the current az identity, never impersonates participants. A successful download
    does NOT reproduce the portal preview request: Status remains skipped and
    DatasetAccess is ok. HTTP/auth/transport failures are reported without secrets.
    POST /credentials retrieves a temporary SAS; it does not change the dataset.
.EXAMPLE
    .\test-lab3-dataset.ps1 -ManagementGroup mh-lab-<event> |
        Export-Csv .\lab3-datasets.csv -NoTypeInformation
.EXAMPLE
    .\test-lab3-dataset.ps1 -ResourceGroup rg-labuser-0637,rg-labuser-0435
#>
[CmdletBinding()]
param(
    [string]$ManagementGroup,
    [string[]]$ResourceGroup,
    [ValidateRange(1, 64)][int]$ThrottleLimit = 12
)

function Test-Lab3DatasetAccess {
    param([Parameter(Mandatory)]$Lab, [Parameter(Mandatory)][string]$ExpectedText)

    $result = [ordered]@{
        ResourceGroup = $Lab.resourceGroup; SubscriptionId = $Lab.subscriptionId
        Fault = 'lab3-dataset-access'; Status = 'error'; DatasetAccess = 'error'
        PortalPreview = 'unverified'; Stage = 'dataset'; HttpStatus = 0; Detail = ''
    }
    $endpoint = "https://$($Lab.account).services.ai.azure.com/api/projects/lab3"
    $datasetPath = '/datasets/lab03-support-golden-jsonl-v2/versions/1'
    $storage = $Lab.account -replace '^foundry-bootcamp-', 'st'
    $blob = "https://$storage.blob.core.windows.net/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl"
    try {
        $response = Invoke-DoctorRest -Uri "$endpoint${datasetPath}?api-version=v1" -Resource foundry -TimeoutSec 30 -MaxAttempts 2
        $result.HttpStatus = $response.Status
        if ($response.Status -ne 200) {
            $result.Detail = "Dataset GET HTTP $($response.Status); current caller only."
            if ($response.Status -eq 404) { $result.Status = $result.DatasetAccess = 'affected' }
            return [pscustomobject]$result
        }
        if ($response.Json.type -ne 'uri_file' -or
            $response.Json.connectionName -ne 'bootcamp-evals-storage' -or
            $response.Json.dataUri -cne $blob) {
            $result.Status = $result.DatasetAccess = 'affected'
            $result.Detail = 'Dataset type, storage connection or backing URI differs from provisioning.'
            return [pscustomobject]$result
        }
        $result.Stage = 'credentials'
        $response = Invoke-DoctorRest -Uri "$endpoint$datasetPath/credentials?api-version=v1" -Method POST -Resource foundry -TimeoutSec 30 -MaxAttempts 2
        $result.HttpStatus = $response.Status
        if ($response.Status -ne 200) {
            $result.Detail = "Foundry credential retrieval HTTP $($response.Status); current caller only."
            return [pscustomobject]$result
        }
        $references = @($response.Json.blobReference)
        if ($response.Json.PSObject.Properties['blobReferenceForConsumption'] -and $response.Json.blobReferenceForConsumption) {
            $references += $response.Json.blobReferenceForConsumption
        }
        $result.Stage = 'download'
        foreach ($reference in $references) {
            $uri = [uri]$reference.credential.sasUri
            if (-not $uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or $uri.UserInfo -or
                $uri.GetLeftPart([UriPartial]::Path) -cne $blob) {
                $result.Detail = 'Foundry returned an unexpected download target; it was not followed.'
                return [pscustomobject]$result
            }
            # Never include the SAS, HTTP exception message or response body in a report.
            $download = Invoke-WebRequest -Uri $uri -SkipHttpErrorCheck -TimeoutSec 30 -MaximumRedirection 0
            $result.HttpStatus = [int]$download.StatusCode
            if ($download.StatusCode -ne 200) {
                $result.Detail = "Foundry-issued SAS download HTTP $($download.StatusCode); current caller only."
                return [pscustomobject]$result
            }
            $text = if ($download.Content -is [byte[]]) {
                [Text.Encoding]::UTF8.GetString($download.Content)
            } else { [string]$download.Content }
            $actual = $text.TrimStart([char]0xFEFF).Trim() -replace '\r\n', "`n"
            $expected = $ExpectedText.TrimStart([char]0xFEFF).Trim() -replace '\r\n', "`n"
            if ($actual -cne $expected) {
                $result.Status = $result.DatasetAccess = 'affected'
                $result.Detail = 'Downloaded dataset differs from the reviewed eight-row answer key.'
                return [pscustomobject]$result
            }
        }
        $result.Status = 'skipped'
        $result.DatasetAccess = 'ok'
        $result.Stage = 'complete'
        $result.Detail = 'Dataset and both available SAS downloads pass as current caller; participant portal preview NOT tested.'
    } catch {
        $result.HttpStatus = 0
        $result.Detail = "Check failed at $($result.Stage): $($_.Exception.GetType().Name). No credentials or response bodies recorded."
    }
    [pscustomobject]$result
}

if ($MyInvocation.InvocationName -eq '.') { return }
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($listParam in 'ResourceGroup') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
$scope = Get-DoctorLabScope -ManagementGroup $ManagementGroup -ResourceGroup $ResourceGroup
if (-not $scope.Labs.Count) { throw 'No Foundry bootcamp labs selected.' }
foreach ($target in $ResourceGroup) {
    $matches = @($scope.Labs | Where-Object {
        $_.resourceGroup -eq $target -or "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)" -eq $target
    })
    if ($matches.Count -ne 1) { throw "Missing or ambiguous Foundry lab: $target. Use a full resource group ID." }
}
$null = Get-DoctorToken foundry
$share = Get-DoctorShare
$worker = ${function:Test-Lab3DatasetAccess}.ToString()
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path
$expected = [IO.File]::ReadAllText((Join-Path $root 'labs\03-evaluate\dataset\lab03-support-golden-jsonl-v2.jsonl'))
Write-Warning 'Checks use the current az caller. DatasetAccess=ok does not mean participant portal preview works.'
$scope.Labs | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    Import-Module $using:share.ModulePath
    Use-DoctorShare $using:share
    & ([scriptblock]::Create($using:worker)) -Lab $_ -ExpectedText $using:expected
} | Sort-Object ResourceGroup, SubscriptionId
