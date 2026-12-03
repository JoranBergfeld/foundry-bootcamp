Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\provisioning-http.ps1')

function Assert-LabScope([hashtable]$Config) {
    $context = Get-AzContext
    if (-not $context -or $context.Subscription.Id -ne $Config.AZURE_SUBSCRIPTION_ID -or
        $context.Tenant.Id -ne $Config.AZURE_TENANT_ID) {
        throw 'Lab5 requires the authenticated core subscription and tenant.'
    }
    $prefix = "/subscriptions/$($Config.AZURE_SUBSCRIPTION_ID)/resourceGroups/$($Config.AZURE_RESOURCE_GROUP)/"
    foreach ($name in @('AZURE_AI_PROJECT_RESOURCE_ID', 'AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID',
        'SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID')) {
        if (-not $Config[$name].StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Lab5 resource '$name' is outside the participant scope."
        }
    }
}

function Invoke-LabCli {
    param([string]$Command, [string[]]$Arguments, [switch]$AllowNotFound)
    $errorPath = [IO.Path]::GetTempFileName()
    try {
        $output = & $Command @Arguments 2> $errorPath
        if ($LASTEXITCODE -ne 0) {
            $errorText = ((Get-Content -LiteralPath $errorPath -Raw), ($output -join "`n")) -join "`n"
            if ($AllowNotFound -and $errorText -match '404|not.found|ResourceNotFound') { return $null }
            throw "$Command failed: $errorText"
        }
        return $output -join "`n"
    } finally { Remove-Item -LiteralPath $errorPath }
}

function Invoke-LabRequest {
    param([hashtable]$Config, [string]$Method, [string]$Uri, [object]$Definition,
        [hashtable]$Headers = @{}, [switch]$AllowMissing, [switch]$NoRetry)
    $target = [uri]$Uri
    if ($target.Scheme -ne 'https') { throw 'Lab5 requires HTTPS endpoints.' }
    $audience = switch -Regex ($target.Host) {
        '^management\.azure\.com$' { 'https://management.azure.com/'; break }
        '\.search\.windows\.net$' { 'https://search.azure.com/'; break }
        '\.services\.ai\.azure\.com$' { 'https://ai.azure.com/'; break }
        default { throw 'Only Azure management, Search and Foundry endpoints are accepted.' }
    }
    $options = @{
        Uri = $Uri; Method = $Method; ResourceUrl = $audience; Headers = $Headers.Clone()
        AcceptStatus = $(if ($AllowMissing) { @(404) } else { @() })
    }
    if ($NoRetry) { $options.NoRetry = $true }
    if ($null -ne $Definition) {
        $options.Body = [Text.Encoding]::UTF8.GetBytes(($Definition | ConvertTo-Json -Depth 100 -Compress))
        $options.ContentType = 'application/json'
    }
    try { $response = Invoke-ProvisioningRequest @options }
    catch {
        if ($Definition -and $Definition -is [hashtable] -and $Definition.ContainsKey('properties') -and
            $Definition.properties.ContainsKey('credentials')) {
            throw 'Authenticated MCP connection synchronization failed; no key was published.'
        }
        throw
    }
    if ($response.StatusCode -eq 404) { return $null }
    if (-not $response.Content) { return $null }
    $text = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) }
        else { [string]$response.Content }
    return $text | ConvertFrom-Json -AsHashtable -Depth 100
}

function Test-LabContains($Actual, $Expected) {
    if ($Expected -is [System.Collections.IDictionary]) {
        if ($Actual -isnot [System.Collections.IDictionary]) { return $false }
        foreach ($name in $Expected.Keys) {
            if (-not $Actual.Contains($name) -or -not (Test-LabContains $Actual[$name] $Expected[$name])) { return $false }
        }
        return $true
    }
    if ($Expected -is [array]) {
        if ($Actual -isnot [array] -or $Actual.Count -ne $Expected.Count) { return $false }
        for ($i = 0; $i -lt $Expected.Count; $i++) {
            if (-not (Test-LabContains $Actual[$i] $Expected[$i])) { return $false }
        }
        return $true
    }
    return $Actual -ceq $Expected
}

