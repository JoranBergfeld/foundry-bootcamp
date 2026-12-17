# Bootcamp doctor, core redeploy: resubmits a lab's failed bootcamp-core deployment with the template and parameters
# it was originally deployed with (exported from ARM), incrementally. Fixes transient ARM failures such as
# "The response for resource had empty or invalid content" on a project, which leave models, projects, connections
# and policies missing. Labs whose bootcamp-core is still running are left alone. This does not rerun the rest of
# deploy-lab.ps1 (lab3 evaluations, lab4, lab5). Without -Fix it only reports.
param(
    [string]$ManagementGroup,
    [switch]$Fix,

    # Limit to these participant resource groups, for example rg-labuser-0533.
    [string[]]$ResourceGroup,

    [ValidateRange(1, 32)]
    [int]$ThrottleLimit = 12,

    [int]$TimeoutMinutes = 45
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$deploymentName = 'bootcamp-core'
$api = 'api-version=2021-04-01'
$tagValue = 'core'

function Write-Step([string]$Message) { Write-Host "[doctor] $Message" -ForegroundColor Cyan }

Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
$doctor = Get-DoctorShare
$null = Get-DoctorToken arm

$labs = (Get-DoctorLabScope -ManagementGroup $ManagementGroup -ResourceGroup $ResourceGroup -Fix:$Fix).Labs
Write-Step "Foundry labs: $(@($labs).Count)."

function Get-CoreState {
    @($labs | ForEach-Object -ThrottleLimit 24 -Parallel {
        $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
        $path = "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)/providers/Microsoft.Resources/deployments/$($using:deploymentName)"
        $r = Invoke-DoctorArm -Method GET "$path`?$($using:api)"
        $state = if ($r.Status -eq 200) { ($r.Content | ConvertFrom-Json).properties.provisioningState } else { "HTTP $($r.Status)" }
        [pscustomobject]@{ SubscriptionId = $_.subscriptionId; ResourceGroup = $_.resourceGroup; Path = $path; State = $state }
    })
}

$before = Get-CoreState
$before | Where-Object State -notin 'Succeeded','Failed','Canceled' | ForEach-Object { Write-Warning "$($_.ResourceGroup): $deploymentName $($_.State)" }
$failed = @($before | Where-Object State -in @('Failed', 'Canceled'))
$before | Group-Object State | Sort-Object Name | ForEach-Object { Write-Step "Before: $($_.Count) labs with $deploymentName $($_.Name)." }
if (-not $Fix -or $failed.Count -eq 0) {
    $failed | Sort-Object ResourceGroup | ForEach-Object { Write-Host "  $($_.ResourceGroup) ($($_.State))" }
    if (-not $Fix) { Write-Step 'Report only. Rerun with -Fix to resubmit them.' }
    return
}

Write-Step "Resubmitting $($failed.Count) deployments with $ThrottleLimit in parallel..."
$null = Get-DoctorToken arm
$submitted = @($failed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
    $api = $using:api
    $current = Invoke-DoctorArm -Method GET "$($_.Path)?$api"
    if ($current.Status -ne 200 -or $current.Json.properties.provisioningState -notin 'Failed','Canceled') { throw "Core state changed for $($_.ResourceGroup)" }
    $export = Invoke-DoctorArm -Method POST "$($_.Path)/exportTemplate?$api"
    if ($current.Status -ne 200 -or $export.Status -ne 200) { return [pscustomobject]@{ Lab = $_; Status = "export HTTP $($export.Status)"; Content = $export.Content } }
    $parameters = [ordered]@{}
    $p = ($current.Content | ConvertFrom-Json).properties.parameters
    if ($p) { $p.PSObject.Properties | ForEach-Object { $parameters[$_.Name] = @{ value = $_.Value.value } } }
    $body = @{ properties = @{ mode = 'Incremental'; template = ($export.Content | ConvertFrom-Json).template; parameters = $parameters } } | ConvertTo-Json -Depth 100 -Compress
    $put = Invoke-DoctorArm -Method PUT "$($_.Path)?$api" -Body $body
    # 409 DeploymentActive on a retried PUT means ARM already accepted the first one.
    [pscustomobject]@{ Lab = $_; Status = $put.Status; Content = $put.Content }
})
foreach ($s in $submitted | Where-Object { $_.Status -notin @(200, 201, 409) }) { Write-Warning "$($s.Lab.ResourceGroup): $($s.Status) $($s.Content)" }

$targets = @($submitted | Where-Object { $_.Status -in @(200, 201, 409) } | ForEach-Object Lab)
if ($targets.Count -ne $failed.Count) { throw 'Not all core deployments were accepted.' }
$deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
do {
    Start-Sleep -Seconds 30
    # The wait outlasts a token: refresh the shared cache once here rather than in every runspace.
    $null = Get-DoctorToken arm
    $labs = $targets | ForEach-Object { [pscustomobject]@{ subscriptionId = $_.SubscriptionId; resourceGroup = $_.ResourceGroup } }
    $now = Get-CoreState
    # HTTP 401/403 after a token refresh is an access problem, not a running deployment; don't wait on it.
    $running = @($now | Where-Object { $_.State -notin @('Succeeded', 'Failed', 'Canceled', 'HTTP 401', 'HTTP 403') })
    Write-Step "$(@($now | Where-Object State -eq 'Succeeded').Count) succeeded, $(@($now | Where-Object State -in @('Failed', 'Canceled')).Count) failed, $($running.Count) running."
} while ($running.Count -and [DateTime]::UtcNow -lt $deadline)

$fixed = @($now | Where-Object State -eq 'Succeeded')
if ($fixed.Count -ne $targets.Count) { throw 'Not all core deployments succeeded.' }
$now | Where-Object State -ne 'Succeeded' | ForEach-Object { Write-Warning "$($_.ResourceGroup): $deploymentName $($_.State)" }
$null = Get-DoctorToken arm
$tagged = @($fixed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
    $path = "/subscriptions/$($_.SubscriptionId)/resourceGroups/$($_.ResourceGroup)/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
    $current = Invoke-DoctorArm -Method GET $path
    $existing = ''
    if ($current.Status -eq 200) { $tags = ($current.Content | ConvertFrom-Json).properties.tags; if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { $existing = $tags.DoctorFixed } }
    $value = (@($existing -split ',' | Where-Object { $_ }) + $using:tagValue | Sort-Object -Unique) -join ','
    $body = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 4 -Compress
    (Invoke-DoctorArm -Method PATCH $path -Body $body).Status
})
Write-Step "Fixed $($fixed.Count) of $($failed.Count); tagged $(@($tagged | Where-Object { $_ -eq 200 }).Count) resource groups DoctorFixed=$tagValue. Rerun check-labs.ps1 for these labs."
