#Requires -Version 7.2
<#
.SYNOPSIS
    Shared token and HTTP helpers for the bootcamp doctor scripts.
.DESCRIPTION
    Get-DoctorToken     az CLI token per audience (arm, graph, foundry, search, storage or a resource URL), cached
                        until less than 10 minutes remain. Expiry comes from the CLI's expires_on/expiresOn, never
                        from decoding the JWT.
    Invoke-DoctorRest   GET/PUT/PATCH/DELETE/POST with retry and backoff on 429, 408, 5xx and transport errors
                        (honours Retry-After). A 401 refreshes the token once and retries. A 403 is never retried:
                        it is a real RBAC finding, reported as Error = 'Forbidden', distinct from 'Unauthorized'.
    Invoke-DoctorArm    Invoke-DoctorRest with an ARM path.
    Invoke-DoctorResourceGraph
                        Resource Graph query through ARM REST, all pages.

    Inside ForEach-Object -Parallel each runspace needs its own import. Share the token cache so the runspaces
    don't each start az (dozens of az processes contend on the MSAL cache lock):

        Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1')
        $doctor = Get-DoctorShare
        $items | ForEach-Object -Parallel {
            $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
            Invoke-DoctorRest -Uri "https://management.azure.com/...?api-version=..."
        }

    For a separate pwsh process, pass Get-DoctorShare's ModulePath and import it there (each process has its own cache).
#>
Set-StrictMode -Version Latest

$script:RefreshMargin = [TimeSpan]::FromMinutes(10)
# When az still hands back a token inside the margin (it refreshes only ~5 minutes before expiry), wait this long
# before asking again instead of starting az on every request.
$script:RefreshBackoff = [TimeSpan]::FromSeconds(60)
$script:Audiences = [ordered]@{
    arm     = 'https://management.azure.com/'
    graph   = 'https://graph.microsoft.com/'
    foundry = 'https://ai.azure.com/'
    search  = 'https://search.azure.com/'
    storage = 'https://storage.azure.com/'
}
$script:TokenCache = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)

function Resolve-DoctorResource([string]$Resource) {
    if ($script:Audiences.Contains($Resource.ToLowerInvariant())) { return $Resource.ToLowerInvariant() }
    foreach ($name in $script:Audiences.Keys) {
        if ($script:Audiences[$name].TrimEnd('/') -eq $Resource.TrimEnd('/')) { return $name }
    }
    $Resource
}

function Get-DoctorResourceForUri([uri]$Uri) {
    $h = $Uri.Host.ToLowerInvariant()
    if ($h -eq 'management.azure.com') { return 'arm' }
    if ($h -eq 'graph.microsoft.com') { return 'graph' }
    if ($h.EndsWith('.services.ai.azure.com') -or $h.EndsWith('.cognitiveservices.azure.com') -or $h.EndsWith('.openai.azure.com')) { return 'foundry' }
    if ($h.EndsWith('.search.windows.net')) { return 'search' }
    if ($h -match '\.(blob|table|queue|file|dfs)\.core\.windows\.net$') { return 'storage' }
    throw "No token audience known for $($Uri.Host); pass -Resource explicitly."
}

function Get-DoctorLoginHint([string]$Resource) {
    $key = Resolve-DoctorResource $Resource
    $url = if ($script:Audiences.Contains($key)) { $script:Audiences[$key] } else { $Resource }
    "az login --scope $($url.TrimEnd('/'))/.default"
}

function ConvertFrom-DoctorCliToken($Response) {
    $expires = $null
    if ($Response.PSObject.Properties['expires_on'] -and $Response.expires_on) {
        $expires = [DateTimeOffset]::FromUnixTimeSeconds([long]$Response.expires_on)
    } elseif ($Response.PSObject.Properties['expiresOn'] -and $Response.expiresOn) {
        # Older CLIs only return expiresOn, in local time.
        $expires = [DateTimeOffset]::new([datetime]::Parse([string]$Response.expiresOn, [Globalization.CultureInfo]::InvariantCulture))
    }
    if (-not $expires) { throw 'az CLI returned a token without expiry metadata.' }
    [pscustomobject]@{ Token = [string]$Response.accessToken; ExpiresOn = $expires }
}

