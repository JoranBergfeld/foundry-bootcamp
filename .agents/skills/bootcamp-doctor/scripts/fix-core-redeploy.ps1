# Bootcamp doctor, core redeploy: resubmits a lab's failed bootcamp-core deployment with the template and parameters
# it was originally deployed with (exported from ARM), incrementally. Fixes transient ARM failures such as
# "The response for resource had empty or invalid content" on a project, which leave models, projects, connections
# and policies missing. Labs whose bootcamp-core is still running are left alone. This does not rerun the rest of
# deploy-lab.ps1 (lab3 evaluations, lab4, lab5). Without -Fix it only reports.
param(
    [switch]$Fix,

    # Limit to these participant resource groups, for example rg-labuser-0533.
    [string[]]$ResourceGroup,

    [ValidateRange(1, 32)]
    [int]$ThrottleLimit = 12,

    [int]$TimeoutMinutes = 45
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$deploymentName = 'bootcamp-core'
$api = 'api-version=2021-04-01'
$tagValue = 'core'

function Write-Step([string]$Message) { Write-Host "[doctor] $Message" -ForegroundColor Cyan }

$token = (az account get-access-token --resource https://management.azure.com/ -o json | ConvertFrom-Json).accessToken
if (-not $token) { throw 'az CLI returned no token. Run az login.' }

$invokeArmText = {
    param([string]$Method, [string]$Path, [string]$Body, [string]$Token)
    for ($attempt = 1; ; $attempt++) {
        try {
            $request = @{ Method = $Method; Uri = "https://management.azure.com$Path"; Headers = @{ Authorization = "Bearer $Token" }; SkipHttpErrorCheck = $true }
            if ($Body) { $request.Body = $Body; $request.ContentType = 'application/json' }
            $response = Invoke-WebRequest @request
            $status = [int]$response.StatusCode; $content = "$($response.Content)"
        } catch { $status = 0; $content = $_.Exception.Message }
        if (($status -in @(0, 408, 429) -or $status -ge 500) -and $attempt -lt 6) { Start-Sleep -Seconds (5 * $attempt); continue }
        return [pscustomobject]@{ Status = $status; Content = $content }
    }
}.ToString()
${function:Invoke-Arm} = [scriptblock]::Create($invokeArmText)

$labs = [Collections.Generic.List[object]]::new()
$skip = $null
do {
    $options = @{ resultFormat = 'objectArray'; '$top' = 1000 }
    if ($skip) { $options['$skipToken'] = $skip }
    $body = @{ query = "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | distinct subscriptionId, resourceGroup"; options = $options } | ConvertTo-Json -Depth 4
    $r = Invoke-Arm -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Body $body -Token $token
    if ($r.Status -ne 200) { throw "Resource Graph query failed: HTTP $($r.Status) $($r.Content)" }
    $json = $r.Content | ConvertFrom-Json
    $json.data | ForEach-Object { $labs.Add($_) }
    $skip = if ($json.PSObject.Properties['$skipToken']) { $json.'$skipToken' } else { $null }
} while ($skip)
if ($ResourceGroup) { $labs = @($labs | Where-Object { $_.resourceGroup -in $ResourceGroup }) }
Write-Step "Foundry labs: $(@($labs).Count)."

function Get-CoreState {
    @($labs | ForEach-Object -ThrottleLimit 24 -Parallel {
        ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
        $path = "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)/providers/Microsoft.Resources/deployments/$($using:deploymentName)"
        $r = Invoke-Arm -Method GET -Path "$path`?$($using:api)" -Token $using:token
        $state = if ($r.Status -eq 200) { ($r.Content | ConvertFrom-Json).properties.provisioningState } else { "HTTP $($r.Status)" }
        [pscustomobject]@{ SubscriptionId = $_.subscriptionId; ResourceGroup = $_.resourceGroup; Path = $path; State = $state }
    })
}

$before = Get-CoreState
$failed = @($before | Where-Object State -in @('Failed', 'Canceled'))
$before | Group-Object State | Sort-Object Name | ForEach-Object { Write-Step "Before: $($_.Count) labs with $deploymentName $($_.Name)." }
if (-not $Fix -or $failed.Count -eq 0) {
    $failed | Sort-Object ResourceGroup | ForEach-Object { Write-Host "  $($_.ResourceGroup) ($($_.State))" }
    if (-not $Fix) { Write-Step 'Report only. Rerun with -Fix to resubmit them.' }
    return
}

Write-Step "Resubmitting $($failed.Count) deployments with $ThrottleLimit in parallel..."
$submitted = @($failed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
    $api = $using:api
    $current = Invoke-Arm -Method GET -Path "$($_.Path)?$api" -Token $using:token
    $export = Invoke-Arm -Method POST -Path "$($_.Path)/exportTemplate?$api" -Token $using:token
    if ($current.Status -ne 200 -or $export.Status -ne 200) { return [pscustomobject]@{ Lab = $_; Status = "export HTTP $($export.Status)"; Content = $export.Content } }
    $parameters = [ordered]@{}
    $p = ($current.Content | ConvertFrom-Json).properties.parameters
    if ($p) { $p.PSObject.Properties | ForEach-Object { $parameters[$_.Name] = @{ value = $_.Value.value } } }
    $body = @{ properties = @{ mode = 'Incremental'; template = ($export.Content | ConvertFrom-Json).template; parameters = $parameters } } | ConvertTo-Json -Depth 100 -Compress
    $put = Invoke-Arm -Method PUT -Path "$($_.Path)?$api" -Body $body -Token $using:token
    # 409 DeploymentActive on a retried PUT means ARM already accepted the first one.
    [pscustomobject]@{ Lab = $_; Status = $put.Status; Content = $put.Content }
})
foreach ($s in $submitted | Where-Object { $_.Status -notin @(200, 201, 409) }) { Write-Warning "$($s.Lab.ResourceGroup): $($s.Status) $($s.Content)" }

$targets = @($submitted | Where-Object { $_.Status -in @(200, 201, 409) } | ForEach-Object Lab)
$deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
do {
    Start-Sleep -Seconds 30
    $labs = $targets | ForEach-Object { [pscustomobject]@{ subscriptionId = $_.SubscriptionId; resourceGroup = $_.ResourceGroup } }
    $now = Get-CoreState
    $running = @($now | Where-Object State -notin @('Succeeded', 'Failed', 'Canceled'))
    Write-Step "$(@($now | Where-Object State -eq 'Succeeded').Count) succeeded, $(@($now | Where-Object State -in @('Failed', 'Canceled')).Count) failed, $($running.Count) running."
} while ($running.Count -and [DateTime]::UtcNow -lt $deadline)

$fixed = @($now | Where-Object State -eq 'Succeeded')
$now | Where-Object State -ne 'Succeeded' | ForEach-Object { Write-Warning "$($_.ResourceGroup): $deploymentName $($_.State)" }
$tagged = @($fixed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
    $path = "/subscriptions/$($_.SubscriptionId)/resourceGroups/$($_.ResourceGroup)/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
    $current = Invoke-Arm -Method GET -Path $path -Token $using:token
    $existing = ''
    if ($current.Status -eq 200) { $tags = ($current.Content | ConvertFrom-Json).properties.tags; if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { $existing = $tags.DoctorFixed } }
    $value = (@($existing -split ',' | Where-Object { $_ }) + $using:tagValue | Sort-Object -Unique) -join ','
    $body = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 4 -Compress
    (Invoke-Arm -Method PATCH -Path $path -Body $body -Token $using:token).Status
})
Write-Step "Fixed $($fixed.Count) of $($failed.Count); tagged $(@($tagged | Where-Object { $_ -eq 200 }).Count) resource groups DoctorFixed=$tagValue. Rerun check-labs.ps1 for these labs."