function Publish-LabFunction {
    param([hashtable]$Config, [string]$PackagePath)
    Assert-LabScope $Config
    $app = Invoke-LabRequest $Config GET (
        "https://management.azure.com$($Config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID)?api-version=2024-11-01")
    if ($app.tags['bootcamp-component'] -ne 'lab5-support-calls') { throw 'Function App is not owned by this lab.' }
    $hosts = @($app.properties.enabledHostNames | Where-Object { $_ -match '\.scm\.' })
    if ($hosts.Count -ne 1 -or $hosts[0] -notmatch '^[a-z0-9.-]+\.azurewebsites\.net$') {
        throw 'The owned Function App did not expose one supported SCM hostname.'
    }
    $base = "https://$($hosts[0])"
    $response = Invoke-ProvisioningRequest -Uri "$base/api/publish?remoteBuild=true" -Method POST `
        -ResourceUrl 'https://management.azure.com/' -ContentType 'application/zip' `
        -Body ([IO.File]::ReadAllBytes($PackagePath))
    if ([int]$response.StatusCode -eq 200) { return }
    if ([int]$response.StatusCode -ne 202) { throw 'Function package submission did not succeed.' }
    $text = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) }
        else { [string]$response.Content }
    $deploymentId = $text.Trim().Trim('"')
    if ($deploymentId -notmatch '^[a-zA-Z0-9_-]{1,128}$') { throw 'Function publication returned an invalid deployment ID.' }
    $deadline = (Get-Date).AddMinutes(15)
    do {
        $response = Invoke-ProvisioningRequest -Uri "$base/api/deployments/$deploymentId" -Method GET `
            -ResourceUrl 'https://management.azure.com/'
        $text = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) }
            else { [string]$response.Content }
        $status = $text | ConvertFrom-Json -AsHashtable
        if ($status['status'] -eq 4) { Write-Host 'Entra-authenticated Function remote build completed.'; return }
        if ($status['status'] -eq 3 -or $status['status'] -ge 5) {
            throw 'Function remote build failed; inspect the owned deployment logs.'
        }
        if ((Get-Date) -ge $deadline) { throw 'Function remote build exceeded its polling deadline.' }
        Start-Sleep -Seconds 10
    } while ($true)
}

function Wait-LabCostAccount([string]$Uri) {
    $deadline = [datetime]::UtcNow.AddMinutes(10)
    do {
        $account = Invoke-LabRequest @{} GET $Uri
        $state = $account.properties.provisioningState
        if ($state -eq 'Succeeded') { return $account }
        if ($state -in @('Failed', 'Canceled') -or [datetime]::UtcNow -ge $deadline) {
            throw "Foundry account cost-telemetry update did not succeed (state: $state)."
        }
        Start-Sleep -Seconds 5
    } while ($true)
}

function Sync-LabCostTelemetry {
    param([string]$AccountResourceId, [string]$ApplicationInsightsResourceId, [switch]$BestEffort)
    if ($AccountResourceId -notmatch '^(/subscriptions/[^/]+/resourceGroups/([^/]+))/providers/Microsoft\.CognitiveServices/accounts/[^/]+$') {
        throw 'Cost telemetry requires a Foundry account ARM resource ID.'
    }
    $groupId = $Matches[1]
    $groupName = $Matches[2]
    if (-not $ApplicationInsightsResourceId) {
        $resources = @(Get-AzResource -ResourceGroupName $groupName -ResourceType 'Microsoft.Insights/components')
        if ($resources.Count -ne 1) {
            throw 'Supply -ApplicationInsightsResourceId when the bootcamp resource group does not contain exactly one Application Insights resource.'
        }
        $ApplicationInsightsResourceId = $resources[0].ResourceId
    }
    if ($ApplicationInsightsResourceId -notmatch "^$([regex]::Escape($groupId))/providers/Microsoft\.Insights/components/[^/]+$") {
        throw 'Cost telemetry must use Application Insights in the same bootcamp resource group.'
    }
    if (-not $BestEffort) {
        Write-Host "Synchronizing account-level cost telemetry for $AccountResourceId; Azure account updates can take several minutes."
    }
    $accountUri = "https://management.azure.com$AccountResourceId`?api-version=2026-11-15-preview"
    $account = if ($BestEffort) { Invoke-LabRequest @{} GET $accountUri -NoRetry }
        else { Wait-LabCostAccount $accountUri }
    if (-not $account.identity.principalId) { throw 'Cost telemetry requires the Foundry account managed identity.' }
    $insights = Invoke-LabRequest @{} GET "https://management.azure.com$ApplicationInsightsResourceId`?api-version=2020-02-02" -NoRetry:$BestEffort
    $connectionId = "$AccountResourceId/connections/bootcamp-cost-telemetry"
    $connectionUri = "https://management.azure.com$connectionId`?api-version=2026-11-15-preview"
    $desired = @{
        properties = @{
            category = 'AppInsights'; authType = 'ProjectManagedIdentity'; target = $ApplicationInsightsResourceId
            isSharedToAll = $true
            metadata = @{
                ApiType = 'Azure'; ResourceId = $ApplicationInsightsResourceId
                ApplicationInsightsConnectionString = $insights.properties.ConnectionString
            }
        }
    }
    $connection = Invoke-LabRequest @{} GET $connectionUri -AllowMissing -NoRetry:$BestEffort
    if (-not (Test-LabContains $connection $desired)) {
        $null = Invoke-LabRequest @{} PUT $connectionUri $desired -NoRetry:$BestEffort
        if (-not $BestEffort) {
            $connection = Invoke-LabRequest @{} GET $connectionUri
            if (-not (Test-LabContains $connection $desired)) { throw 'Cost telemetry connection readback differs.' }
        }
    }
    $role = '3913510d-42f4-4e42-8a64-420c390055eb'
    if (-not (Get-AzRoleAssignment -ObjectId $account.identity.principalId -Scope $ApplicationInsightsResourceId -RoleDefinitionId $role)) {
        $null = New-AzRoleAssignment -ObjectId $account.identity.principalId -Scope $ApplicationInsightsResourceId -RoleDefinitionId $role
    }
    $settings = $account.properties['costControlConnections']
    if (-not $settings -or $settings['appInsightsConnectionId'] -ne $connectionId) {
        # A partial account update preserves models, networking and unrelated settings.
        $desiredSettings = @{
            properties = @{ costControlConnections = @{ appInsightsConnectionId = $connectionId } }
        }
        $null = Invoke-LabRequest @{} PATCH $accountUri $desiredSettings -NoRetry:$BestEffort
        if (-not $BestEffort) {
            $account = Wait-LabCostAccount $accountUri
            if (-not (Test-LabContains $account $desiredSettings)) {
                throw 'The account did not retain its cost-control Application Insights connection.'
            }
        }
    }
    if (-not $BestEffort) {
        Write-Host "Cost telemetry verified: $AccountResourceId -> $ApplicationInsightsResourceId."
    }
}

