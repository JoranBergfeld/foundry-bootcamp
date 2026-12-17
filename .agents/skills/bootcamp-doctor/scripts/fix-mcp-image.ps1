<#
.SYNOPSIS
    Moves every lab's mcp-time container app off Docker Hub onto the MCR mirror (#96).
.DESCRIPTION
    foundry-core.bicep runs mcp-time on python:3.12.12-slim from Docker Hub with minReplicas 0,
    so every cold start pulls the image again. Docker Hub's anonymous pull limit (HTTP 429) then
    leaves the revision in ImagePullBackOff and /healthz unreachable.

    Follows the doctor recipe (SKILL.md):
      1. Detect: one Resource Graph query over all Foundry labs, a few seconds. Each lab is
         ok (MCR image), at-risk (Docker Hub image) or no-app. -ProbeHealth also calls /healthz
         on every app (a cold start each, ~30 s, in parallel) and counts the ones actually down.
      2. -Fix: patches only the image of the at-risk apps, -ThrottleLimit at a time, printing
         progress every -ProgressSeconds. Tags each fixed lab DoctorFixed=mcp-image.
      3. Re-detects, so the output ends with the "after" count.
    Labs with a deployment running, or finished in the last -SkipActiveMinutes, are skipped so
    the doctor doesn't race someone else's bootcamp-core rerun (which reverts the image anyway).
#>
[CmdletBinding()]
param(
    [string]$ManagementGroup,
    [switch]$Fix,
    [switch]$ProbeHealth,
    [string[]]$ResourceGroup,
    [string]$Image = 'mcr.microsoft.com/mirror/docker/library/python:3.11-slim',
    [int]$ThrottleLimit = 10,
    [int]$SkipActiveMinutes = 15,
    [int]$ProgressSeconds = 60,
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-mcp-image-$(Get-Date -Format yyyyMMdd-HHmmss)")
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\doctor-progress.ps1"
New-Item -ItemType Directory -Force $OutDir | Out-Null

Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1')
$scope = Get-DoctorLabScope -ManagementGroup $ManagementGroup -ResourceGroup $ResourceGroup -Fix:$Fix
function Get-McpState {
    $kql = @"
resources
| where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-'
| project resourceGroup = tolower(resourceGroup), subscriptionId
| join kind=leftouter (
    resources
    | where type =~ 'microsoft.app/containerapps' and name startswith 'mcp-time'
    | project resourceGroup = tolower(resourceGroup), subscriptionId, id, name, img = tostring(properties.template.containers[0].image), fqdn = tostring(properties.configuration.ingress.fqdn)
) on subscriptionId, resourceGroup
| project resourceGroup, subscriptionId, id, name, img, fqdn
"@ -replace '\s*\r?\n\s*', ' '  # az.cmd hangs on multi-line arguments
    $rows = @(Invoke-DoctorResourceGraph $kql -Subscription $scope.Subscriptions | Select-DoctorLabRow -Scope $scope)
    if ($rows.Count -ne $scope.Labs.Count -or ($rows | Group-Object subscriptionId, resourceGroup | Where-Object Count -gt 1)) {
        throw 'Missing or ambiguous MCP inventory for the selected labs.'
    }
    foreach ($r in $rows) {
        $state = if (-not $r.id) { 'no-app' } elseif ($r.img -eq $Image) { 'ok' } else { 'at-risk' }
        $r | Add-Member -NotePropertyName State -NotePropertyValue $state -PassThru
    }
}

function Show-McpState([object[]]$Labs, [string]$Title) {
    $affected = @($Labs | Where-Object State -ne 'ok')
    Write-Host "== ${Title}: affected $($affected.Count) of $($Labs.Count) Foundry labs =="
    $Labs | Group-Object State | Sort-Object Name | ForEach-Object {
        $names = if ($_.Name -ne 'ok') { ($_.Group.resourceGroup | Sort-Object | Select-Object -First 8) -join ' ' } else { '' }
        $more = if ($_.Name -ne 'ok' -and $_.Count -gt 8) { ' ...' } else { '' }
        Write-Host ("{0,5}  {1,-8} {2}{3}" -f $_.Count, $_.Name, $names, $more)
    }
}

function Test-McpHealth([object[]]$Labs) {
    $apps = @($Labs | Where-Object { $_.id -and $_.fqdn })
    $job = $apps | ForEach-Object -ThrottleLimit 20 -AsJob -Parallel {
        $code = try { [string](Invoke-WebRequest "https://$($_.fqdn)/healthz" -TimeoutSec 150 -SkipHttpErrorCheck).StatusCode } catch { 'timeout' }
        [pscustomobject]@{ Rg = $_.resourceGroup; Result = $(if ($code -eq '200') { 'healthy' } else { "down: $code" }) }
    }
    $res = Watch-DoctorJob -Job $job -Total $apps.Count -Label 'healthz' -IntervalSeconds $ProgressSeconds -ProgressFile (Join-Path $OutDir 'progress.json')
    $down = @($res | Where-Object Result -ne 'healthy')
    Write-Host "== healthz: down $($down.Count) of $($apps.Count) apps ==  $(($down.Rg | Sort-Object) -join ' ')"
    $res
}

# 1. Detect
$before = @(Get-McpState)
Show-McpState $before 'before'
$before | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $OutDir 'before.json')
if ($ProbeHealth) { Test-McpHealth $before | ConvertTo-Json | Set-Content (Join-Path $OutDir 'health-before.json') }
if (-not $Fix) { Write-Host "Report: $OutDir"; return }

