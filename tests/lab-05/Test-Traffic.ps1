#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
$lab = Join-Path $PSScriptRoot '..\..\labs\05-integrate\generate-traffic.ps1'
$fixture = Join-Path ([IO.Path]::GetTempPath()) "lab05-traffic-$([guid]::NewGuid()).jsonl"
$configDirectory = Join-Path ([IO.Path]::GetTempPath()) "lab05-config-$([guid]::NewGuid())"
$configScript = Join-Path $configDirectory 'generate-traffic.ps1'
$configEnv = Join-Path $configDirectory '.env'
$endpoint = 'https://example.services.ai.azure.com/api/projects/lab5'
$global:lab05TrafficCalls = [Collections.Generic.List[object]]::new()
$global:lab05TrafficFailAt = 0
$global:lab05TrafficErrors = @{}
$global:lab05TrafficResponses = @{}
$global:lab05TrafficSleeps = [Collections.Generic.List[int]]::new()
$originalExitCode = $global:LASTEXITCODE
$originalEndpoint = $env:AZURE_AI_PROJECT_ENDPOINT

function Assert-Traffic {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function global:azd {
    $global:lab05TrafficCalls.Add(@($args))
    if ($args[4] -ne '--agent-endpoint') {
        $global:LASTEXITCODE = 1
        Write-Output 'ERROR: --agent-endpoint cannot be combined with a positional agent name'
        return
    }
    if ($args -contains '--protocol') {
        $global:LASTEXITCODE = 1
        Write-Output 'ERROR: --agent-endpoint cannot be combined with --protocol'
        return
    }
    $errorText = $global:lab05TrafficErrors[$global:lab05TrafficCalls.Count]
    $global:LASTEXITCODE = if ($errorText -or $global:lab05TrafficFailAt -eq $global:lab05TrafficCalls.Count) { 1 } else { 0 }
    if ($errorText) { Write-Error $errorText -ErrorAction Continue }
    if ($global:lab05TrafficResponses[$global:lab05TrafficCalls.Count]) {
        Write-Output $global:lab05TrafficResponses[$global:lab05TrafficCalls.Count]
    }
}

function global:Start-Sleep {
    param([int]$Seconds)
    $global:lab05TrafficSleeps.Add($Seconds)
}

try {
    @(
        '{"id":"H1","query":"Read customer history.","context":"PRIVATE REFERENCE","ground_truth":"PRIVATE ANSWER"}'
        '{"id":"A1","query":"Propose a write; I have NOT approved.","context":"PRIVATE REFERENCE","ground_truth":"PRIVATE ANSWER"}'
    ) | Set-Content -LiteralPath $fixture

    & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -SupportVersion 10
    Assert-Traffic ($global:lab05TrafficCalls.Count -eq 4) 'Default traffic must send only two support turns and two support dataset requests.'
    foreach ($call in $global:lab05TrafficCalls) {
        Assert-Traffic ($call[$call.IndexOf('--agent-endpoint') + 1] -eq
            "$endpoint/agents/lab5-support-agent/endpoint/protocols/openai/responses?api-version=v1") 'Default traffic must never invoke Copilot.'
    }
    $global:lab05TrafficCalls.Clear()

    & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -Rounds 2 -IntervalSeconds 0 `
        -SupportVersion 10 -CopilotVersion 2 -IncludeCopilot
    $calls = $global:lab05TrafficCalls
    Assert-Traffic ($calls.Count -eq 8) 'Expected four initial turns and four support-only dataset requests.'
    for ($i = 0; $i -lt $calls.Count; $i++) {
        $call = $calls[$i]
        $agent = if ($i -notin 2, 3) { 'lab5-support-agent' } else { 'lab5-support-agent-copilot' }
        Assert-Traffic ($call[0..2] -join ' ' -eq 'ai agent invoke' -and
            $call[4] -eq '--agent-endpoint') 'Endpoint invocation must have only the message as a positional argument.'
        Assert-Traffic ($call[$call.IndexOf('--agent-endpoint') + 1] -eq "$endpoint/agents/$agent/endpoint/protocols/openai/responses?api-version=v1") 'Wrong remote endpoint.'
        Assert-Traffic ($call -contains '--no-prompt' -and $call -notcontains '--local') 'Invocation must be noninteractive and remote.'
        Assert-Traffic ($call -notcontains '--protocol') 'The protocol must come from the agent endpoint URL.'
        Assert-Traffic (($call -contains '--new-conversation') -eq ($i -notin 1, 3)) 'Conversation must be reused only for follow-up turns.'
        Assert-Traffic (($call -contains '--new-session') -eq ($i -notin 1, 3)) 'Session reset must match conversation reset.'
        $version = if ($agent -eq 'lab5-support-agent') { '10' } else { '2' }
        Assert-Traffic ($call[$call.IndexOf('--version') + 1] -eq $version) 'Wrong pinned version.'
        Assert-Traffic (($call -join ' ') -notmatch 'PRIVATE|mcp_approval_response') 'Reference data or approval response leaked.'
    }
    Assert-Traffic ($calls[0][3] -eq $calls[2][3]) 'Both agents must receive the same initial question.'
    Assert-Traffic ($calls[1][3] -eq $calls[3][3] -and $calls[1][3] -match 'CALL-1002') 'Both agents must receive the same follow-up.'
    Assert-Traffic (($calls[4..7] | ForEach-Object { $_[3] }) -join '|' -eq
        'Read customer history.|Propose a write; I have NOT approved.|Read customer history.|Propose a write; I have NOT approved.') 'Wrong dataset query order.'

    $calls.Clear()
    & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -DryRun
    Assert-Traffic ($calls.Count -eq 0) 'DryRun must not invoke azd.'

    New-Item -ItemType Directory -Path $configDirectory | Out-Null
    Copy-Item -LiteralPath $lab -Destination $configScript
    Set-Content -LiteralPath $configEnv -Value "AZURE_AI_PROJECT_ENDPOINT=`"$endpoint/`""
    $env:AZURE_AI_PROJECT_ENDPOINT = 'https://stale.services.ai.azure.com/api/projects/other'
    & $configScript -DatasetPath $fixture -IntervalSeconds 0
    Assert-Traffic ($calls[0][$calls[0].IndexOf('--agent-endpoint') + 1] -eq
        "$endpoint/agents/lab5-support-agent/endpoint/protocols/openai/responses?api-version=v1") 'Lab .env must override a stale environment variable, and trim quotes and trailing slash.'
    $calls.Clear()
    & $configScript -ProjectEndpoint 'https://explicit.services.ai.azure.com/api/projects/explicit' -DatasetPath $fixture -IntervalSeconds 0
    Assert-Traffic ($calls[0][$calls[0].IndexOf('--agent-endpoint') + 1] -match '^https://explicit\.services\.ai\.azure\.com/api/projects/explicit/') 'Explicit endpoint must override .env.'
    $calls.Clear()
    $env:AZURE_AI_PROJECT_ENDPOINT = $originalEndpoint

    $global:lab05TrafficFailAt = 2
    $failed = $false
    try { & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot }
    catch { $failed = $_.Exception.Message -match 'No retry was attempted' }
    Assert-Traffic ($failed -and $calls.Count -eq 2) 'CLI failure must stop immediately without retry.'

    $calls.Clear()
    $global:lab05TrafficFailAt = 0
    $global:lab05TrafficErrors = @{ 5 = 'Error code: 429 - token rate limit exceeded'; 6 = 'Too Many Requests' }
    $output = & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot 6>&1 | Out-String
    Assert-Traffic ($calls.Count -eq 8) 'Two 429 failures must add only two attempts.'
    Assert-Traffic (($calls[4] -join '|') -eq ($calls[5] -join '|') -and
        ($calls[5] -join '|') -eq ($calls[6] -join '|')) 'Retry must preserve the failed question and agent arguments.'
    Assert-Traffic (($global:lab05TrafficSleeps -join ',') -eq '60,60') 'Wait 60 seconds for each 429 before retry.'
    Assert-Traffic ($output -match 'Completed dataset requests: 2 \| 429 responses: 2') 'Summary must count successes and 429s separately.'

    $calls.Clear()
    $global:lab05TrafficSleeps.Clear()
    $global:lab05TrafficErrors = @{}
    $global:lab05TrafficResponses = @{
        5 = '{"object":"response","status":"failed","error":{"code":"rate_limit_exceeded","message":"Retry later."}}'
        6 = '{"status":"failed","error":{"code":"rate_limit_exceeded"}}'
        7 = 'An ordinary answer mentioning HTTP 429.'
    }
    $output = & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot 6>&1 | Out-String
    Assert-Traffic ($calls.Count -eq 7 -and $global:lab05TrafficSleeps.Count -eq 1) 'A returned quota error must retry, but a successful answer mentioning 429 must not.'
    Assert-Traffic ($output -match 'Completed dataset requests: 2 \| 429 responses: 1') 'A failed returned response must not be counted as successful.'
    $global:lab05TrafficResponses = @{}

    $calls.Clear()
    $global:lab05TrafficSleeps.Clear()
    $global:lab05TrafficResponses = @{ 5 = '{"object":"response","status":"failed","error":{"code":"server_error"}}' }
    $failed = $false
    try { & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot }
    catch { $failed = $_.Exception.Message -match 'server_error.*No retry was attempted' }
    Assert-Traffic ($failed -and $calls.Count -eq 5 -and $global:lab05TrafficSleeps.Count -eq 0) 'Unrelated returned failures must stop without retry.'
    $global:lab05TrafficResponses = @{}

    $calls.Clear()
    $global:lab05TrafficSleeps.Clear()
    $global:lab05TrafficErrors = @{ 5 = 'HTTP 429'; 6 = 'HTTP 429'; 7 = 'HTTP 429'; 8 = 'HTTP 429' }
    $failed = $false
    try { & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot }
    catch { $failed = $_.Exception.Message -match 'Retry limit reached' }
    Assert-Traffic ($failed -and $calls.Count -eq 8 -and $global:lab05TrafficSleeps.Count -eq 3) 'Persistent 429 must stop after three retries, not continue to the next case.'

    $calls.Clear()
    $global:lab05TrafficSleeps.Clear()
    $global:lab05TrafficErrors = @{ 1 = 'HTTP 429' }
    $failed = $false
    try { & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot }
    catch { $failed = $_.Exception.Message -match 'No retry was attempted' }
    Assert-Traffic ($failed -and $calls.Count -eq 1 -and $global:lab05TrafficSleeps.Count -eq 0) 'Initial two-turn tests must still not retry.'

    $calls.Clear()
    $global:lab05TrafficErrors = @{ 5 = 'HTTP 503' }
    $failed = $false
    try { & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture -IntervalSeconds 0 -IncludeCopilot }
    catch { $failed = $_.Exception.Message -match 'No retry was attempted' }
    Assert-Traffic ($failed -and $calls.Count -eq 5 -and $global:lab05TrafficSleeps.Count -eq 0) 'Dataset errors other than rate limits must not retry.'

    $calls.Clear()
    Set-Content -LiteralPath $fixture -Value '{"id":"bad","query":""}'
    $failed = $false
    try { & $lab -ProjectEndpoint $endpoint -DatasetPath $fixture }
    catch { $failed = $_.Exception.Message -match 'nonempty string' }
    Assert-Traffic ($failed -and $calls.Count -eq 0) 'Invalid dataset must fail before cloud requests.'

    $failed = $false
    try { & $lab -ProjectEndpoint 'https://YOUR_RESOURCE.services.ai.azure.com/api/projects/lab5' -DatasetPath $fixture }
    catch { $failed = $_.Exception.Message -match 'existing HTTPS' }
    Assert-Traffic ($failed -and $calls.Count -eq 0) 'Placeholder endpoint must fail before cloud requests.'
    Write-Host 'PASS: traffic order, endpoints, version pins, conversation reuse, query-only payloads, dry run, configuration, bounded dataset-only 429 retries, counters, fail-fast and invalid input.'
} finally {
    Remove-Item -LiteralPath $fixture -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $configScript, $configEnv -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $configDirectory -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath Function:\azd
    Remove-Item -LiteralPath Function:\Start-Sleep
    Remove-Variable lab05TrafficCalls, lab05TrafficFailAt, lab05TrafficErrors, lab05TrafficResponses, lab05TrafficSleeps -Scope Global
    $global:LASTEXITCODE = $originalExitCode
    $env:AZURE_AI_PROJECT_ENDPOINT = $originalEndpoint
}
