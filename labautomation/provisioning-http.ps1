$existingSessions = Get-Variable -Name ProvisioningSessions -ErrorAction SilentlyContinue
$script:ProvisioningSessions = if ($existingSessions) { $existingSessions.Value } else { @{} }
Remove-Variable existingSessions

function Get-ProvisioningSession([string]$Uri, [string]$ResourceUrl, [int]$TimeoutSec) {
    if ($PSVersionTable.PSVersion -lt [version]'7.4') {
        throw 'Provisioning HTTP connection reuse requires PowerShell 7.4 or later.'
    }
    # Script scope stays inside the participant job, never in shared process/static state.
    # A session rebuilds its HttpClient (new connection) whenever TimeoutSec changes, so pool per timeout.
    $key = "$(([uri]$Uri).GetLeftPart([UriPartial]::Authority))|$ResourceUrl|$TimeoutSec"
    if (-not $script:ProvisioningSessions.ContainsKey($key)) {
        $script:ProvisioningSessions[$key] = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
    }
    return $script:ProvisioningSessions[$key]
}

function Get-ProvisioningElapsedSeconds([Diagnostics.Stopwatch]$Timer) {
    return $Timer.Elapsed.TotalSeconds
}

function Get-ProvisioningResponseHeaders($Response) {
    if ($null -ne $Response -and $Response.PSObject.Properties['Headers']) {
        return $Response.Headers
    } elseif ($Response -is [System.Collections.IDictionary] -and $Response.Contains('Headers')) {
        return $Response['Headers']
    }
    return @{}
}

function Get-ProvisioningRetryDelay([int]$Attempt, $Response) {
    [double]$ceiling = [Math]::Min(60.0, 2 * [Math]::Pow(2, [Math]::Min($Attempt - 1, 5)))
    [double]$delay = $ceiling * (Get-Random -Minimum 500 -Maximum 1001) / 1000
    $headers = Get-ProvisioningResponseHeaders $Response
    if ($null -ne $headers) {
        foreach ($name in @('Retry-After', 'retry-after-ms', 'x-ms-retry-after-ms')) {
            $value = [string](@($headers[$name])[0])
            [double]$seconds = 0
            if ([double]::TryParse($value, [Globalization.NumberStyles]::Float,
                    [Globalization.CultureInfo]::InvariantCulture, [ref]$seconds) -and
                [double]::IsFinite($seconds) -and $seconds -ge 0) {
                if ($name -ne 'Retry-After') { $seconds /= 1000 }
                $delay = [Math]::Max($delay, $seconds)
            } elseif ($name -eq 'Retry-After') {
                [DateTimeOffset]$date = [DateTimeOffset]::MinValue
                if ([DateTimeOffset]::TryParse($value, [Globalization.CultureInfo]::InvariantCulture,
                        [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$date)) {
                    $delay = [Math]::Max($delay, ($date - [DateTimeOffset]::UtcNow).TotalSeconds)
                }
            }
        }
    }
    return $delay
}

function Get-ProvisioningRequestIds($Response) {
    $ids = @()
    $headers = Get-ProvisioningResponseHeaders $Response
    if ($null -ne $Response) {
        foreach ($name in @('apim-request-id', 'x-ms-request-id', 'x-ms-correlation-request-id')) {
            if ($null -ne $headers) {
                $value = [string](@($headers[$name])[0])
                if ($value -match '^[A-Za-z0-9._:-]{1,128}$') { $ids += "$name=$value" }
            }
        }
    }
    return $ids -join ' '
}

function Get-ProvisioningToken([string]$ResourceUrl) {
    $token = (Get-AzAccessToken -ResourceUrl $ResourceUrl).Token
    if ($token -is [securestring]) {
        return [System.Net.NetworkCredential]::new('', $token).Password
    }
    if ($token -is [string] -and -not [string]::IsNullOrWhiteSpace($token)) {
        return $token
    }
    throw "Provisioning could not obtain an Entra token for $ResourceUrl."
}

function Invoke-ProvisioningRequest {
    param(
        [string]$Uri,
        [string]$Method,
        [string]$ResourceUrl,
        [hashtable]$Headers = @{},
        [byte[]]$Body,
        [string]$ContentType,
        [int[]]$AcceptStatus = @(),
        [switch]$NoRetry,
        [ValidateRange(1, 3600)]
        [int]$RetryTimeoutSec = 600
    )
    $requestTimeout = if ($NoRetry) { 15 } else { 60 }
    $session = Get-ProvisioningSession $Uri $ResourceUrl $requestTimeout
    $safeReplay = $Method -in @('Get', 'Head', 'Put')
    $maxAttempts = if ($NoRetry) { 1 } else { 61 }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $budget = if ($NoRetry) { [Math]::Min(15, $RetryTimeoutSec) } else { $RetryTimeoutSec }
    $target = ([uri]$Uri).GetLeftPart([UriPartial]::Path)
    $failure = 'No request completed.'
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $remaining = $budget - (Get-ProvisioningElapsedSeconds $timer)
        if ($remaining -le 0) {
            throw "Provisioning $Method request to $target exceeded its ${budget}s retry deadline. $failure"
        }
        $Headers.Authorization = "Bearer $(Get-ProvisioningToken $ResourceUrl)"
        $remaining = $budget - (Get-ProvisioningElapsedSeconds $timer)
        if ($remaining -le 0) {
            throw "Provisioning $Method request to $target exceeded its ${budget}s retry deadline during authentication. $failure"
        }
        if ($ResourceUrl -eq 'https://storage.azure.com/') {
            $Headers['x-ms-date'] = [DateTime]::UtcNow.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
            $Headers['x-ms-version'] = '2022-11-02'
        }
        # WebSession retains request headers; never leak conditional/MCP headers into the next call.
        $session.Headers.Clear()
        $request = @{
            Uri = $Uri
            Method = $Method
            Headers = $Headers
            SkipHttpErrorCheck = $true
            WebSession = $session
            # Fixed per session: a changed TimeoutSec would discard the pooled connection.
            # The retry budget is enforced between attempts instead (may overrun by one request timeout).
            TimeoutSec = $requestTimeout
            OperationTimeoutSeconds = $requestTimeout
            MaximumRetryCount = 0
            ErrorAction = 'Stop'
        }
        if ($null -ne $Body) { $request.Body = $Body }
        if ($ContentType) { $request.ContentType = $ContentType }
        $response = $null
        $retryable = $false
        $detail = ''
        try {
            $response = Invoke-WebRequest @request
        } catch [System.Net.Http.HttpRequestException], [System.Threading.Tasks.TaskCanceledException] {
            $failure = 'Transport failure. Rerun provisioning to reconcile existing resources.'
            $detail = $_.Exception.Message
            $retryable = $safeReplay
        }
        if ($null -ne $response) {
            $status = [int]$response.StatusCode
            # Foundry can report ARM success before routing knows the project.
            # These requests never reached it; even POST/PATCH can be retried.
            $routingPending = $status -eq 404 -and
                ([uri]$Uri).DnsSafeHost.EndsWith('.services.ai.azure.com', [StringComparison]::OrdinalIgnoreCase) -and (
                    ($response.Content -match '"code"\s*:\s*"ResourceNotFound"' -and
                        $response.Content -match '"message"\s*:\s*"Subdomain does not map to a resource\."') -or
                    ($response.Content -match '"code"\s*:\s*"NotFound"' -and
                        $response.Content -match '"message"\s*:\s*"Project not found"'))
            if (-not $routingPending -and (($status -ge 200 -and $status -lt 300) -or $status -in $AcceptStatus)) {
                return $response
            }
            # Rejected auth/throttling requests are safe to retry; uncertain creates are not.
            $retryable = $routingPending -or $status -in @(403, 429) -or ($safeReplay -and $status -ge 500)
            $failure = "HTTP $status. $(Get-ProvisioningRequestIds $response)"
            $detail = [string]$response.Content
        }
        $elapsed = Get-ProvisioningElapsedSeconds $timer
        if (-not $retryable -or $attempt -eq $maxAttempts) {
            throw "Provisioning $Method request to $target failed after $attempt attempt(s), $([Math]::Round($elapsed, 1))s: $failure $detail"
        }
        $delay = Get-ProvisioningRetryDelay $attempt $response
        if ($delay + 1 -ge $budget - $elapsed) {
            throw "Provisioning $Method request to $target cannot retry within its ${budget}s deadline after $attempt attempt(s): $failure $detail"
        }
        if ($attempt -eq 1 -or $attempt % 5 -eq 0) {
            Write-Warning "Provisioning $Method $target attempt $attempt failed ($failure); elapsed=$([Math]::Round($elapsed, 1))s; retry in $([Math]::Round($delay, 2))s; deadline=${budget}s."
        }
        Start-Sleep -Milliseconds ([int][Math]::Ceiling($delay * 1000))
    }
}

