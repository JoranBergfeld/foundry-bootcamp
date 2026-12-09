#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Tools', 'Configure', 'Preflight', 'InjectChange', 'Restore', 'Activate', 'Evals', 'GrantTelemetry')][string]$Action,
    [ValidateSet('dev', 'prod')][string]$Environment,
    [string]$ProjectEndpoint,
    [string]$ProjectResourceId,
    [string]$ModelDeploymentName,
    [string]$AgentName,
    [ValidatePattern('^[1-9][0-9]*$')][string]$BaselineVersion,
    [string]$ConfigPath = (Join-Path $PSScriptRoot '.env'),
    [ValidatePattern('^[1-9][0-9]*$')][string]$Version,
    [ValidateSet('server-clock', 'created-at-day', 'skip-lookup')][string]$Change
)

$ErrorActionPreference = 'Stop'
$serviceKey = 'SUPPORT_AGENT'   # azd normalizes the service key support-agent to SUPPORT_AGENT.
$agentSource = Join-Path $PSScriptRoot 'src/support_agent'
$changesRoot = Join-Path $PSScriptRoot 'changes'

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
    if ([regex]::Matches($yaml, $pattern).Count -ne 1) { throw 'azure.yaml must contain exactly one support-agent name.' }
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

function Show-FileChange([string]$Before, [string]$After) {
    $label = [IO.Path]::GetFileName($After)
    if (Get-Command git -ErrorAction Ignore) {
        $diff = & git --no-pager diff --no-index --no-color -- $Before $After 2>$null
        if ($diff) { $diff | Select-Object -Skip 4 | ForEach-Object { Write-Output $_ } }
        return
    }
    $old = Get-Content -LiteralPath $Before
    $new = Get-Content -LiteralPath $After
    foreach ($line in Compare-Object $old $new) {
        $sign = if ($line.SideIndicator -eq '=>') { '+' } else { '-' }
        Write-Output "$sign $($line.InputObject)"
    }
}

function Copy-AgentFiles([string]$From, [string]$Title) {
    $files = @(Get-ChildItem -LiteralPath $From -Filter '*.py' -File)
    if (-not $files.Count) { throw "No agent files in '$From'. Restore labs/04-deploy from the repository." }
    foreach ($file in $files) {
        $target = Join-Path $agentSource $file.Name
        if ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $file.FullName).Hash) { continue }
        Write-Output "--- src/support_agent/$($file.Name)"
        Show-FileChange $target $file.FullName
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
    Write-Output $Title
}

function ConvertTo-LabVersion([string]$Text) {
    if ($Text -notmatch '^\s*v?(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.-]+))?') { return $null }
    return [pscustomobject]@{ Core = [version]$Matches[1]; Pre = $Matches[2]; Text = $Matches[0].Trim() }
}

function Test-LabVersionAtLeast($Installed, $Minimum) {
    if ($Installed.Core -ne $Minimum.Core) { return $Installed.Core -gt $Minimum.Core }
    if (-not $Installed.Pre) { return $true }        # 1.0.0 is newer than 1.0.0-beta.2
    if (-not $Minimum.Pre) { return $false }
    $left = $Installed.Pre.Split('.')
    $right = $Minimum.Pre.Split('.')
    $limit = [Math]::Min($left.Length, $right.Length)
    for ($i = 0; $i -lt $limit; $i++) {
        $l = $left[$i]; $r = $right[$i]
        if ($l -ceq $r) { continue }
        $lNum = $l -match '^\d+$'
        $rNum = $r -match '^\d+$'
        if ($lNum -and $rNum) { return ([bigint]::Parse($l) -gt [bigint]::Parse($r)) }
        if ($lNum -ne $rNum) { return (-not $lNum) } # SemVer 2.0.0: numeric < non-numeric
        return ([string]::CompareOrdinal($l, $r) -gt 0)
    }
    return $left.Length -ge $right.Length
}