function Invoke-DoctorCliToken([string]$Resource) {
    $key = Resolve-DoctorResource $Resource
    $cliArgs = @('account', 'get-access-token', '-o', 'json', '--only-show-errors')
    $cliArgs += if ($key -eq 'graph') { @('--resource-type', 'ms-graph') }
        elseif ($script:Audiences.Contains($key)) { @('--resource', $script:Audiences[$key].TrimEnd('/')) }
        else { @('--resource', $Resource.TrimEnd('/')) }
    $detail = ''
    # Parallel processes share the az CLI's MSAL cache; its lock file can briefly refuse access.
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        $raw = & az @cliArgs 2>&1
        if ($LASTEXITCODE -eq 0) {
            $parsed = ConvertFrom-DoctorCliToken ((@($raw | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n") | ConvertFrom-Json)
            if ($parsed.Token) { return $parsed }
        }
        $detail = ((@($raw) | Out-String).Trim() -split "`n")[0]
        # A missing login or consent won't fix itself; only lock contention and transient errors are worth a retry.
        if ("$raw" -match 'az login|AADSTS|consent|interaction') { break }
        if ($attempt -lt 5) { Start-Sleep -Seconds (3 * $attempt) }
    }
    throw "Could not get a token for $Resource ($detail). Run: $(Get-DoctorLoginHint $Resource)"
}

function Get-DoctorTokenInfo {
    <# Returns Token and ExpiresOn (DateTimeOffset) for an audience, from the cache while more than 10 minutes remain. #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string]$Resource, [switch]$Force)
    $key = Resolve-DoctorResource $Resource
    $now = [DateTimeOffset]::UtcNow
    $entry = $null
    $fresh = {
        param($e)
        $e -and ($e.ExpiresOn -gt $now.Add($script:RefreshMargin) -or
            ($e.RetryAfter -gt $now -and $e.ExpiresOn -gt $now.AddMinutes(1)))
    }
    if (-not $Force -and $script:TokenCache.TryGetValue($key, [ref]$entry) -and (& $fresh $entry)) { return $entry }
    [System.Threading.Monitor]::Enter($script:TokenCache)
    try {
        # Another runspace may have refreshed it while this one waited for the lock.
        $entry = $null
        if ($script:TokenCache.TryGetValue($key, [ref]$entry) -and (& $fresh $entry) -and
            (-not $Force -or $entry.FetchedAt -gt $now)) { return $entry }
        $t = Invoke-DoctorCliToken $Resource
        $entry = [pscustomobject]@{
            Resource = $key; Token = $t.Token; ExpiresOn = $t.ExpiresOn; FetchedAt = [DateTimeOffset]::UtcNow
            RetryAfter = [DateTimeOffset]::UtcNow.Add($script:RefreshBackoff)
        }
        $script:TokenCache[$key] = $entry
        $entry
    } finally { [System.Threading.Monitor]::Exit($script:TokenCache) }
}

function Get-DoctorToken {
    <# Access token for arm, graph, foundry, search, storage or a resource URL. #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string]$Resource, [switch]$Force)
    (Get-DoctorTokenInfo -Resource $Resource -Force:$Force).Token
}

function Clear-DoctorTokenCache { $script:TokenCache.Clear() }

function Get-DoctorShare {
    <# What a ForEach-Object -Parallel runspace needs: the module path and the shared token cache. #>
    @{ ModulePath = $PSCommandPath; TokenCache = $script:TokenCache }
}

function Use-DoctorShare([Parameter(Mandatory)] [hashtable]$Share) {
    $script:TokenCache = $Share.TokenCache
}

function Get-DoctorRetryDelay($Headers, [int]$Attempt) {
    $value = $null
    if ($Headers) {
        foreach ($k in @($Headers.Keys)) { if ("$k" -eq 'Retry-After') { $value = @($Headers[$k])[0] } }
    }
    $seconds = 0
    if ($value -and [int]::TryParse("$value", [ref]$seconds)) { return [Math]::Min([Math]::Max($seconds, 1), 120) }
    $date = [DateTimeOffset]::MinValue
    if ($value -and [DateTimeOffset]::TryParse("$value", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$date)) {
        return [Math]::Min([Math]::Max([int]($date - [DateTimeOffset]::UtcNow).TotalSeconds, 1), 120)
    }
    5 * $Attempt
}

function Invoke-DoctorRest {
    <#
    .SYNOPSIS
        Authenticated REST call. Returns Status, Content, Json, Headers and Error (Unauthorized, Forbidden,
        Throttled, ServerError, Transport, HttpError or $null). -ThrowOnError throws on any non-2xx instead.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('GET', 'PUT', 'PATCH', 'DELETE', 'POST')] [string]$Method = 'GET',
        [Parameter(Mandatory, Position = 0)] [string]$Uri,
        # Token audience; inferred from the host when omitted.
        [string]$Resource,
        # String, or an object serialised to JSON.
        $Body,
        [hashtable]$Headers = @{},
        [ValidateRange(1, 20)] [int]$MaxAttempts = 6,
        [int]$TimeoutSec = 100,
        [switch]$ThrowOnError
    )
    $target = [uri]$Uri
    if ($target.Scheme -ne 'https') { throw 'Doctor requests require HTTPS.' }
    if (-not $Resource) { $Resource = Get-DoctorResourceForUri $target }
    $key = Resolve-DoctorResource $Resource
    $refreshed = $false
    $forceRefresh = $false
    for ($attempt = 1; ; $attempt++) {
        $request = @{
            Method = $Method; Uri = $Uri; Headers = $Headers.Clone(); SkipHttpErrorCheck = $true; TimeoutSec = $TimeoutSec
        }
        $request.Headers.Authorization = "Bearer $(Get-DoctorToken -Resource $Resource -Force:$forceRefresh)"
        $forceRefresh = $false
        if ($key -eq 'storage') {
            if (-not $request.Headers.ContainsKey('x-ms-version')) { $request.Headers['x-ms-version'] = '2023-11-03' }
            $request.Headers['x-ms-date'] = [DateTime]::UtcNow.ToString('R')
        }
        if ($null -ne $Body) {
            $request.Body = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 100 -Compress }
            $request.ContentType = 'application/json'
        }
        $status = 0; $content = ''; $responseHeaders = $null
        try {
            $response = Invoke-WebRequest @request
            $status = [int]$response.StatusCode
            $content = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) } else { "$($response.Content)" }
            $responseHeaders = $response.Headers
        } catch {
            # Transport errors (DNS, TLS, timeouts) carry no Response; StrictMode throws on a missing property.
            $inner = $_.Exception
            if ($inner.PSObject.Properties['Response'] -and $inner.Response) {
                $status = [int]$inner.Response.StatusCode
                $responseHeaders = $inner.Response.Headers
            }
            $content = $inner.Message
        }
        if ($status -eq 401 -and -not $refreshed) { $refreshed = $forceRefresh = $true; continue }
        $retryable = $status -in 0, 408, 429 -or $status -ge 500
        if ($retryable -and $attempt -lt $MaxAttempts) { Start-Sleep -Seconds (Get-DoctorRetryDelay $responseHeaders $attempt); continue }

        $failure = if ($status -ge 200 -and $status -lt 300) { $null }
            elseif ($status -eq 401) { 'Unauthorized' }
            elseif ($status -eq 403) { 'Forbidden' }
            elseif ($status -eq 429) { 'Throttled' }
            elseif ($status -eq 0) { 'Transport' }
            elseif ($status -ge 500) { 'ServerError' }
            else { 'HttpError' }
        $json = $null
        $trimmed = $content.TrimStart()
        if ($trimmed.StartsWith('{') -or $trimmed.StartsWith('[')) {
            try { $json = $content | ConvertFrom-Json -Depth 100 } catch { }
        }
        $result = [pscustomobject]@{ Status = $status; Content = $content; Json = $json; Headers = $responseHeaders; Error = $failure }
        if ($ThrowOnError -and $failure) {
            $where = "$Method $($target.Host)$($target.AbsolutePath)"
            $message = switch ($failure) {
                'Unauthorized' { "$where returned HTTP 401 Unauthorized after a token refresh: an authentication problem, not RBAC. Run: $(Get-DoctorLoginHint $Resource)" }
                'Forbidden' { "$where returned HTTP 403 Forbidden: the signed-in identity lacks a role (RBAC finding). $content" }
                default { "$where returned HTTP $status ($failure). $content" }
            }
            throw [System.IO.IOException]::new($message)
        }
        return $result
    }
}

