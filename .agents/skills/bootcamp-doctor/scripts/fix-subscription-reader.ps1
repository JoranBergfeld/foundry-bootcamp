# Bootcamp doctor, subscription Reader: removes the direct subscription-scope Reader that MicroHack grants each
# participant. deploy-lab.ps1 removes it at hook entry ('resourcegroup' mode), but MicroHack can (re)grant it after
# the hook ran, leaving the event inconsistent. Only Foundry bootcamp participants on their own lab subscription are
# touched; access inherited from groups or management groups, and other bootcamps' users, are left alone.
# Without -Fix it only reports.
param(
    [switch]$Fix,

    # Limit to these participant resource groups, for example rg-labuser-0075.
    [string[]]$ResourceGroup,

    [ValidateRange(1, 64)]
    [int]$ThrottleLimit = 24
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
$readerRoleId = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
$tagValue = 'subscription-reader'

function Write-Step([string]$Message) { Write-Host "[doctor] $Message" -ForegroundColor Cyan }

$token = (az account get-access-token --resource https://management.azure.com/ -o json | ConvertFrom-Json).accessToken
if (-not $token) { throw 'az CLI returned no token. Run az login.' }

# Plain REST so it runs in parallel runspaces; retries throttling and server errors.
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

# --- Discover Foundry labs (resources are current in Resource Graph; role assignments are not, so those come from ARM).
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
$subscriptions = @($labs | ForEach-Object subscriptionId | Sort-Object -Unique)
Write-Step "Foundry labs: $(@($labs).Count) in $($subscriptions.Count) subscriptions."

function Get-Findings {
    $assignments = @($subscriptions | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
        ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
        $path = "/subscriptions/$_/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01"
        while ($path) {
            $r = Invoke-Arm -Method GET -Path $path -Token $using:token
            if ($r.Status -ne 200) { throw "Listing role assignments of $_ failed: HTTP $($r.Status) $($r.Content)" }
            $page = $r.Content | ConvertFrom-Json
            $page.value | Where-Object { $_.properties.principalType -eq 'User' } | ForEach-Object {
                [pscustomobject]@{ Id = $_.id; Principal = $_.properties.principalId; Role = ($_.properties.roleDefinitionId -split '/')[-1]; Scope = $_.properties.scope.ToLower() }
            }
            $path = if ($page.PSObject.Properties['nextLink'] -and $page.nextLink) { $page.nextLink -replace '^https://management\.azure\.com', '' } else { $null }
        }
    })
    $findings = foreach ($lab in $labs) {
        $subScope = "/subscriptions/$($lab.subscriptionId)".ToLower()
        $rgScope = "$subScope/resourcegroups/$($lab.resourceGroup)".ToLower()
        $participants = @($assignments | Where-Object { $_.Scope -eq $rgScope -and $_.Role -eq $ownerRoleId } | ForEach-Object Principal)
        foreach ($a in @($assignments | Where-Object { $_.Scope -eq $subScope -and $_.Role -eq $readerRoleId -and $_.Principal -in $participants })) {
            [pscustomobject]@{ SubscriptionId = $lab.subscriptionId; ResourceGroup = $lab.resourceGroup; Principal = $a.Principal; AssignmentId = $a.Id }
        }
    }
    @($findings)
}

$findings = @(Get-Findings)
Write-Step "Before: $($findings.Count) Foundry participants hold a direct subscription Reader on their lab subscription."
if (-not $Fix -or $findings.Count -eq 0) {
    $findings | Sort-Object ResourceGroup | ForEach-Object { Write-Host "  $($_.ResourceGroup) ($($_.SubscriptionId))" }
    if (-not $Fix) { Write-Step 'Report only. Rerun with -Fix to remove them.' }
    return
}

Write-Step "Removing $($findings.Count) assignments with $ThrottleLimit in parallel..."
$results = @($findings | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
    $r = Invoke-Arm -Method DELETE -Path "$($_.AssignmentId)?api-version=2022-04-01" -Token $using:token
    [pscustomobject]@{ Finding = $_; Status = $r.Status; Content = $r.Content }
})
foreach ($f in $results | Where-Object { $_.Status -notin @(200, 204) }) { Write-Warning "$($f.Finding.ResourceGroup): HTTP $($f.Status) $($f.Content)" }

# Track what the doctor repaired: tag DoctorFixed=<fix>, appended to earlier fixes.
$removed = @($results | Where-Object { $_.Status -in @(200, 204) } | ForEach-Object { "/subscriptions/$($_.Finding.SubscriptionId)/resourceGroups/$($_.Finding.ResourceGroup)" } | Sort-Object -Unique)
$tagged = @($removed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
    $path = "$_/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
    $current = Invoke-Arm -Method GET -Path $path -Token $using:token
    $existing = ''
    if ($current.Status -eq 200) { $tags = ($current.Content | ConvertFrom-Json).properties.tags; if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { $existing = $tags.DoctorFixed } }
    $value = (@($existing -split ',' | Where-Object { $_ }) + $using:tagValue | Sort-Object -Unique) -join ','
    $body = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 4 -Compress
    (Invoke-Arm -Method PATCH -Path $path -Body $body -Token $using:token).Status
})
Write-Step "Removed $($removed.Count); tagged $(@($tagged | Where-Object { $_ -eq 200 }).Count) resource groups DoctorFixed=$tagValue."

$after = @(Get-Findings)
Write-Step "After: $($after.Count) Foundry participants hold a direct subscription Reader on their lab subscription."
