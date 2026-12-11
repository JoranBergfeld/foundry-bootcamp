<#
.SYNOPSIS
    Moves every lab's mcp-time container app off Docker Hub onto the MCR mirror.
.DESCRIPTION
    foundry-core.bicep runs mcp-time on python:3.12.12-slim from Docker Hub with minReplicas 0,
    so every cold start pulls the image again. Docker Hub's anonymous pull limit (HTTP 429) then
    leaves the revision in ImagePullBackOff and /healthz unreachable.
    The fix only changes the image to $Image (MCR has no rate limit); the app keeps its
    command, env, probes and scale. Without -Fix it only reports.
    Labs whose resource group had a deployment in the last -SkipActiveMinutes are skipped,
    so the doctor doesn't race someone else's bootcamp-core rerun.
#>
[CmdletBinding()]
param(
    [switch]$Fix,
    [string[]]$ResourceGroup,
    [string]$Image = 'mcr.microsoft.com/mirror/docker/library/python:3.11-slim',
    [int]$ThrottleLimit = 10,
    [int]$SkipActiveMinutes = 60
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$token = az account get-access-token --query accessToken -o tsv
if (-not $token) { throw 'az login first.' }

$kql = "resources | where type =~ 'microsoft.app/containerapps' and resourceGroup startswith 'rg-labuser-' and name startswith 'mcp-time' | project id, name, resourceGroup, subscriptionId, img=tostring(properties.template.containers[0].image), fqdn=tostring(properties.configuration.ingress.fqdn)"
$apps = @((az graph query -q $kql --first 1000 -o json | ConvertFrom-Json).data)
if ($ResourceGroup) { $apps = @($apps | Where-Object { $ResourceGroup -contains $_.resourceGroup }) }
$todo = @($apps | Where-Object img -ne $Image)
Write-Host "mcp-time apps: $($apps.Count); on $Image already: $($apps.Count - $todo.Count); to change: $($todo.Count)"
if (-not $Fix) { $todo | Group-Object img | ForEach-Object { Write-Host "  $($_.Count)  $($_.Name)" }; return }

$since = (Get-Date).ToUniversalTime().AddMinutes(-$SkipActiveMinutes)
$results = $todo | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $h = @{ Authorization = "Bearer $using:token" }
    $arm = 'https://management.azure.com'
    $rgId = "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)"
    $out = [ordered]@{ Rg = $_.resourceGroup; App = $_.name; Result = ''; Health = '' }
    try {
        $recent = @((Invoke-RestMethod -Headers $h "$arm$rgId/providers/Microsoft.Resources/deployments?api-version=2021-04-01").value |
            Where-Object { $_.name -notmatch 'Failure-Anomalies|PolicyDeployment' -and ([datetime]$_.properties.timestamp).ToUniversalTime() -gt $using:since })
        if ($recent.Count -gt 0) { $out.Result = "skipped: active ($($recent[0].name) $($recent[0].properties.provisioningState))"; return [pscustomobject]$out }

        $app = Invoke-RestMethod -Headers $h "$arm$($_.id)?api-version=2024-03-01"
        $app.properties.template.containers[0].image = $using:Image
        $body = @{ properties = @{ template = $app.properties.template } } | ConvertTo-Json -Depth 30
        for ($i = 1; $i -le 4; $i++) {
            try { Invoke-RestMethod -Method Patch -Headers $h -ContentType 'application/json' -Body $body "$arm$($_.id)?api-version=2024-03-01" | Out-Null; break }
            catch { if ($i -eq 4) { throw }; Start-Sleep (10 * $i) }
        }
        for ($i = 0; $i -lt 40; $i++) {
            Start-Sleep 15
            $s = (Invoke-RestMethod -Headers $h "$arm$($_.id)?api-version=2024-03-01").properties.provisioningState
            if ($s -notin 'InProgress', 'Updating') { break }
        }
        $out.Result = "patched ($s)"

        $rg = Invoke-RestMethod -Headers $h "$arm$($rgId)?api-version=2021-04-01"
        $tags = @{}
        if ($rg.PSObject.Properties['tags'] -and $rg.tags) { $rg.tags.PSObject.Properties | ForEach-Object { $tags[$_.Name] = $_.Value } }
        $fixed = @(if ($tags['DoctorFixed']) { $tags['DoctorFixed'] -split ',' })
        if ($fixed -notcontains 'mcp-image') {
            $tags['DoctorFixed'] = (@($fixed) + 'mcp-image') -join ','
            $tb = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $tags['DoctorFixed'] } } } | ConvertTo-Json -Depth 5
            Invoke-RestMethod -Method Patch -Headers $h -ContentType 'application/json' -Body $tb "$arm$rgId/providers/Microsoft.Resources/tags/default?api-version=2021-04-01" | Out-Null
        }

        try { $out.Health = [string](Invoke-WebRequest "https://$($_.fqdn)/healthz" -TimeoutSec 180 -SkipHttpErrorCheck).StatusCode }
        catch { $out.Health = $_.Exception.Message }
    }
    catch { $out.Result = "error: $($_.Exception.Message)" }
    [pscustomobject]$out
}

$report = Join-Path $env:TEMP "bootcamp-doctor-mcp-image-$(Get-Date -Format yyyyMMdd-HHmmss).json"
$results | ConvertTo-Json -Depth 5 | Set-Content $report
$results | Group-Object { ($_.Result -replace ':.*', '') + ' / healthz ' + $_.Health } | Sort-Object Count -Descending |
    ForEach-Object { Write-Host ("{0,5}  {1}" -f $_.Count, $_.Name) }
$results | Where-Object { $_.Result -like 'error*' -or ($_.Result -like 'patched*' -and $_.Health -ne '200') } |
    ForEach-Object { Write-Host "  $($_.Rg): $($_.Result) healthz=$($_.Health)" }
Write-Host "Report: $report"