function Invoke-DoctorArm {
    <# Invoke-DoctorRest against https://management.azure.com with a path such as /subscriptions/...?api-version=... #>
    [CmdletBinding()]
    param(
        [ValidateSet('GET', 'PUT', 'PATCH', 'DELETE', 'POST')] [string]$Method = 'GET',
        [Parameter(Mandatory, Position = 0)] [string]$Path,
        $Body,
        [switch]$ThrowOnError
    )
    Invoke-DoctorRest -Method $Method -Uri "https://management.azure.com$Path" -Resource arm -Body $Body -ThrowOnError:$ThrowOnError
}

function Invoke-DoctorResourceGraph {
    <# Runs a Resource Graph query (single line of KQL) through ARM REST and returns all rows. #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string]$Query, [string[]]$Subscription)
    $rows = [Collections.Generic.List[object]]::new()
    $skip = $null
    do {
        $options = @{ resultFormat = 'objectArray'; '$top' = 1000 }
        if ($skip) { $options['$skipToken'] = $skip }
        $body = @{ query = $Query; options = $options }
        if ($Subscription) { $body.subscriptions = @($Subscription) }
        $r = Invoke-DoctorRest -Method POST -Uri 'https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Body $body -ThrowOnError
        foreach ($row in @($r.Json.data)) { $rows.Add($row) }
        $skip = if ($r.Json.PSObject.Properties['$skipToken']) { $r.Json.'$skipToken' } else { $null }
    } while ($skip)
    $rows
}

