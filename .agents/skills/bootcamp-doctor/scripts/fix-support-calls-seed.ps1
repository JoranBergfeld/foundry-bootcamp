#Requires -Version 7.2
<#
.SYNOPSIS
    Seeds the lab5 SupportCalls table where it is still empty.
.DESCRIPTION
    The lab5 support-calls Function seeds its table lazily, on the first MCP tool call of a new process
    (function_app.py store() -> seed_records). The MicroHack hook only makes that call when VERIFY_LAB5 is
    set, so most labs start with an empty table, and the readiness validator reports "Seed call ... missing".

    Detect (default): reads one row of SupportCalls in each lab's storage account (needs Storage Table Data
    Reader for the operator).
    -Fix: for each empty table, gets the Function's mcp_extension system key (ARM listKeys, kept in memory),
    calls MCP initialize + tools/call list_calls once (which seeds), re-reads the table, and tags the lab
    DoctorFixed=support-calls-seed. Existing records are never changed (seed_records only inserts).
#>
[CmdletBinding()]
param(
    [string]$ManagementGroup,
    [Parameter(Mandatory)] [string[]]$ResourceGroup,
    [switch]$Fix,
    [int]$Throttle = 10,
    [int]$ProgressSeconds = 60,
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-support-calls-seed-$(Get-Date -Format yyyyMMdd-HHmmss)")
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'doctor-progress.ps1')
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1')
$scope = Get-DoctorLabScope -ManagementGroup $ManagementGroup -ResourceGroup $ResourceGroup -Fix:$Fix
if (!$scope.Labs.Count) { throw 'No matching Foundry labs.' }
$names = ($scope.Labs | ForEach-Object { "'$($_.resourceGroup)'" }) -join ','
$query = "resources | where tolower(resourceGroup) in ($names) and (type =~ 'microsoft.storage/storageaccounts' or (type =~ 'microsoft.web/sites' and tags['bootcamp-component'] == 'lab5-support-calls')) | project resourceGroup, subscriptionId, type, name, id"
$rows = @(Invoke-DoctorResourceGraph $query -Subscription $scope.Subscriptions | Select-DoctorLabRow -Scope $scope)
$labs = foreach ($g in ($rows | Group-Object subscriptionId,resourceGroup)) {
    $storage = @($g.Group | Where-Object type -eq 'microsoft.storage/storageaccounts' | Where-Object name -like 'st*')
    $app = @($g.Group | Where-Object type -eq 'microsoft.web/sites')
    [pscustomobject]@{
        rg = $g.Group[0].resourceGroup; subscriptionId = $g.Group[0].subscriptionId
        storage = if ($storage.Count -eq 1) { $storage[0].name } else { $null }
        appId = if ($app.Count -eq 1) { $app[0].id } else { $null }
    }
}
$armToken = az account get-access-token --query accessToken -o tsv
$storageToken = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv

