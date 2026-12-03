#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Configure', 'Preflight', 'Evals')][string]$Action,
    [ValidateSet('dev', 'prod')][string]$Environment,
    [string]$ProjectEndpoint,
    [string]$ProjectResourceId,
    [string]$ModelDeploymentName,
    [string]$AgentName,
    [ValidatePattern('^[1-9][0-9]*$')][string]$BaselineVersion,
    [string]$ConfigPath = (Join-Path $PSScriptRoot '.env'),
    [ValidatePattern('^[a-z0-9][a-z0-9-]{0,39}$')][string]$ReleaseMarker = 'candidate-release',
    [ValidatePattern('^[1-9][0-9]*$')][string]$Version,
    [string]$EvalPath = (Join-Path $PSScriptRoot 'evals/simple_evals.tsv')
)

$ErrorActionPreference = 'Stop'
$scenarioName = 'IT support policy assistant'

function Invoke-Azd {
    Invoke-LabCli azd @args
}

function Invoke-LabCli([string]$Command) {
    $arguments = $args
    $errorPath = [IO.Path]::GetTempFileName()
    $previousUpdateCheck = $env:AZD_SKIP_UPDATE_CHECK
    try {
        $env:AZD_SKIP_UPDATE_CHECK = 'true'
        $output = & $Command @Arguments 2> $errorPath
        $code = $LASTEXITCODE
        $stderr = (Get-Content -LiteralPath $errorPath -Raw -Encoding utf8)
        if ($code -eq 0 -and $stderr) { Write-Warning $stderr.Trim() }
        return [pscustomobject]@{
            ExitCode = $code
            Text = ($output | Out-String).Trim()
            ErrorText = $stderr
        }
    } finally {
        $env:AZD_SKIP_UPDATE_CHECK = $previousUpdateCheck
        Remove-Item -LiteralPath $errorPath
    }
}

function Read-LabConfig {
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Missing '$ConfigPath'. Copy .env.example to .env and fill in the dashboard values."
    }
    $config = @{}
    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $ConfigPath -Encoding utf8) {
        $lineNumber++
        if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
        if ($line -notmatch '^([A-Za-z][A-Za-z0-9_]*)=(.*)$' -or $config.ContainsKey($Matches[1])) {
            throw "Invalid or duplicate setting on .env line $lineNumber. Use one Key=value per line."
        }
        $config[$Matches[1]] = $Matches[2].Trim()
    }
    return $config
}

function Get-LabEnvironmentValues {
    $result = Invoke-Azd env get-values --output json
    if ($result.ExitCode -ne 0) {
        throw "Cannot read the selected azd environment. Run ./lab.ps1 -Action Configure -Environment dev (or prod). $($result.ErrorText)"
    }
    try { return ConvertFrom-Json -InputObject $result.Text -AsHashtable -ErrorAction Stop }
    catch { throw 'azd returned invalid environment JSON. Upgrade azd and rerun Configure.' }
}

