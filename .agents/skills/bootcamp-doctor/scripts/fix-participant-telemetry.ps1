# Bootcamp doctor, participant telemetry (#81): makes portal trace annotations work on labs deployed before PR #82.
# Saving a trace annotation in the Foundry portal is a telemetry write into the lab's Application Insights. It needs both:
# - Monitoring Metrics Publisher for the participant (resource-group Owner carries no data actions);
# - local auth enabled on the component (DisableLocalAuth: false), as foundry-core.bicep sets since PR #82.
# Participants are the User principals with Owner directly on rg-labuser-*.
# Assignment names reproduce bicep's guid(insights.id, participantId, roleDefinitionId), as in PR #82.
# Without -Fix it only reports.
param(
    [switch]$Fix,

    # Limit to these participant resource groups, for example rg-labuser-0115.
    [string[]]$ResourceGroup,

    [ValidateRange(1, 128)]
    [int]$ThrottleLimit = 48
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$roleId = '3913510d-42f4-4e42-8a64-420c390055eb'
$ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
$tagValue = 'annotations-81'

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

# ARM/bicep guid(): UUID v5 over the '-'-joined arguments with ARM's fixed namespace.
$armGuidText = {
    param([string[]]$Parts)
    $nb = ([Guid]'11fb06fb-712d-4ddd-98c7-e71bbd588830').ToByteArray()
    [Array]::Reverse($nb, 0, 4); [Array]::Reverse($nb, 4, 2); [Array]::Reverse($nb, 6, 2)
    $h = [Security.Cryptography.SHA1]::Create().ComputeHash($nb + [Text.Encoding]::UTF8.GetBytes(($Parts -join '-')))[0..15]
    $h[6] = ($h[6] -band 0x0F) -bor 0x50; $h[8] = ($h[8] -band 0x3F) -bor 0x80
    [Array]::Reverse($h, 0, 4); [Array]::Reverse($h, 4, 2); [Array]::Reverse($h, 6, 2)
    ([Guid]::new([byte[]]$h)).ToString()
}.ToString()

# --- Discover every Foundry bootcamp lab's Application Insights (appi-<suffix> next to foundry-bootcamp-<suffix>).
$labs = [Collections.Generic.List[object]]::new()
$skip = $null
do {
    $options = @{ resultFormat = 'objectArray'; '$top' = 1000 }
    if ($skip) { $options['$skipToken'] = $skip }
    $query = "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | project subscriptionId, resourceGroup, suffix = replace_string(name, 'foundry-bootcamp-', '')"
    $body = @{ query = $query; options = $options } | ConvertTo-Json -Depth 4
    $r = Invoke-Arm -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Body $body -Token $token
    if ($r.Status -ne 200) { throw "Resource Graph query failed: HTTP $($r.Status) $($r.Content)" }
    $json = $r.Content | ConvertFrom-Json
    $json.data | ForEach-Object { $labs.Add($_) }
    $skip = if ($json.PSObject.Properties['$skipToken']) { $json.'$skipToken' } else { $null }
} while ($skip)
if ($ResourceGroup) { $labs = @($labs | Where-Object { $_.resourceGroup -in $ResourceGroup }) }
Write-Step "Foundry labs: $($labs.Count)."

# --- Per lab: find the participant (User Owner on the RG), then check and grant the role on the App Insights component.
$results = @($labs | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
    ${function:Get-ArmGuid} = [scriptblock]::Create($using:armGuidText)
    $rg = "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)"
    $insightsId = "$rg/providers/Microsoft.Insights/components/appi-$($_.suffix)"
    $roleDef = "/subscriptions/$($_.subscriptionId)/providers/Microsoft.Authorization/roleDefinitions/$($using:roleId)"
    $result = [pscustomobject]@{ Lab = $_.resourceGroup; Rg = $rg; Missing = @(); Granted = 0; LocalAuthDisabled = $false; LocalAuthEnabled = $false; Errors = @() }

    # Local auth: a PUT writes back only the writable properties, so retention, ingestion and network settings are kept.
    $c = Invoke-Arm -Method GET -Path "$($insightsId)?api-version=2020-02-02" -Token $using:token
    if ($c.Status -ne 200) { $result.Errors = @("appi-$($_.suffix): HTTP $($c.Status)"); return $result }
    $component = $c.Content | ConvertFrom-Json -AsHashtable
    $result.LocalAuthDisabled = [bool]$component['properties']['DisableLocalAuth']
    if ($using:Fix -and $result.LocalAuthDisabled) {
        $writable = @('Application_Type', 'Flow_Type', 'Request_Source', 'WorkspaceResourceId', 'RetentionInDays', 'SamplingPercentage',
            'DisableIpMasking', 'IngestionMode', 'publicNetworkAccessForIngestion', 'publicNetworkAccessForQuery', 'ForceCustomerStorageForProfiler')
        $properties = @{}
        foreach ($k in $writable) { if ($component['properties'].ContainsKey($k) -and $null -ne $component['properties'][$k]) { $properties[$k] = $component['properties'][$k] } }
        $properties['DisableLocalAuth'] = $false
        $update = @{ location = $component['location']; kind = $component['kind']; properties = $properties }
        if ($component['tags']) { $update['tags'] = $component['tags'] }
        $u = Invoke-Arm -Method PUT -Path "$($insightsId)?api-version=2020-02-02" -Body ($update | ConvertTo-Json -Depth 6 -Compress) -Token $using:token
        if ($u.Status -in @(200, 201)) { $result.LocalAuthEnabled = $true } else { $result.Errors += "local auth: HTTP $($u.Status) $($u.Content)" }
    }

    $r = Invoke-Arm -Method GET -Path "$rg/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()" -Token $using:token
    if ($r.Status -ne 200) { $result.Errors = @("resource group roles: HTTP $($r.Status)"); return $result }
    $participants = @(($r.Content | ConvertFrom-Json).value | Where-Object {
        $_.properties.scope -eq $rg -and $_.properties.principalType -eq 'User' -and ($_.properties.roleDefinitionId -split '/')[-1] -eq $using:ownerRoleId
    } | ForEach-Object { $_.properties.principalId } | Sort-Object -Unique)
    if (-not $participants) { $result.Errors = @('no participant (User Owner on the resource group)'); return $result }

    $r = Invoke-Arm -Method GET -Path "$insightsId/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" -Token $using:token
    if ($r.Status -ne 200) { $result.Errors = @("appi-$($_.suffix): HTTP $($r.Status)"); return $result }
    # Include inherited grants: the role at resource-group scope also covers the component.
    $have = @(($r.Content | ConvertFrom-Json).value | Where-Object { ($_.properties.roleDefinitionId -split '/')[-1] -eq $using:roleId } | ForEach-Object { $_.properties.principalId })
    $result.Missing = @($participants | Where-Object { $_ -notin $have })

    if ($using:Fix) {
        foreach ($p in $result.Missing) {
            $name = Get-ArmGuid @($insightsId, $p, $roleDef)
            $body = @{ properties = @{ roleDefinitionId = $roleDef; principalId = $p; principalType = 'User' } } | ConvertTo-Json -Compress
            $g = Invoke-Arm -Method PUT -Path "$insightsId/providers/Microsoft.Authorization/roleAssignments/${name}?api-version=2022-04-01" -Body $body -Token $using:token
            if ($g.Status -in @(200, 201) -or $g.Content -match 'RoleAssignmentExists') { $result.Granted++ } else { $result.Errors += "${p}: HTTP $($g.Status) $($g.Content)" }
        }
    }
    $result
})

