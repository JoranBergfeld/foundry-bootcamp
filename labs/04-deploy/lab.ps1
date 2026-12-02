[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Configure', 'Preflight', 'Evals')][string]$Action,
    [ValidateSet('dev', 'prod')][string]$Environment,
    [string]$ProjectEndpoint,
    [string]$ProjectResourceId,
    [string]$ModelDeploymentName,
    [string]$AgentName,
    [ValidatePattern('^[a-z0-9][a-z0-9-]{0,39}$')][string]$ReleaseMarker = 'candidate-release',
    [ValidatePattern('^[1-9][0-9]*$')][string]$Version,
    [string]$EvalPath = (Join-Path $PSScriptRoot 'evals/simple_evals.tsv')
)

$ErrorActionPreference = 'Stop'
$scenarioName = 'IT support policy assistant'

function Invoke-Azd {
    $output = & azd @args 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ ExitCode = $code; Text = ($output | Out-String).Trim() }
}

function Test-AgentName([string]$Name) {
    return $Name -cmatch '^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$'
}

# azure.ai.agents validates the hosted agent name before expanding ${...}, so azure.yaml holds it literally.
function Set-ManifestAgentName([string]$Name) {
    $manifest = Join-Path $PSScriptRoot 'azure.yaml'
    $yaml = Get-Content -LiteralPath $manifest -Raw
    $pattern = '(?m)^(        name: )[^\r\n]*'
    if ([regex]::Matches($yaml, $pattern).Count -ne 1) { throw 'azure.yaml must contain exactly one demo-agent name.' }
    Set-Content -LiteralPath $manifest -Value ([regex]::Replace($yaml, $pattern, "`${1}$Name")) -NoNewline
}

function Select-LabEnvironment {
    if (-not $Environment) { return }
    $result = Invoke-Azd env select "deploy-it-$Environment"
    if ($result.ExitCode -ne 0) {
        throw "azd environment 'deploy-it-$Environment' was not found. Run -Action Configure first."
    }
    $name = Invoke-Azd env get-value FOUNDRY_AGENT_NAME -e "deploy-it-$Environment"
    if ($name.ExitCode -ne 0 -or -not (Test-AgentName $name.Text)) {
        throw "azd environment 'deploy-it-$Environment' has no valid FOUNDRY_AGENT_NAME. Run -Action Configure again."
    }
    Set-ManifestAgentName $name.Text
}

function Read-EvalCases([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Eval file '$Path' was not found." }
    $cases = [System.Collections.Generic.List[object]]::new()
    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $Path -Encoding utf8) {
        $lineNumber++
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }
        # The regex column may itself contain '|', so split on the first two only.
        $parts = $line.Split('|', 3)
        if ($parts.Count -ne 3 -or ($parts | Where-Object { [string]::IsNullOrWhiteSpace($_) })) {
            throw "Line ${lineNumber} must be 'id|prompt|required_regex'."
        }
        try { $null = [regex]::new($parts[2]) } catch { throw "Line ${lineNumber} has an invalid regex." }
        $cases.Add([pscustomobject]@{ Id = $parts[0]; Prompt = $parts[1]; Pattern = $parts[2] })
    }
    if ($cases.Count -eq 0) { throw 'The eval file contains no cases.' }
    return $cases
}

