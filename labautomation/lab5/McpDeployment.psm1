Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1')

function Get-LabMcpKey {
    param([hashtable]$Config)
    Assert-LabScope $Config
    $appId = $Config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID
    $appUrl = "https://management.azure.com$appId"
    $app = Invoke-LabRequest $Config GET "$appUrl`?api-version=2024-11-01"
    if ($app.tags.'bootcamp-component' -ne 'lab5-support-calls' -or
        $app.kind -notlike '*functionapp*') { throw 'Function App is not owned by this lab.' }
    $expected = "https://$($app.properties.defaultHostName)/runtime/webhooks/mcp"
    if ($Config.SUPPORT_CALLS_MCP_ENDPOINT -cne $expected) { throw 'MCP endpoint differs from the owned Function App.' }
    $deadline = (Get-Date).AddMinutes(10)
    do {
        $keys = Invoke-LabRequest $Config POST "$appUrl/host/default/listKeys?api-version=2024-11-01" -AllowMissing
        if ($keys -and $keys.systemKeys['mcp_extension']) { return $keys.systemKeys.mcp_extension }
        if ((Get-Date) -ge $deadline) { throw 'The deployed MCP extension did not create its system key.' }
        Start-Sleep -Seconds 10
    } while ($true)
}

function Invoke-LabMcpRpc {
    param([hashtable]$Config, [hashtable]$Headers, [string]$Method, $Parameters, [int]$Id)
    $body = @{ jsonrpc = '2.0'; id = $Id; method = $Method; params = $Parameters }
    $response = Invoke-WebRequest -Uri $Config.SUPPORT_CALLS_MCP_ENDPOINT -Method POST `
        -Headers $Headers -ContentType 'application/json' -TimeoutSec 120 -SkipHttpErrorCheck `
        -Body ([Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 30 -Compress)))
    if ([int]$response.StatusCode -ne 200) { throw "MCP $Method failed: HTTP $($response.StatusCode)." }
    if ($response.Headers['Mcp-Session-Id']) { $Headers['Mcp-Session-Id'] = [string]$response.Headers['Mcp-Session-Id'][0] }
    $messages = @($response.Content -split "`n" | Where-Object { $_.StartsWith('data:') } |
        ForEach-Object { $_.Substring(5).Trim() | ConvertFrom-Json -AsHashtable -Depth 30 })
    if (-not $messages.Count) { $messages = @($response.Content | ConvertFrom-Json -AsHashtable -Depth 30) }
    $matched = @($messages | Where-Object { $_.id -eq $Id })
    if ($matched.Count -ne 1 -or $matched[0].ContainsKey('error')) { throw "MCP $Method did not return a successful result." }
    return $matched[0].result
}

function Test-LabMcp {
    param([hashtable]$Config, [string]$Key)
    if (-not $Key) { $Key = Get-LabMcpKey $Config }
    $headers = @{ 'x-functions-key' = $Key; Accept = 'application/json, text/event-stream' }
    $initialized = Invoke-LabMcpRpc $Config $headers initialize @{
        protocolVersion = '2025-03-26'; capabilities = @{}
        clientInfo = @{ name = 'bootcamp-deployment'; version = '2.0' }
    } 1
    $headers['MCP-Protocol-Version'] = $initialized.protocolVersion
    $tools = Invoke-LabMcpRpc $Config $headers 'tools/list' @{} 2
    $expected = @('count_calls_by_status', 'create_call', 'delete_call', 'get_call', 'list_calls', 'list_calls_by_status', 'update_call')
    if ((@($tools.tools.name | Sort-Object) -join ',') -cne ($expected -join ',')) {
        throw 'The native MCP extension did not expose all seven expected tools.'
    }
    foreach ($tool in $tools.tools) {
        if ($tool.name -notin 'list_calls_by_status','count_calls_by_status' -and
            'customer_id' -notin $tool.inputSchema.required) { throw 'MCP customer identity must be explicit.' }
        if ($tool.name -in 'update_call','delete_call' -and 'etag' -notin $tool.inputSchema.required) {
            throw 'Conditional MCP writes must require an etag.'
        }
    }
    Write-Host 'Native Functions MCP initialization and tool schemas verified.'
}