# 2. Fix in parallel, with progress
$todo = @($before | Where-Object State -eq 'at-risk')
if (!$todo.Count) { Write-Host 'No at-risk MCP images to patch.'; return }
$token = az account get-access-token --query accessToken -o tsv
if (-not $token) { throw 'az login first.' }
$since = (Get-Date).ToUniversalTime().AddMinutes(-$SkipActiveMinutes)
$job = $todo | ForEach-Object -ThrottleLimit $ThrottleLimit -AsJob -Parallel {
    $h = @{ Authorization = "Bearer $using:token" }
    $arm = 'https://management.azure.com'
    $rgId = "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)"
    $out = [ordered]@{ Rg = $_.resourceGroup; SubscriptionId = $_.subscriptionId; App = $_.name; Result = ''; Health = '' }
    try {
        $active = @((Invoke-RestMethod -Headers $h "$arm$rgId/providers/Microsoft.Resources/deployments?api-version=2021-04-01").value |
            Where-Object { $_.name -notmatch 'Failure-Anomalies|PolicyDeployment' -and
                ($_.properties.provisioningState -in 'Running', 'Accepted', 'Deploying', 'Canceling' -or ([datetime]$_.properties.timestamp).ToUniversalTime() -gt $using:since) })
        if ($active.Count) { $out.Result = "skipped: active $($active[0].name) $($active[0].properties.provisioningState)"; return [pscustomobject]$out }

        $app = Invoke-RestMethod -Headers $h "$arm$($_.id)?api-version=2024-03-01"
        $app.properties.template.containers[0].image = $using:Image
        $body = @{ properties = @{ template = $app.properties.template } } | ConvertTo-Json -Depth 30
        for ($i = 1; $i -le 4; $i++) {
            try { Invoke-RestMethod -Method Patch -Headers $h -ContentType 'application/json' -Body $body "$arm$($_.id)?api-version=2024-03-01" | Out-Null; break }
            catch { if ($i -eq 4) { throw }; Start-Sleep (10 * $i) }
        }
        $s = ''
        for ($i = 0; $i -lt 40; $i++) {
            Start-Sleep 15
            $s = (Invoke-RestMethod -Headers $h "$arm$($_.id)?api-version=2024-03-01").properties.provisioningState
            if ($s -notin 'InProgress', 'Updating') { break }
        }

        for ($i = 1; $i -le 2 -and $out.Health -ne '200'; $i++) {
            $out.Health = try { [string](Invoke-WebRequest "https://$($_.fqdn)/healthz" -TimeoutSec 150 -SkipHttpErrorCheck).StatusCode } catch { 'timeout' }
        }
        if ($s -ne 'Succeeded' -or $out.Health -ne '200') { throw "Patched but unhealthy: $s healthz $($out.Health)" }
        $rg = Invoke-RestMethod -Headers $h "$arm$($rgId)?api-version=2021-04-01"
        $fixed = @(if ($rg.PSObject.Properties['tags'] -and $rg.tags -and $rg.tags.PSObject.Properties['DoctorFixed']) { $rg.tags.DoctorFixed -split ',' })
        if ($fixed -notcontains 'mcp-image') {
            $tb = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = (@($fixed) + 'mcp-image') -join ',' } } } | ConvertTo-Json -Depth 5
            Invoke-RestMethod -Method Patch -Headers $h -ContentType 'application/json' -Body $tb "$arm$rgId/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" | Out-Null
        }

        $out.Result = 'fixed'
    }
    catch { $out.Result = "error: $($_.Exception.Message)" }
    [pscustomobject]$out
}
Write-Host "Fixing $($todo.Count) at-risk labs, $ThrottleLimit at a time; progress every $ProgressSeconds s (also $OutDir\progress.json)"
$results = Watch-DoctorJob -Job $job -Total $todo.Count -Label 'mcp-image' -IntervalSeconds $ProgressSeconds -ProgressFile (Join-Path $OutDir 'progress.json')
$results | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $OutDir 'fix.json')
$results | Where-Object Result -ne 'fixed' | Sort-Object Rg | ForEach-Object { Write-Host "  $($_.Rg): $($_.Result)" }
if (@($results | Where-Object Result -eq 'fixed').Count -ne $todo.Count) { throw 'MCP repairs were not all verified healthy.' }

# 3. Re-detect. Resource Graph lags ARM by a minute or two.
Start-Sleep 90
$after = @(Get-McpState)
Show-McpState $after 'after'
$after | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $OutDir 'after.json')
if ($ProbeHealth) { Test-McpHealth $after | ConvertTo-Json | Set-Content (Join-Path $OutDir 'health-after.json') }
Write-Host "Report: $OutDir"
