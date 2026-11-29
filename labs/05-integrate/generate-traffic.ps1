#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ProjectEndpoint = $env:AZURE_AI_PROJECT_ENDPOINT,
    [string]$DatasetPath = (Join-Path $PSScriptRoot 'data\support-call-tests.jsonl'),
    [ValidateRange(1, 10)][int]$Rounds = 1,
    [ValidateRange(0, 300)][int]$IntervalSeconds = 5,
    [ValidatePattern('^\d+$')][string]$SupportVersion,
    [ValidatePattern('^\d+$')][string]$CopilotVersion,
    [switch]$IncludeCopilot,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

if (-not $PSBoundParameters.ContainsKey('ProjectEndpoint')) {
    $envFile = Join-Path $PSScriptRoot '.env'
    if (Test-Path -LiteralPath $envFile) {
        foreach ($line in Get-Content -LiteralPath $envFile) {
            if ($line -match '^\s*AZURE_AI_PROJECT_ENDPOINT\s*=\s*(.*?)\s*$') {
                $ProjectEndpoint = $Matches[1].Trim().Trim('"', "'")
            }
        }
    }
}

$endpointUri = $null
if (-not [uri]::TryCreate($ProjectEndpoint, [UriKind]::Absolute, [ref]$endpointUri) -or
    $endpointUri.Scheme -ne 'https' -or $endpointUri.AbsolutePath -notmatch '^/api/projects/[^/]+/?$' -or
    $endpointUri.Query -or $endpointUri.Fragment -or $endpointUri.UserInfo -or
    $ProjectEndpoint -match 'YOUR_|[<>]') {
    throw 'Set AZURE_AI_PROJECT_ENDPOINT in the lab .env file, or pass -ProjectEndpoint with an existing HTTPS Foundry project endpoint.'
}
$ProjectEndpoint = $ProjectEndpoint.TrimEnd('/')
if ($CopilotVersion -and -not $IncludeCopilot) {
    throw 'CopilotVersion requires -IncludeCopilot. Standard lab traffic uses only lab5-support-agent.'
}

$cases = @(Get-Content -LiteralPath $DatasetPath | Where-Object { $_.Trim() } | ForEach-Object {
    $case = $_ | ConvertFrom-Json
    if ($case.id -isnot [string] -or [string]::IsNullOrWhiteSpace($case.id) -or
        $case.query -isnot [string] -or [string]::IsNullOrWhiteSpace($case.query)) {
        throw 'Every dataset row must contain a nonempty string id and query.'
    }
    $case
})
if ($cases.Count -eq 0) { throw 'The traffic dataset must contain at least one test case.' }
if (-not $DryRun) { Get-Command azd -ErrorAction Stop | Out-Null }

$agents = @(
    @{ Name = 'lab5-support-agent'; Version = $SupportVersion }
)
if ($IncludeCopilot) { $agents += @{ Name = 'lab5-support-agent-copilot'; Version = $CopilotVersion } }
$followup = 'Now read CALL-1002 for that same customer. What is its stored resolution? Do not change any records.'
$rateLimitHits = 0
$completedTrafficRequests = 0

function Invoke-TrafficTurn {
    param([hashtable]$Agent, [string]$Question, [switch]$NewConversation, [switch]$RetryOnRateLimit)

    $agentEndpoint = "$ProjectEndpoint/agents/$($Agent.Name)/endpoint/protocols/openai/responses?api-version=v1"
    $arguments = @('ai', 'agent', 'invoke', $Question,
        '--agent-endpoint', $agentEndpoint, '--timeout', '180', '--no-prompt')
    if ($NewConversation) { $arguments += @('--new-session', '--new-conversation') }
    if ($Agent.Version) { $arguments += @('--version', $Agent.Version) }
    if ($DryRun) {
        Write-Host ('azd ' + (($arguments | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ' '))
        return
    }

    if (-not $RetryOnRateLimit) {
        & azd @arguments
        if ($LASTEXITCODE -ne 0) {
            throw "azd invocation failed for $($Agent.Name) (exit $LASTEXITCODE). No retry was attempted."
        }
        return
    }
    $PSNativeCommandUseErrorActionPreference = $false
    for ($attempt = 0; ; $attempt++) {
        $output = & azd @arguments 2>&1
        $exitCode = $LASTEXITCODE
        $output | ForEach-Object { Write-Host $_ }
        $text = $output -join "`n"
        if ($exitCode -eq 0) {
            try { $response = $text | ConvertFrom-Json -ErrorAction Stop }
            catch { $response = $null }
            if ($response.object -ne 'response') { return }
            if ($response.error.code -ne 'rate_limit_exceeded') {
                if ($response.status -eq 'failed') {
                    throw "Agent response failed for $($Agent.Name): $($response.error.code). No retry was attempted."
                }
                return
            }
        }
        if ($text -notmatch '\b429\b|Too Many Requests|RateLimitError|rate_limit_exceeded|Model deployment rate limit exceeded') {
            throw "azd invocation failed for $($Agent.Name) (exit $exitCode). No retry was attempted."
        }
        $script:rateLimitHits++
        Write-Host "429 Too Many Requests for $($Agent.Name); total: $script:rateLimitHits"
        if ($attempt -eq 3) { throw 'Retry limit reached. Traffic stopped after three retries.' }
        Write-Host "Waiting 60s before retry $($attempt + 1)/3..."
        Start-Sleep -Seconds 60
    }
}

Write-Host "Agent requests: $(2 * $agents.Count + $Rounds * $cases.Count)"
if ($DryRun) {
    Write-Host 'DRY RUN: no cloud requests or delays.'
} else {
    Write-Host 'Paid cloud traffic; no approval responses are sent. Press Ctrl+C to stop new requests.'
}
foreach ($agent in $agents) {
    Write-Host "`nTwo-turn test: $($agent.Name)"
    Invoke-TrafficTurn -Agent $agent -Question $cases[0].query -NewConversation
    Invoke-TrafficTurn -Agent $agent -Question $followup
}
for ($round = 1; $round -le $Rounds; $round++) {
    foreach ($case in $cases) {
        $agent = $agents[0]
        Write-Host "`nRound $round | $($case.id) | $($agent.Name)"
        Invoke-TrafficTurn -Agent $agent -Question $case.query -NewConversation -RetryOnRateLimit
        $completedTrafficRequests++
        if (-not $DryRun -and $IntervalSeconds -gt 0) { Start-Sleep -Seconds $IntervalSeconds }
    }
}
if (-not $DryRun) {
    Write-Host "Completed dataset requests: $completedTrafficRequests | 429 responses: $rateLimitHits"
}