function Read-CliJson($Result, [string]$NextStep) {
    if ($Result.ExitCode -ne 0) { throw "$NextStep $($Result.Text) $($Result.ErrorText)" }
    try { return ConvertFrom-Json -InputObject $Result.Text -AsHashtable -ErrorAction Stop }
    catch { throw "The CLI returned invalid JSON. $NextStep" }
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
$previousEncoding = [Console]::OutputEncoding
$previousOutputEncoding = $OutputEncoding
try {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    switch ($Action) {
        'Configure' {
            if (-not $Environment) { throw 'Choose -Environment dev or prod, then rerun Configure.' }
            $config = Read-LabConfig
            $prefix = if ($Environment -eq 'dev') { 'Lab4Dev' } else { 'Lab4Prod' }
            $inputs = [ordered]@{
                ChatDeploymentName = $ModelDeploymentName
                "${prefix}ProjectEndpoint" = $ProjectEndpoint
                "${prefix}ProjectResourceId" = $ProjectResourceId
                "${prefix}AgentName" = $AgentName
                "${prefix}BaselineVersion" = $BaselineVersion
            }
            $missing = @()
            foreach ($key in @($inputs.Keys)) {
                if (-not $inputs[$key]) { $inputs[$key] = $config[$key] }
                if ([string]::IsNullOrWhiteSpace($inputs[$key]) -or $inputs[$key] -match '[<>"'']|^\s*(TODO|TBD|REPLACE.*)\s*$') {
                    $missing += $key
                }
            }
            if ($missing.Count) { throw "Fill in these dashboard values in .env (without quotes): $($missing -join ', ')." }
            $ModelDeploymentName = $inputs.ChatDeploymentName
            $ProjectEndpoint = $inputs["${prefix}ProjectEndpoint"]
            $ProjectResourceId = $inputs["${prefix}ProjectResourceId"]
            $AgentName = $inputs["${prefix}AgentName"]
            $BaselineVersion = $inputs["${prefix}BaselineVersion"]
            if ($BaselineVersion -notmatch '^[1-9][0-9]*$') { throw "Set ${prefix}BaselineVersion to the positive version number from the dashboard." }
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
            if ($endpoint.Host -ine "$accountName.services.ai.azure.com" -or $projectName -ine "lab4-$Environment") {
                throw "Use the matching lab4-$Environment endpoint and resource ID from the dashboard."
            }
            if (-not (Test-AgentName $AgentName)) {
                throw 'AgentName must be 1-63 lowercase letters, numbers and hyphens, starting and ending with a letter or number.'
            }
            if ($ModelDeploymentName -notmatch '^[A-Za-z0-9._-]{1,64}$') { throw 'ModelDeploymentName is not a deployment name.' }

            $account = Read-CliJson (Invoke-LabCli az account show --output json) 'Run az login --tenant <participant-tenant-id>, then rerun Configure.'
            if ($account.id -ine $subscriptionId) {
                throw "Wrong Azure CLI subscription. Run az account set --subscription $subscriptionId, then rerun Configure."
            }
            $tenantId = $account.tenantId
            if (-not $tenantId) { throw 'No tenant in Azure CLI account. Run az login --tenant <participant-tenant-id>.' }
            $accountId = ($ProjectResourceId -split '/projects/')[0]
            $resource = Read-CliJson (Invoke-LabCli az resource show --ids $accountId --output json) 'Could not read the Foundry account. Check the participant subscription and ask the organizer to verify access.'
            $location = $resource.location
            if (-not $location) { throw 'Foundry account has no location. Ask the organizer to verify provisioning.' }

            $environmentName = "deploy-it-$Environment"
            $environments = @(Read-CliJson (Invoke-Azd env list --output json) 'Cannot list azd environments. Check azd installation and rerun Configure.')
            if ($environments | Where-Object { $_.Name -eq $environmentName }) {
                $selected = Invoke-Azd env select $environmentName
                if ($selected.ExitCode -ne 0) { throw "Could not select '$environmentName'. $($selected.ErrorText)" }
            } else {
                $created = Invoke-Azd env new $environmentName --no-prompt
                if ($created.ExitCode -ne 0) { throw "Could not create '$environmentName'. $($created.Text) $($created.ErrorText)" }
            }
            $existing = Get-LabEnvironmentValues
            $sameAgent = $existing.AGENT_DEMO_AGENT_NAME -ceq $AgentName -and
                $existing.FOUNDRY_PROJECT_ENDPOINT -eq $ProjectEndpoint.TrimEnd('/')
            $savedVersion = $existing.AGENT_DEMO_AGENT_VERSION
            if ($sameAgent -and $savedVersion -and $savedVersion -notmatch '^[1-9][0-9]*$') {
                throw 'Saved AGENT_DEMO_AGENT_VERSION is invalid. Inspect azd env get-values before reconfiguring.'
            }
            $agentVersion = if ($sameAgent -and $savedVersion -and [bigint]$savedVersion -gt [bigint]$BaselineVersion) {
                $savedVersion
            } else { $BaselineVersion }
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
                # azd normalizes the service key demo-agent to DEMO_AGENT.
                AGENT_DEMO_AGENT_NAME = $AgentName
                AGENT_DEMO_AGENT_VERSION = $agentVersion
                FOUNDRY_SCENARIO_NAME = $scenarioName
                DEMO_RELEASE_MARKER = $ReleaseMarker
            }
            foreach ($entry in $values.GetEnumerator()) {
                $set = Invoke-Azd env set $entry.Key ([string]$entry.Value) -e $environmentName
                if ($set.ExitCode -ne 0) { throw "Could not set $($entry.Key). Rerun Configure. $($set.Text) $($set.ErrorText)" }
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
            if ($failures) { throw 'Install Azure CLI and azd >=1.39.1, then run Preflight again.' }
            $azdVersion = Invoke-Azd version
            if ($azdVersion.ExitCode -ne 0 -or $azdVersion.Text -notmatch 'azd version (\d+\.\d+\.\d+)' -or [version]$Matches[1] -lt [version]'1.39.1') {
                throw 'Install azd >=1.39.1, then run Preflight again.'
            }
            $extensions = @(Read-CliJson (Invoke-Azd extension list --installed --output json) 'Cannot inspect extensions. Run azd extension install azure.ai.agents --version 1.2.0.')
            $agents = $extensions | Where-Object { $_.id -eq 'azure.ai.agents' } | Select-Object -First 1
            if (-not $agents -or $agents.installedVersion -notmatch '^(\d+\.\d+\.\d+)(?:$|[-+])' -or
                [version]$Matches[1] -lt [version]'1.2.0' -or $agents.installedVersion -match '-') {
                throw 'Install a stable azure.ai.agents >=1.2.0: azd extension install azure.ai.agents --version 1.2.0.'
            }
            if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'azure.yaml') -PathType Leaf) {
                Write-Output '  [ok] azure.yaml found'
            } else { throw 'azure.yaml not found. Restore labs/04-deploy from the Student ZIP.' }
            $account = Read-CliJson (Invoke-LabCli az account show --output json) 'Run az login --tenant <participant-tenant-id>, then az account set --subscription <participant-subscription-id>.'
            Select-LabEnvironment
            $found = Get-LabEnvironmentValues
            foreach ($name in 'AZURE_TENANT_ID', 'AZURE_SUBSCRIPTION_ID', 'FOUNDRY_PROJECT_ENDPOINT',
                'AZURE_AI_MODEL_DEPLOYMENT_NAME', 'FOUNDRY_AGENT_NAME', 'DEMO_RELEASE_MARKER',
                'AGENT_DEMO_AGENT_NAME', 'AGENT_DEMO_AGENT_VERSION') {
                if ($found[$name]) { Write-Output "  [ok] azd env has $name" }
                else { Write-Output "  [!!] Missing $name. Rerun Configure for this environment."; $failures++ }
            }
            if ($failures) { throw "Preflight found $failures issue(s). Rerun Configure, then Preflight." }
            if ($account.tenantId -ine $found.AZURE_TENANT_ID -or $account.id -ine $found.AZURE_SUBSCRIPTION_ID) {
                throw "Azure CLI context differs from azd. Run az login --tenant $($found.AZURE_TENANT_ID), then az account set --subscription $($found.AZURE_SUBSCRIPTION_ID)."
            }
            $auth = Read-CliJson (Invoke-Azd auth login --check-status --tenant-id $found.AZURE_TENANT_ID --output json) "Run azd auth login --tenant-id $($found.AZURE_TENANT_ID)."
            if ($auth.status -ne 'success') { throw "azd is not signed in to the participant tenant. Run azd auth login --tenant-id $($found.AZURE_TENANT_ID)." }
            & (Join-Path $PSScriptRoot 'check-deploy.ps1') -AgentName $found.FOUNDRY_AGENT_NAME
            if ($found.AGENT_DEMO_AGENT_NAME -cne $found.FOUNDRY_AGENT_NAME -or
                $found.AGENT_DEMO_AGENT_VERSION -notmatch '^[1-9][0-9]*$') {
                throw 'azd agent metadata does not match this environment. Rerun Configure before deploying.'
            }
            $show = Read-CliJson (Invoke-Azd ai agent show --output json) 'Cannot resolve the baseline. Rerun Configure; if it persists, ask the organizer to verify the hosted agent.'
            if ($show.status -notin @('active', 'idle')) {
                throw "Agent version $($show.version) is '$($show.status)'. Inspect it in Foundry and ask the organizer before deploying."
            }
            Write-Output "Latest locally recorded deployment: version $($show.version) ($($show.status)). This is not the traffic selector."
            $endpoint = Read-CliJson (Invoke-Azd ai agent endpoint show --output json) 'Cannot read traffic routing. Open Foundry > agent > Details > Active version and ask the organizer.'
            $rules = @($endpoint.agent_endpoint.version_selector.version_selection_rules | Where-Object { $null -ne $_ })
            if (-not $rules.Count -or $rules.agent_version -contains '@latest') {
                Write-Output 'Receiving traffic: @latest is selected (not a fixed release).'
                Write-Warning 'Traffic follows @latest: a deploy can go live immediately. Before deploying, pin the dashboard baseline via Foundry > Details > Active version > Edit, then rerun Preflight.'
            } else {
                foreach ($rule in $rules) { Write-Output "Receiving traffic: version $($rule.agent_version), $($rule.traffic_percentage)%." }
            }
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
                if ($Version) { $invokeArgs += @('--version', $Version, '--protocol', 'responses') }
                $invokeArgs += @('--new-session', '--new-conversation', $case.Prompt)
                $result = Invoke-Azd @invokeArgs
                if ($result.ExitCode -ne 0) {
                    $failed++; Write-Output "  FAIL [$($case.Id)] invoke failed: $($result.Text) $($result.ErrorText)"
                } else {
                    # azd prefixes each message once; continuation lines belong to it until the CLI footer.
                    $answerLines = [System.Collections.Generic.List[string]]::new()
                    $inAnswer = $false
                    foreach ($line in ($result.Text -split '\r?\n')) {
                        if ($inAnswer -and $line -cmatch '^(?:Client elapsed:|Platform latency\b|Next:)') { break }
                        if ($line -cmatch '^\[[a-z0-9-]+\][ \t]+(.*)$') {
                            $inAnswer = $true
                            $answerLines.Add($Matches[1])
                        } elseif ($inAnswer) {
                            $answerLines.Add($line)
                        }
                    }
                    $answer = $answerLines -join "`n"
                    $answer = $answer.Replace([char]0x2019, [char]0x27).Replace([char]0x2018, [char]0x27)
                    if (-not $answer) {
                        $failed++; Write-Output "  FAIL [$($case.Id)] no agent answer line in: $($result.Text)"
                    } elseif ($answer -imatch $case.Pattern) {
                        Write-Output "  PASS [$($case.Id)]"
                    } else {
                        $failed++; Write-Output "  FAIL [$($case.Id)] expected /$($case.Pattern)/ in: $answer"
                    }
                }
            }
            Write-Output "Passed $($cases.Count - $failed) of $($cases.Count)."
            if ($failed) { throw "$failed eval(s) failed; do not promote this version." }
        }
    }
} finally {
    [Console]::OutputEncoding = $previousEncoding
    $OutputEncoding = $previousOutputEncoding
    Pop-Location
}