function Get-EvalTargetAgentName([string]$EvalYamlPath) {
    if (-not (Test-Path -LiteralPath $EvalYamlPath -PathType Leaf)) { return $null }
    $inEvals = $false
    $inSupportTriage = $false
    $targetIndent = -1
    foreach ($line in Get-Content -LiteralPath $EvalYamlPath -Encoding utf8) {
        if ($line -match '^\s*(?:#.*)?$') { continue }
        if ($line -match '^evals:\s*(?:#.*)?$') { $inEvals = $true; $inSupportTriage = $false; $targetIndent = -1; continue }
        if ($line -match '^[A-Za-z]') { $inEvals = $false; $inSupportTriage = $false; $targetIndent = -1; continue }
        if (-not $inEvals) { continue }
        if ($line -match '^[ \t]*-[ \t]*name:[ \t]*["'']?([^"''\r\n#]+?)["'']?[ \t]*(?:#.*)?$') {
            $inSupportTriage = ($Matches[1].Trim() -ceq 'support-triage')
            $targetIndent = -1
            continue
        }
        if (-not $inSupportTriage) { continue }
        if ($targetIndent -ge 0) {
            $indent = ($line -replace '^([ \t]*).*$', '$1').Length
            if ($indent -le $targetIndent) { $targetIndent = -1 }
            elseif ($line -match '^[ \t]+name:[ \t]*["'']?([^"''\r\n#]+?)["'']?[ \t]*(?:#.*)?$') {
                return $Matches[1].Trim()
            }
        }
        if ($line -match '^([ \t]+)target:[ \t]*(?:#.*)?$') {
            $targetIndent = $Matches[1].Length
        }
    }
    return $null
}