function Sync-LabMcpConnection {
    param([hashtable]$Config)
    Assert-LabScope $Config
    $projectId = $Config.AZURE_AI_PROJECT_RESOURCE_ID
    $appId = $Config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID
    $connectionName = 'lab5-support-calls'
    $url = "https://management.azure.com$projectId/connections/$connectionName`?api-version=2025-10-01-preview"
    $current = Invoke-LabRequest $Config GET $url -AllowMissing
    if ($current -and $current.properties.metadata.bootcamp -ne 'foundry-bootcamp-lab5') {
        throw 'Existing support-calls connection is not owned by this bootcamp.'
    }
    $secret = Get-LabMcpKey $Config
    if ($Config['VERIFY_LAB5']) { Test-LabMcp $Config $secret }
    $null = Invoke-LabRequest $Config PUT $url @{
        properties = @{
            category = 'RemoteTool'; authType = 'CustomKeys'; target = $Config.SUPPORT_CALLS_MCP_ENDPOINT
            credentials = @{ keys = @{ 'x-functions-key' = $secret } }
            metadata = @{ ApiType = 'Azure'; ResourceId = $appId; bootcamp = 'foundry-bootcamp-lab5' }
        }
    }
    Write-Host 'Functions MCP connection synchronized; system key stays only in Azure.'
}

function Test-LabCallSeed {
    param([hashtable]$Config, [hashtable]$Headers, [object[]]$Records)
    $rpcId = 2
    foreach ($customer in ($Records.customer_id | Sort-Object -Unique)) {
        $seen = @{}
        $token = ''
        for ($page = 0; $page -lt 10; $page++) {
            $result = Invoke-LabMcpRpc $Config $Headers 'tools/call' @{
                name = 'list_calls'; arguments = @{ customer_id = $customer; limit = 100; continuation_token = $token }
            } $rpcId
            $rpcId++
            if ($result['isError']) { throw 'Support-call seed read failed.' }
            $seedResult = ($result.content | Where-Object type -eq 'text' | Select-Object -First 1).text |
                ConvertFrom-Json -AsHashtable
            foreach ($call in $seedResult.calls) {
                if ($call.customer_id -cne $customer) { throw 'Support-call customer scope differs.' }
                $seen[$call.call_id] = $true
            }
            $next = [string]$seedResult.continuation_token
            if (-not $next) { break }
            if ($next -ceq $token -or $page -eq 9) { throw 'Support-call verification exceeded its pagination bound.' }
            $token = $next
        }
        foreach ($record in ($Records | Where-Object customer_id -CEQ $customer)) {
            if (-not $seen.ContainsKey($record.call_id)) { throw 'A supplied support-call seed record is missing.' }
        }
    }
    Write-Host "All $($Records.Count) supplied support-call IDs verified through MCP; existing records preserved."
}

function Invoke-LabCallSeed {
    # The Function seeds its table lazily on the first tool call; make that call so participants start with data (#98).
    param([hashtable]$Config, [hashtable]$Headers, [object[]]$Records, [int]$Attempts = 3, [int]$DelaySeconds = 15)
    $customer = [string]@($Records.customer_id | Sort-Object -Unique)[0]
    if (-not $customer) { throw 'Support-call seed has no customer to trigger it with.' }
    for ($attempt = 1; ; $attempt++) {
        try {
            $result = Invoke-LabMcpRpc $Config $Headers 'tools/call' @{
                name = 'list_calls'; arguments = @{ customer_id = $customer; limit = 1 }
            } (100 + $attempt)
            if ($result['isError']) { throw 'list_calls returned an error.' }
            Write-Host 'Support-call table seeded through MCP list_calls.'
            return
        } catch {
            # Cold starts of a fresh Function can fail the first call.
            if ($attempt -ge $Attempts) { throw "Support-call seed trigger failed: $($_.Exception.Message)" }
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

Export-ModuleMember -Function Sync-LabMcpConnection, Test-LabMcp, Get-LabMcpKey, Invoke-LabMcpRpc, Test-LabCallSeed, Invoke-LabCallSeed
