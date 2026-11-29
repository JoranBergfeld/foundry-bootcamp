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
        [hashtable]$Headers = @{}, [switch]$AllowMissing)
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

Export-ModuleMember -Function Assert-LabScope, Invoke-LabCli, Invoke-LabRequest, Test-LabContains, Publish-LabFunction