function Assert-ProvisioningBlob($Response, [byte[]]$Bytes, [string]$Hash, [string]$Uri) {
    $length = @($Response.Headers['Content-Length'])[0]
    $remoteHash = @($Response.Headers['x-ms-meta-sha256'])[0]
    $remoteMd5 = @($Response.Headers['Content-MD5'])[0]
    $expectedMd5 = [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData($Bytes))
    if ($null -eq $length -or [long]$length -ne $Bytes.Length -or
        $remoteHash -ne $Hash -or $remoteMd5 -ne $expectedMd5) {
        throw "Provisioning blob $Uri already exists with different content; it was not overwritten."
    }
}

function Publish-ProvisioningBlob([string]$Uri, [byte[]]$Bytes, [string]$ContentType) {
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
    $existing = Invoke-ProvisioningRequest -Uri $Uri -Method Head -ResourceUrl 'https://storage.azure.com/' -AcceptStatus 404
    if ($existing.StatusCode -ne 404) {
        Assert-ProvisioningBlob $existing $Bytes $hash $Uri
        return
    }
    $headers = @{
        'x-ms-blob-type' = 'BlockBlob'
        'x-ms-meta-sha256' = $hash
        'Content-MD5' = [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData($Bytes))
        'If-None-Match' = '*'
    }
    $null = Invoke-ProvisioningRequest -Uri $Uri -Method Put -ResourceUrl 'https://storage.azure.com/' `
        -Headers $headers -Body $Bytes -ContentType $ContentType -AcceptStatus 412
    $existing = Invoke-ProvisioningRequest -Uri $Uri -Method Head -ResourceUrl 'https://storage.azure.com/'
    Assert-ProvisioningBlob $existing $Bytes $hash $Uri
}