function Get-DoctorLabScope {
    <#
    .SYNOPSIS
        Resolve the allowed Foundry labs. Writes require one active MicroHack event.
    .DESCRIPTION
        Read direct membership from ARM, not cached event labels. A resource group
        name alone is never proof of ownership: require a Foundry bootcamp account.
    .EXAMPLE
        Get-DoctorLabScope -ManagementGroup $eventId -Fix -ResourceGroup rg-labuser-0001
    #>
    [CmdletBinding()]
    param([string]$ManagementGroup, [string[]]$ResourceGroup, [switch]$Fix)

    $subs = @()
    if ($Fix -and !$ManagementGroup) { throw 'Specify one active event with -ManagementGroup mh-lab-<id> before fixing.' }
    if ($ManagementGroup) {
        if ($ManagementGroup -notmatch '^mh-lab-[a-z0-9-]+$') { throw 'Expected an event management group ID (mh-lab-...).'}
        $path = "/providers/Microsoft.Management/managementGroups/${ManagementGroup}?api-version=2021-04-01&`$expand=children"
        $mg = (Invoke-DoctorArm $path -ThrowOnError).Json
        if ($mg.name -ne $ManagementGroup -or $mg.properties.details.parent.id -ne '/providers/Microsoft.Management/managementGroups/microhack-hub-active') {
            throw 'Not a direct child of microhack-hub-active.'
        }
        $subs = @($mg.properties.children | Where-Object type -eq '/subscriptions' | ForEach-Object name)
        if (!$subs.Count) { throw "No subscriptions in $ManagementGroup." }
    }
    $query = "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | project subscriptionId, resourceGroup = tolower(resourceGroup), account = name"
    $labs = @(Invoke-DoctorResourceGraph $query -Subscription $subs | Where-Object {
        (!$ManagementGroup -or $_.subscriptionId -in $subs) -and $_.resourceGroup -match '^rg-labuser-\d+$' -and $_.account -like 'foundry-bootcamp-?*'
    })
    $allowed = @{}
    if ($Fix -and $null -ne $ResourceGroup -and !$ResourceGroup.Count) { throw 'Empty resource group selection.' }
    foreach ($lab in $labs) {
        $id = "/subscriptions/$($lab.subscriptionId)/resourceGroups/$($lab.resourceGroup)"
        if ($ResourceGroup -and $lab.resourceGroup -notin $ResourceGroup -and $id -notin $ResourceGroup) { continue }
        if ($allowed.ContainsKey($id)) { throw "Multiple Foundry accounts in $id." }
        $allowed[$id] = $lab
    }
    if ($Fix -or ($ManagementGroup -and $ResourceGroup)) {
        if (!$allowed.Count) { throw "No matching Foundry labs in $ManagementGroup." }
        foreach ($target in $ResourceGroup) {
            if (!$allowed.ContainsKey($target) -and @($allowed.Values | Where-Object resourceGroup -eq $target).Count -ne 1) {
                throw "Missing or ambiguous Foundry lab: $target. Use a full resource group ID."
            }
        }
    }
    [pscustomobject]@{ Subscriptions = $subs; Labs = @($allowed.Values); ById = $allowed }
}

function Select-DoctorLabRow {
    <# .SYNOPSIS
        Restrict detector rows to exact subscription/resource group pairs in a resolved scope.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Scope, [Parameter(ValueFromPipeline)]$Row)
    process {
        if ($Row -and $Scope.ById.ContainsKey("/subscriptions/$($Row.subscriptionId)/resourceGroups/$($Row.resourceGroup)")) { $Row }
    }
}

Export-ModuleMember -Function Get-DoctorLabScope, Select-DoctorLabRow, Get-DoctorToken, Get-DoctorTokenInfo, Clear-DoctorTokenCache, Get-DoctorShare, Use-DoctorShare,
    Invoke-DoctorRest, Invoke-DoctorArm, Invoke-DoctorResourceGraph, Get-DoctorLoginHint