$broken = @($results | Where-Object { $_.Missing.Count -gt 0 })
Write-Step "Participants missing Monitoring Metrics Publisher on their lab's Application Insights: $($broken.Count) of $($results.Count) labs."
Write-Step "Application Insights with local auth disabled: $(@($results | Where-Object LocalAuthDisabled).Count) of $($results.Count) labs."
foreach ($e in $results | Where-Object { $_.Errors.Count -gt 0 }) { $e.Errors | ForEach-Object { Write-Warning "$($e.Lab): $_" } }
if (-not $Fix) { Write-Step 'Report only. Rerun with -Fix to grant the roles and enable local auth.'; return }

$fixed = @($results | Where-Object { $_.Granted -gt 0 -or $_.LocalAuthEnabled } | ForEach-Object Rg | Sort-Object -Unique)
$tagged = @($fixed | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    ${function:Invoke-Arm} = [scriptblock]::Create($using:invokeArmText)
    $path = "$_/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
    $current = Invoke-Arm -Method GET -Path $path -Token $using:token
    $existing = ''
    if ($current.Status -eq 200) { $tags = ($current.Content | ConvertFrom-Json).properties.tags; if ($tags -and $tags.PSObject.Properties['DoctorFixed']) { $existing = $tags.DoctorFixed } }
    $value = (@($existing -split ',' | Where-Object { $_ }) + $using:tagValue | Select-Object -Unique) -join ','
    $body = @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } | ConvertTo-Json -Depth 4 -Compress
    (Invoke-Arm -Method PATCH -Path $path -Body $body -Token $using:token).Status
})
Write-Step "Granted $(($results | Measure-Object Granted -Sum).Sum) assignments; enabled local auth on $(@($results | Where-Object LocalAuthEnabled).Count) components; tagged $(@($tagged | Where-Object { $_ -eq 200 }).Count) resource groups DoctorFixed=$tagValue. Rerun without -Fix to verify."