Push-Location -LiteralPath $PSScriptRoot
try {
    switch ($Action) {
        'Configure' {
            if (-not $Environment -or -not $ProjectEndpoint -or -not $ProjectResourceId -or
                -not $ModelDeploymentName -or -not $AgentName) {
                throw 'Provide Environment, ProjectEndpoint, ProjectResourceId, ModelDeploymentName and AgentName.'
            }
            $endpoint = [uri]$ProjectEndpoint
            if ($endpoint.Scheme -ne 'https' -or $endpoint.Host -notmatch '^[a-z0-9-]+\.services\.ai\.azure\.com$' -or
                $endpoint.AbsolutePath.TrimEnd('/') -notmatch '^/api/projects/([A-Za-z0-9-]+)$') {
                throw 'ProjectEndpoint must be a Foundry project endpoint ending in /api/projects/<project>.'
            }
            $projectName = $Matches[1]
            if ($ProjectResourceId -notmatch '^/subscriptions/([0-9a-fA-F-]{36})/resourceGroups/([^/]+)/providers/Microsoft\.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$' -or
                $Matches[4] -ne $projectName) {
                throw 'ProjectResourceId must be the resource ID of the project in ProjectEndpoint.'
            }
            $subscriptionId = $Matches[1]; $resourceGroup = $Matches[2]; $accountName = $Matches[3]
            if (-not (Test-AgentName $AgentName)) {
                throw 'AgentName must be 1-63 lowercase letters, numbers and hyphens, starting and ending with a letter or number.'
            }
            if ($ModelDeploymentName -notmatch '^[A-Za-z0-9._-]{1,64}$') { throw 'ModelDeploymentName is not a deployment name.' }

            $tenantId = az account show --query tenantId -o tsv
            if ($LASTEXITCODE -ne 0 -or -not $tenantId) { throw 'Sign in with az login before configuring.' }
            $accountId = ($ProjectResourceId -split '/projects/')[0]
            $location = az resource show --ids $accountId --query location -o tsv
            if ($LASTEXITCODE -ne 0 -or -not $location) { throw 'Could not read the Foundry account. Check the subscription and your access.' }

            $environmentName = "deploy-it-$Environment"
            $created = Invoke-Azd env new $environmentName --no-prompt
            if ($created.ExitCode -ne 0) {
                $selected = Invoke-Azd env select $environmentName
                if ($selected.ExitCode -ne 0) { throw "Could not create azd environment '$environmentName': $($created.Text)" }
            }
            $values = [ordered]@{
                AZURE_TENANT_ID = $tenantId
                AZURE_SUBSCRIPTION_ID = $subscriptionId
                AZURE_RESOURCE_GROUP = $resourceGroup
                AZURE_LOCATION = $location
                AZURE_AI_ACCOUNT_NAME = $accountName
                AZURE_AI_PROJECT_NAME = $projectName
                AZURE_AI_PROJECT_ID = $ProjectResourceId
                AZURE_AI_PROJECT_RESOURCE_ID = $ProjectResourceId
                AZURE_AI_PROJECT_ENDPOINT = $ProjectEndpoint.TrimEnd('/')
                USE_EXISTING_AI_PROJECT = 'true'
                FOUNDRY_PROJECT_ENDPOINT = $ProjectEndpoint.TrimEnd('/')
                AZURE_AI_MODEL_DEPLOYMENT_NAME = $ModelDeploymentName
                FOUNDRY_AGENT_NAME = $AgentName
                FOUNDRY_SCENARIO_NAME = $scenarioName
                DEMO_RELEASE_MARKER = $ReleaseMarker
            }
            foreach ($entry in $values.GetEnumerator()) {
                $set = Invoke-Azd env set $entry.Key ([string]$entry.Value) -e $environmentName
                if ($set.ExitCode -ne 0) { throw "Could not set $($entry.Key): $($set.Text)" }
            }
            Set-ManifestAgentName $AgentName
            Write-Output "Configured and selected azd environment '$environmentName' for agent '$AgentName' (release marker '$ReleaseMarker')."
        }
        'Preflight' {
            $failures = 0
            foreach ($command in 'az', 'azd') {
                if (Get-Command $command -ErrorAction Ignore) { Write-Output "  [ok] $command is installed" }
                else { Write-Output "  [!!] $command is missing"; $failures++ }
            }
            if ($failures) { throw 'Install the missing tools, then run Preflight again.' }
            if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'azure.yaml') -PathType Leaf) {
                Write-Output '  [ok] azure.yaml found'
            } else { Write-Output '  [!!] azure.yaml not found'; $failures++ }
            $null = az account show 2>&1
            if ($LASTEXITCODE -eq 0) { Write-Output '  [ok] Azure CLI is signed in' }
            else { Write-Output '  [!!] Run az login'; $failures++ }
            Select-LabEnvironment
            $envValues = Invoke-Azd env get-values
            $agent = $null
            if ($envValues.ExitCode -ne 0) { Write-Output '  [!!] No azd environment is selected; run -Action Configure'; $failures++ }
            else {
                $found = @{}
                foreach ($line in $envValues.Text -split "`r?`n") {
                    if ($line -match '^([A-Z0-9_]+)="?([^"]*)"?$' -and $Matches[2]) { $found[$Matches[1]] = $Matches[2] }
                }
                foreach ($name in 'FOUNDRY_PROJECT_ENDPOINT', 'AZURE_AI_MODEL_DEPLOYMENT_NAME', 'FOUNDRY_AGENT_NAME', 'DEMO_RELEASE_MARKER') {
                    if ($found.ContainsKey($name)) { Write-Output "  [ok] azd env has $name" }
                    else { Write-Output "  [!!] azd env is missing $name"; $failures++ }
                }
                $agent = $found['FOUNDRY_AGENT_NAME']
            }
            if ($agent) {
                $show = Invoke-Azd ai agent show $agent
                if ($show.ExitCode -eq 0) { Write-Output "  [ok] azd resolves hosted agent '$agent'"; Write-Output $show.Text }
                else { Write-Output "  [!!] azd cannot resolve hosted agent '$agent'"; Write-Output $show.Text; $failures++ }
            }
            if ($failures) { throw "Preflight found $failures issue(s)." }
            Write-Output 'Preflight passed.'
        }
        'Evals' {
            $cases = Read-EvalCases $EvalPath
            Select-LabEnvironment
            $target = if ($Version) { "version $Version" } else { 'routed endpoint' }
            Write-Output "Running $($cases.Count) simple evals against the $target."
            $failed = 0
            foreach ($case in $cases) {
                $invokeArgs = @('ai', 'agent', 'invoke')
                if ($Version) { $invokeArgs += @('--version', $Version) }
                $invokeArgs += @('--new-session', '--new-conversation', $case.Prompt)
                $result = Invoke-Azd @invokeArgs
                if ($result.ExitCode -ne 0) {
                    $failed++; Write-Output "  FAIL [$($case.Id)] invoke failed: $($result.Text)"
                } elseif ($result.Text -imatch $case.Pattern) {
                    Write-Output "  PASS [$($case.Id)]"
                } else {
                    $failed++; Write-Output "  FAIL [$($case.Id)] expected /$($case.Pattern)/ in: $($result.Text)"
                }
            }
            Write-Output "Passed $($cases.Count - $failed) of $($cases.Count)."
            if ($failed) { throw "$failed eval(s) failed; do not promote this version." }
        }
    }
} finally {
    Pop-Location
}