# Checks every tool against tools.json. Needs no sign-in and no .env.
function Test-LabTools {
    $spec = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'tools.json') -Raw | ConvertFrom-Json
    $problems = [System.Collections.Generic.List[string]]::new()
    function Report([string]$Name, [string]$Found, [string]$Fix, [bool]$Ok) {
        if (-not $Ok) { Write-Output "  [!!] $Name $Found"; $problems.Add("${Name}: $Fix"); return }
        Write-Output "  [ok] $Name $Found"
    }

    $ps = ConvertTo-LabVersion "$($PSVersionTable.PSVersion)"
    Report 'PowerShell' $ps.Text "install PowerShell $($spec.powershell.minimum) or later" (Test-LabVersionAtLeast $ps (ConvertTo-LabVersion $spec.powershell.minimum))

    if (Get-Command az -ErrorAction Ignore) { Report 'Azure CLI' 'installed' '' $true }
    else { Report 'Azure CLI' 'missing' 'install the Azure CLI' $false }

    if (-not (Get-Command azd -ErrorAction Ignore)) {
        Report 'azd' 'missing' "install azd $($spec.azd.rehearsed)" $false
    } else {
        $text = (Invoke-Azd version).Text
        $azd = if ($text -match 'azd version (\S+)') { ConvertTo-LabVersion $Matches[1] }
        $ok = $azd -and (Test-LabVersionAtLeast $azd (ConvertTo-LabVersion $spec.azd.minimum))
        Report 'azd' $(if ($azd) { $azd.Text } else { 'unreadable' }) "install azd $($spec.azd.rehearsed)" $ok
        $listed = Invoke-Azd extension list --installed --output json
        $installed = @()
        if ($listed.ExitCode -eq 0) {
            try { $installed = @(ConvertFrom-Json -InputObject $listed.Text -ErrorAction Stop) } catch { }
        }
        foreach ($extension in $spec.extensions) {
            $entry = $installed | Where-Object { $_.id -eq $extension.id } | Select-Object -First 1
            $found = if ($entry) { ConvertTo-LabVersion $entry.installedVersion }
            $ok = $found -and (Test-LabVersionAtLeast $found (ConvertTo-LabVersion $extension.minimum)) -and
                -not ($extension.stableOnly -and $found.Pre)
            $fix = "azd extension install $($extension.id) --version $($extension.rehearsed)"
            Report $extension.id $(if ($found) { $found.Text } else { 'missing' }) $fix $ok
        }
    }

    $python = $null
    foreach ($candidate in 'python3', 'python') {
        $command = Get-Command $candidate -ErrorAction Ignore
        if ($command) {
            $version = ConvertTo-LabVersion ((& $command.Source --version 2>&1) -replace '^Python\s+', '')
            if ($version) { $python = $version; break }
        }
    }
    Report 'Python' $(if ($python) { $python.Text } else { 'missing' }) "install Python $($spec.python.minimum) or later" ($python -and (Test-LabVersionAtLeast $python (ConvertTo-LabVersion $spec.python.minimum)))

    if ($problems.Count) {
        throw "Fix these first, then rerun ./lab.ps1 -Action Tools:`n - $($problems -join "`n - ")"
    }
}

function Find-Python {
    foreach ($candidate in 'python3', 'python') {
        $command = Get-Command $candidate -ErrorAction Ignore
        if ($command) {
            $version = & $command.Source -c 'import sys; print(sys.version_info >= (3, 11))' 2>$null
            if ($version -eq 'True') { return $command.Source }
        }
    }
    throw 'Python 3.11 or later is needed for the release gate. Use the dev container, or install Python and rerun.'
}

function Invoke-ReleaseGate([string]$Path) {
    $python = Find-Python
    $gateArgs = @('--results', $Path)
    if ($Version) { $gateArgs += @('--version', $Version) }
    & $python (Join-Path $PSScriptRoot 'gate/gate.py') @gateArgs | ForEach-Object { Write-Output $_ }
    $code = $LASTEXITCODE
    if ($code -eq 1) { throw 'The release gate BLOCKED this version: do not promote it. Roll back with ./lab.ps1 -Action Activate and the previous version.' }
    if ($code -ne 0) { throw "The release gate could not read '$Path'. Check that the evaluation run completed." }
}

# The version receiving 100% of traffic, or $null when traffic is split or follows @latest.
function Get-LiveVersion {
    $endpoint = Read-CliJson (Invoke-Azd ai agent endpoint show --output json) 'Cannot read traffic routing. Rerun Preflight.'
    $rules = @($endpoint.agent_endpoint.version_selector.version_selection_rules | Where-Object { $null -ne $_ })
    if ($rules.Count -eq 1 -and [int]$rules[0].traffic_percentage -eq 100 -and $rules[0].agent_version -ne '@latest') {
        return [string]$rules[0].agent_version
    }
    return $null
}

function Get-RunId([string]$Text) {
    try {
        $json = ConvertFrom-Json -InputObject $Text -AsHashtable -ErrorAction Stop
        foreach ($key in 'id', 'run_id', 'runId', 'name') { if ($json[$key]) { return [string]$json[$key] } }
    } catch { }
    if ($Text -match '(?i)\brun[ _-]?id\b["'':= ]+([A-Za-z0-9_.-]+)') { return $Matches[1] }
    return $null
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
            $sameAgent = $existing["AGENT_${serviceKey}_NAME"] -ceq $AgentName -and
                $existing.FOUNDRY_PROJECT_ENDPOINT -eq $ProjectEndpoint.TrimEnd('/')
            $savedVersion = $existing["AGENT_${serviceKey}_VERSION"]
            if ($sameAgent -and $savedVersion -and $savedVersion -notmatch '^[1-9][0-9]*$') {
                throw "Saved AGENT_${serviceKey}_VERSION is invalid. Inspect azd env get-values before reconfiguring."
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
                "AGENT_${serviceKey}_NAME" = $AgentName
                "AGENT_${serviceKey}_VERSION" = $agentVersion
            }
            foreach ($entry in $values.GetEnumerator()) {
                $set = Invoke-Azd env set $entry.Key ([string]$entry.Value) -e $environmentName
                if ($set.ExitCode -ne 0) { throw "Could not set $($entry.Key). Rerun Configure. $($set.Text) $($set.ErrorText)" }
            }
            Set-ManifestAgentName $AgentName
            Write-Output "Configured and selected azd environment '$environmentName' for agent '$AgentName'."
        }
        'Tools' {
            Write-Output 'Checking tools against tools.json:'
            Test-LabTools
            Write-Output 'Tools are ready. Next: sign in, fill in .env, then ./lab.ps1 -Action Configure -Environment dev.'
        }
        'Preflight' {
            $failures = 0
            Test-LabTools
            if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'azure.yaml') -PathType Leaf) {
                Write-Output '  [ok] azure.yaml found'
            } else { throw 'azure.yaml not found. Restore labs/04-deploy from the repository.' }
            $account = Read-CliJson (Invoke-LabCli az account show --output json) 'Run az login --tenant <participant-tenant-id>, then az account set --subscription <participant-subscription-id>.'
            Select-LabEnvironment
            $found = Get-LabEnvironmentValues
            foreach ($name in 'AZURE_TENANT_ID', 'AZURE_SUBSCRIPTION_ID', 'FOUNDRY_PROJECT_ENDPOINT',
                'AZURE_AI_MODEL_DEPLOYMENT_NAME', 'FOUNDRY_AGENT_NAME',
                "AGENT_${serviceKey}_NAME", "AGENT_${serviceKey}_VERSION") {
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
            if ($found["AGENT_${serviceKey}_NAME"] -cne $found.FOUNDRY_AGENT_NAME -or
                $found["AGENT_${serviceKey}_VERSION"] -notmatch '^[1-9][0-9]*$') {
                throw 'azd agent metadata does not match this environment. Rerun Configure before deploying.'
            }
            $show = Read-CliJson (Invoke-Azd ai agent show --output json) 'Cannot resolve the agent. Rerun Configure; if it persists, ask the organizer to verify the hosted agent.'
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
        'InjectChange' {
            if (-not $Change) { throw 'Choose -Change server-clock, created-at-day or skip-lookup.' }
            $folder = Join-Path $changesRoot $Change
            $description = Join-Path $folder 'CHANGE.md'
            if (Test-Path -LiteralPath $description) {
                (Get-Content -LiteralPath $description -Encoding utf8 | Select-Object -First 1) -replace '^#\s*', '' | ForEach-Object { Write-Output $_ }
            }
            Copy-AgentFiles $folder "Applied change '$Change' to src/support_agent. Deploy it with: azd deploy support-agent --no-prompt"
        }
        'Restore' {
            Copy-AgentFiles (Join-Path $changesRoot 'baseline') 'Restored the version 1 agent files in src/support_agent.'
        }
        'Activate' {
            # Pins 100% of this environment's traffic to one version: the same as
            # Foundry > agent > Details > Active version > Edit. Activating an earlier
            # version is a rollback; nothing is rebuilt.
            if (-not $Environment) { throw 'Choose -Environment dev or prod.' }
            if (-not $Version) { throw 'Choose the version to activate, for example -Version 2.' }
            Select-LabEnvironment
            $found = Get-LabEnvironmentValues
            $agent = $found.FOUNDRY_AGENT_NAME
            $body = @{ agent_endpoint = @{
                    version_selector = @{ version_selection_rules = @(@{ agent_version = $Version; traffic_percentage = 100; type = 'FixedRatio' }) }
                    protocol_configuration = @{ responses = @{} } } } | ConvertTo-Json -Depth 10 -Compress
            $bodyPath = [IO.Path]::GetTempFileName()
            try {
                Set-Content -LiteralPath $bodyPath -Value $body -NoNewline -Encoding utf8
                $patched = Invoke-LabCli az rest --method patch --url "$($found.FOUNDRY_PROJECT_ENDPOINT)/agents/$agent`?api-version=v1" `
                    --resource 'https://ai.azure.com' --headers 'Content-Type=application/merge-patch+json' --body "@$bodyPath" --output none
            } finally { Remove-Item -LiteralPath $bodyPath -ErrorAction Ignore }
            if ($patched.ExitCode -ne 0) {
                throw "Could not activate version $Version. Use Foundry > $agent > Details > Active version > Edit instead. $($patched.ErrorText)"
            }
            $live = Get-LiveVersion
            if ($live -ne $Version) { throw "Activation was sent, but traffic shows version '$live'. Check Details > Active version in Foundry." }
            Write-Output "Receiving traffic: version $Version, 100% ($agent)."
        }
        'Evals' {
            # The release gate: azd evaluates the live dev version in Foundry, then
            # gate/gate.py applies the release policy to the exported verdicts.
            if ($Environment -ne 'dev') { throw 'Evaluations run in dev: use -Environment dev. Prod only receives versions that passed there.' }
            if (-not $Version) { throw 'Choose the agent version to evaluate, for example -Version 2 (from Preflight).' }
            Select-LabEnvironment
            $found = Get-LabEnvironmentValues
            $agent = $found.FOUNDRY_AGENT_NAME
            $yamlTarget = Get-EvalTargetAgentName (Join-Path $PSScriptRoot 'evals/azure.eval.yaml')
            if (-not $yamlTarget) {
                throw "Could not read the target agent name for 'support-triage' from evals/azure.eval.yaml. Check evals/azure.eval.yaml before running Evals."
            }
            if ($yamlTarget -cne $agent) {
                throw "evals/azure.eval.yaml targets '$yamlTarget', while this environment is configured for '$agent'. Align Lab4DevAgentName in .env (and rerun Configure) or update evals/azure.eval.yaml before running Evals."
            }
            $live = Get-LiveVersion
            if ($live -ne $Version) {
                throw "azd evaluates the version that receives traffic, and that is '$live', not $Version. Run ./lab.ps1 -Action Activate -Environment dev -Version $Version first."
            }
            Write-Output "Evaluating $agent version $Version (live) with 12 cases and 3 evaluators. This takes a few minutes."
            $created = Invoke-Azd ai eval create support-triage --path evals -e deploy-it-dev
            if ($created.ExitCode -ne 0 -and "$($created.Text) $($created.ErrorText)" -notmatch '(?i)already exists') {
                throw "Could not create the evaluation. $($created.Text) $($created.ErrorText)"
            }
            $runName = "v$Version-$(Get-Date -Format 'HHmmss')"
            $started = Invoke-Azd ai eval run start --path evals --eval support-triage --name $runName --output json -e deploy-it-dev
            if ($started.ExitCode -ne 0) { throw "The evaluation run failed to complete. $($started.Text) $($started.ErrorText)" }
            $runId = Get-RunId $started.Text
            if (-not $runId) { throw "Could not find the run ID in the output. Open the run in Foundry and export it by hand (README step 7). Output: $($started.Text)" }
            Write-Output "Run $runId ($runName) completed. Exporting its rows."
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $PSScriptRoot 'evals/results')
            $results = Join-Path $PSScriptRoot "evals/results/v$Version.json"
            $rows = Invoke-Azd ai eval run output list --path evals --eval support-triage --run $runId --output-file $results -e deploy-it-dev
            if ($rows.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $results)) { throw "Could not export the run rows. $($rows.Text) $($rows.ErrorText)" }
            Invoke-ReleaseGate $results
        }
        'GrantTelemetry' {
            # The same grant step 4 of the guide types by hand, for the second agent or as a fallback.
            if (-not $Environment) { throw 'Choose -Environment dev or prod.' }
            Select-LabEnvironment
            $show = Read-CliJson (Invoke-Azd ai agent show --output json) 'Cannot read the agent. Rerun Preflight.'
            $agentId = $show.instance_identity.principal_id
            if (-not $agentId) { throw 'Could not resolve the agent instance identity. Rerun Preflight.' }
            $found = Get-LabEnvironmentValues
            $insights = Invoke-LabCli az resource list -g $found.AZURE_RESOURCE_GROUP --resource-type Microsoft.Insights/components --query '[0].id' -o tsv
            if ($insights.ExitCode -ne 0 -or -not $insights.Text) { throw 'No Application Insights component found. Ask the organizer.' }
            $grant = Invoke-LabCli az role assignment create --assignee-object-id $agentId --assignee-principal-type ServicePrincipal `
                --role 'Monitoring Metrics Publisher' --scope $insights.Text --output none
            if ($grant.ExitCode -ne 0) { throw "Telemetry role assignment failed. Check participant Owner access with the organizer. $($grant.ErrorText)" }
            Write-Output "Granted Monitoring Metrics Publisher to $($found.FOUNDRY_AGENT_NAME)'s instance identity on $($insights.Text)."
        }
    }
} finally {
    [Console]::OutputEncoding = $previousEncoding
    $OutputEncoding = $previousOutputEncoding
    Pop-Location
}