$work = {
    param($lab, $armToken, $storageToken, $fix)
    $result = [ordered]@{ rg = $lab.rg; subscriptionId = $lab.subscriptionId; Result = ''; Detail = '' }
    function Get-Rows {
        $h = @{ Authorization = "Bearer $storageToken"; 'x-ms-version' = '2023-11-03'; Accept = 'application/json;odata=nometadata' }
        @((Invoke-RestMethod "https://$($lab.storage).table.core.windows.net/SupportCalls()?`$top=1&`$select=RowKey" -Headers $h).value).Count
    }
    try {
        if (-not $lab.storage -or -not $lab.appId) { $result.Result = 'no-lab5'; $result.Detail = 'storage or support-calls Function not found'; return [pscustomobject]$result }
        if ((Get-Rows) -gt 0) { $result.Result = 'ok'; return [pscustomobject]$result }
        if (-not $fix) { $result.Result = 'empty'; return [pscustomobject]$result }

        $arm = @{ Authorization = "Bearer $armToken" }
        $app = Invoke-RestMethod "https://management.azure.com$($lab.appId)?api-version=2024-11-01" -Headers $arm
        $endpoint = "https://$($app.properties.defaultHostName)/runtime/webhooks/mcp"
        $key = $null
        for ($i = 0; $i -lt 6 -and -not $key; $i++) {
            try { $key = (Invoke-RestMethod -Method Post "https://management.azure.com$($lab.appId)/host/default/listKeys?api-version=2024-11-01" -Headers $arm).systemKeys.mcp_extension } catch { }
            if (-not $key) { Start-Sleep 10 }
        }
        if (-not $key) { throw 'no mcp_extension system key' }
        $headers = @{ 'x-functions-key' = $key; Accept = 'application/json, text/event-stream' }
        function Invoke-Rpc($method, $params, $id) {
            $body = @{ jsonrpc = '2.0'; id = $id; method = $method; params = $params } | ConvertTo-Json -Depth 10 -Compress
            $r = Invoke-WebRequest -Uri $endpoint -Method Post -Headers $headers -ContentType 'application/json' -Body $body -TimeoutSec 180 -SkipHttpErrorCheck
            if ([int]$r.StatusCode -ne 200) { throw "MCP $method HTTP $($r.StatusCode)" }
            if ($r.Headers['Mcp-Session-Id']) { $headers['Mcp-Session-Id'] = [string]$r.Headers['Mcp-Session-Id'][0] }
            $msg = @($r.Content -split "`n" | Where-Object { $_.StartsWith('data:') } | ForEach-Object { $_.Substring(5).Trim() | ConvertFrom-Json -AsHashtable -Depth 30 })
            if (-not $msg.Count) { $msg = @($r.Content | ConvertFrom-Json -AsHashtable -Depth 30) }
            $m = @($msg | Where-Object { $_.id -eq $id })
            if ($m.Count -ne 1 -or $m[0].ContainsKey('error')) { throw "MCP $method failed" }
            $m[0].result
        }
        $init = $null
        for ($i = 1; $i -le 3 -and -not $init; $i++) { try { $init = Invoke-Rpc 'initialize' @{ protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'bootcamp-doctor-seed'; version = '1' } } 1 } catch { if ($i -eq 3) { throw }; Start-Sleep 20 } }
        $headers['MCP-Protocol-Version'] = $init.protocolVersion
        $call = Invoke-Rpc 'tools/call' @{ name = 'list_calls'; arguments = @{ customer_id = 'demo-alex'; limit = 1 } } 2
        if ($call['isError']) { throw "list_calls returned an error: $(($call.content | Select-Object -First 1).text)" }
        Start-Sleep 3
        if ((Get-Rows) -gt 0) {
            $rgUri = "https://management.azure.com/subscriptions/$($lab.subscriptionId)/resourceGroups/$($lab.rg)"
            $tags = (Invoke-RestMethod "$rgUri/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" -Headers $arm).properties.tags
            $current = if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { [string]$tags.DoctorFixed } else { '' }
            if ($current -notmatch 'support-calls-seed') {
                $value = (@($current -split ',' | Where-Object { $_ }) + 'support-calls-seed') -join ','
                $patch = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 5
                $null = Invoke-RestMethod -Method Patch "$rgUri/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" -Headers $arm -ContentType 'application/json' -Body $patch
            }
            $result.Result = 'seeded'
        } else { $result.Result = 'error'; $result.Detail = 'table still empty after list_calls' }
    } catch { $result.Result = 'error'; $result.Detail = $_.Exception.Message }
    [pscustomobject]$result
}

Write-Host "$($labs.Count) labs; $(if ($Fix) { 'fix' } else { 'detect' }), throttle $Throttle, output $OutDir"
$workText = $work.ToString()
$job = $labs | ForEach-Object -AsJob -ThrottleLimit $Throttle -Parallel {
    & ([scriptblock]::Create($using:workText)) $_ $using:armToken $using:storageToken $using:Fix.IsPresent
}
$results = @(Watch-DoctorJob -Job $job -Total $labs.Count -Label 'support-calls-seed' -IntervalSeconds $ProgressSeconds -ProgressFile (Join-Path $OutDir 'progress.json'))
$results | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $OutDir 'results.json')
$results | Group-Object Result | ForEach-Object { Write-Host ("{0,-8} {1,4}  {2}" -f $_.Name, $_.Count, (($_.Group.rg | ForEach-Object { $_ -replace 'rg-labuser-' }) -join ' ')) }
$results | Where-Object Result -eq 'error' | ForEach-Object { Write-Host "  $($_.rg): $($_.Detail)" }
Write-Host "Report: $(Join-Path $OutDir 'results.json')"