function Sync-LabCostControls {
    param(
        [Parameter(Mandatory = $true)][string[]]$ProjectResourceId,
        [datetimeoffset]$EndDate = '2027-12-03T00:00:00Z',
        [string]$ApplicationInsightsResourceId,
        [switch]$BestEffort
    )
    $context = Get-AzContext
    $today = [datetime]::UtcNow.Date
    if ($PSBoundParameters.ContainsKey('EndDate') -and $EndDate -le [datetimeoffset]::UtcNow) {
        throw 'The cost-control end date must be in the future.'
    }
    $accounts = @(
        foreach ($id in $ProjectResourceId) {
            if ($id -notmatch '^(/subscriptions/([^/]+)/resourceGroups/[^/]+/providers/Microsoft\.CognitiveServices/accounts/[^/]+)/projects/[^/]+$') {
                throw 'Cost controls require existing Foundry project ARM resource IDs.'
            }
            if (-not $context -or $context.Subscription.Id -ne $Matches[2]) {
                throw 'Select the target subscription in Azure PowerShell before deploying cost controls.'
            }
            $Matches[1]
        }
    ) | Sort-Object -Unique
    foreach ($account in $accounts) {
        try {
            $uri = "https://management.azure.com$account/costControls/bootcamp-project-monthly-15usd?api-version=2026-11-15-preview"
            $existing = Invoke-LabRequest @{} GET $uri -AllowMissing -NoRetry:$BestEffort
            if ($existing -and ($existing.properties.category -ne 'Cost' -or $existing.properties.timeGrain -ne 'Monthly')) {
                throw 'The named bootcamp cost control has a different budget type or reset period; review it explicitly.'
            }
            $start = if ($existing) { [datetimeoffset]$existing.properties.timePeriod.startDate }
                else { [datetimeoffset]::new($today, [timespan]::Zero) }
            $end = if ($existing -and -not $PSBoundParameters.ContainsKey('EndDate')) {
                [datetimeoffset]$existing.properties.timePeriod.endDate
            } else { $EndDate }
            if ($end -le [datetimeoffset]::UtcNow) { throw 'The cost-control end date must be in the future; extend it explicitly.' }
            if ($start -gt [datetimeoffset]::UtcNow -or $start -ge $end) {
                throw 'The bootcamp cost control must start today or earlier and end after its start date.'
            }
            $desired = @{
                properties = @{
                    category = 'Cost'; amount = 15; timeGrain = 'Monthly'
                    timePeriod = @{
                        startDate = $start.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
                        endDate = $end.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
                    }
                    # Account-level grouping also blocks chat completions in this preview.
                    grouping = @(@{ name = 'project'; type = 'AdditionalInfoKey' })
                    providerProperties = @{
                        actions = @{
                            Block_GreaterThanOrEqualTo_100_Percent = @{
                                type = 'Block'; operator = 'GreaterThanOrEqualTo'
                                threshold = 100; thresholdType = 'Percentage'
                            }
                        }
                    }
                }
            }
            if (-not (Test-LabCostControl $existing $desired)) {
                $headers = if ($existing) { @{} } else { @{ 'If-None-Match' = '*' } }
                $null = Invoke-LabRequest @{} PUT $uri $desired -Headers $headers -NoRetry:$BestEffort
                if (-not $BestEffort) {
                    $existing = Invoke-LabRequest @{} GET $uri
                    if (-not (Test-LabCostControl $existing $desired)) {
                        throw "Cost-control readback differs from the requested settings on $account."
                    }
                }
            }
            if (-not $BestEffort) {
                Write-Host "Cost control verified: $account, USD 15 per project/month, Block at 100%, ends $($desired.properties.timePeriod.endDate). Changes take up to 15 minutes."
            }
        } catch {
            if (-not $BestEffort) { throw }
            Write-Warning "Cost control setup skipped for $account; continuing lab deployment. $($_.Exception.Message)"
        }
        try {
            Sync-LabCostTelemetry -AccountResourceId $account -ApplicationInsightsResourceId $ApplicationInsightsResourceId -BestEffort:$BestEffort
        } catch {
            if (-not $BestEffort) { throw }
            Write-Warning "Cost telemetry setup skipped for $account; continuing lab deployment. $($_.Exception.Message)"
        }
    }
}

function Test-LabCostControl($Actual, $Expected) {
    if (-not $Actual -or $Actual.properties['filter']) { return $false }
    foreach ($name in @('startDate', 'endDate')) {
        $Actual.properties.timePeriod[$name] =
            ([datetimeoffset]$Actual.properties.timePeriod[$name]).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    return Test-LabContains $Actual $Expected
}

Export-ModuleMember -Function Assert-LabScope, Invoke-LabCli, Invoke-LabRequest, Test-LabContains, Publish-LabFunction, Sync-LabCostControls
