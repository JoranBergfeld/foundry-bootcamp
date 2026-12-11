# Replaces a lab's AI Search service that ended in provisioningState 'failed'. It can't recover in place: a
# bootcamp-core resubmit hangs on it for hours with "An internal error has occurred".
# Deleting it does not free the name. PUT keeps returning ServiceNameUnavailable for at least 10 minutes. So this
# script, per lab:
#   1. cancels bootcamp-core if it is still Running;
#   2. deletes the failed (empty) Search service;
#   3. creates a serverless replacement named <old name>r1 (deploy-lab.ps1 reuses the single Search service in the group).
# Then run fix-lab-rerun.ps1 on the same groups to finish core, lab3, lab4 and lab5 and save the credentials.
param(
    [string[]]$ResourceGroup,
    [switch]$Fix,
    [int]$ThrottleLimit = 12
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$filter = if ($ResourceGroup) { "and tolower(resourceGroup) in ($(($ResourceGroup | ForEach-Object { "'$($_.ToLowerInvariant())'" }) -join ','))" } else { '' }
$query = "resources | where type =~ 'microsoft.search/searchservices' and resourceGroup startswith 'rg-labuser-' $filter | extend ps = tostring(properties.provisioningState) | where ps =~ 'failed' | project resourceGroup, name, subscriptionId, location, sku = tostring(sku.name) | order by resourceGroup asc"
$failed = @((az graph query -q $query --first 1000 -o json | ConvertFrom-Json).data)
# One line per lab on the information stream, so doctor.ps1 (named-labs adapter) can read it from a job.
foreach ($f in $failed) { Write-Host "  $($f.resourceGroup): $($f.name) failed ($($f.location), $($f.sku), $($f.subscriptionId))" }
Write-Host "$($failed.Count) failed Search services."
if (-not $Fix -or -not $failed.Count) { if (-not $Fix) { Write-Host 'Detect only. Rerun with -Fix to cancel, delete and replace.' }; return }

$token = az account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv
$results = $failed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $s = $_; $h = @{ Authorization = "Bearer $using:token" }
    $rg = "https://management.azure.com/subscriptions/$($s.subscriptionId)/resourceGroups/$($s.resourceGroup)"
    $api = 'api-version=2026-11-01'
    function Call($m, $u, $b) {
        $p = @{ Method = $m; Uri = $u; Headers = $h; SkipHttpErrorCheck = $true; StatusCodeVariable = 'sc' }
        if ($b) { $p.Body = ($b | ConvertTo-Json -Depth 5 -Compress); $p.ContentType = 'application/json' }
        $r = Invoke-RestMethod @p; [pscustomobject]@{ S = [int]$sc; J = $r }
    }
    $step = 'cancel'
    try {
        $core = Call GET "$rg/providers/Microsoft.Resources/deployments/bootcamp-core?api-version=2021-04-01"
        if ($core.S -eq 200 -and $core.J.properties.provisioningState -eq 'Running') {
            $null = Call POST "$rg/providers/Microsoft.Resources/deployments/bootcamp-core/cancel?api-version=2021-04-01"
            for ($i = 0; $i -lt 60; $i++) {
                Start-Sleep 5
                if ((Call GET "$rg/providers/Microsoft.Resources/deployments/bootcamp-core?api-version=2021-04-01").J.properties.provisioningState -notin 'Running', 'Canceling') { break }
            }
        }
        $step = 'delete'
        $d = Call DELETE "$rg/providers/Microsoft.Search/searchServices/$($s.name)?$api"
        if ($d.S -notin 200, 202, 204, 404) { throw "delete HTTP $($d.S) $($d.J | ConvertTo-Json -Compress -Depth 5)" }
        $step = 'create'
        $body = @{ location = $s.location; sku = @{ name = 'serverless' }; identity = @{ type = 'SystemAssigned' }
            properties = @{ disableLocalAuth = $true; publicNetworkAccess = 'Enabled'; semanticSearch = 'free' } }
        # A create that fails with an internal error locks its name too (ServiceNameUnavailable), so try the next one.
        $state = ''; $new = ''; $errs = @()
        foreach ($n in 'r1', 'r2', 'r3') {
            $new = "$($s.name)$n"
            $c = Call PUT "$rg/providers/Microsoft.Search/searchServices/${new}?$api" $body
            if ($c.S -notin 200, 201, 202) { $errs += "$n HTTP $($c.S) $($c.J.error.code)"; Start-Sleep 10; continue }
            for ($i = 0; $i -lt 40; $i++) {
                Start-Sleep 15
                $state = (Call GET "$rg/providers/Microsoft.Search/searchServices/${new}?$api").J.properties.provisioningState
                if ($state -in 'succeeded', 'failed') { break }
            }
            if ($state -eq 'succeeded') { break }
            $null = Call DELETE "$rg/providers/Microsoft.Search/searchServices/${new}?$api"
            $errs += "$n $state"
        }
        if ($state -ne 'succeeded') { throw ($errs -join '; ') }
        [pscustomobject]@{ ResourceGroup = $s.resourceGroup; Old = $s.name; New = $new; Status = $state; Error = '' }
    } catch {
        [pscustomobject]@{ ResourceGroup = $s.resourceGroup; Old = $s.name; New = ''; Status = "failed at $step"; Error = "$_" }
    }
}
$results | Sort-Object ResourceGroup | Format-Table -AutoSize -Wrap | Out-Host
$ok = @($results | Where-Object Status -eq 'succeeded')
Write-Host "$($ok.Count)/$($failed.Count) replaced. Next: fix-lab-rerun.ps1 -Fix -ResourceGroup $(($ok.ResourceGroup | Sort-Object) -join ', ')"
