# Reruns labautomation/deploy-lab.ps1 for labs the MicroHack hook left partially provisioned (core succeeded, but
# lab3 evaluations, lab4, lab5 or the cost telemetry connection are missing). deploy-lab.ps1 is idempotent: it
# redeploys bootcamp-core incrementally and then provisions every later step, so a rerun only fills gaps.
#
# Each lab runs in its own pwsh process, a few at a time (-ThrottleLimit), with:
# - a process-scoped Az context, so parallel labs on different subscriptions don't overwrite each other;
# - Get-AzAccessToken backed by the az CLI (the provisioning scripts need data-plane tokens that an access-token
#   Connect-AzAccount can't mint), reconnecting Az whenever the az CLI has a newer token (checked every minute);
# - a private azd config with the extension versions pinned in labautomation/azd-bootstrap.ps1.
# The HackboxCredential values deploy-lab.ps1 would publish to the MicroHack console are saved per lab, because a
# partial lab never published them. A watchdog stops a lab that has gone idle (-IdleTimeoutMinutes) and reports it as
# Hung; rerun it with a fresh -OutDir. Successful labs then get the SupportCalls seed and mcp-time image fixes.
param(
    [Parameter(Mandatory = $true)] [string[]]$ResourceGroup,
    [switch]$Fix,
    [int]$ThrottleLimit = 4,
    # Stop a lab's rerun when its log hasn't grown and it has had no child process for this long.
    [int]$IdleTimeoutMinutes = 25,
    # Skip the follow-up fixes a rerun always needs: SupportCalls seed (#98) and the MCR mcp-time image (#96).
    [switch]$SkipFollowUp,
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-rerun-$(Get-Date -Format yyyyMMddHHmmss)")
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path
# provision-evals.ps1 compares agent instructions byte-exactly with what the event created from LF sources; a CRLF
# checkout (Windows core.autocrlf=true) fails "no compatible provisioning baseline" wherever lab3 already ran.
if ((Get-Content -Raw (Join-Path $repo 'labautomation\provision-evals.ps1')).Contains("`r`n") -and -not $env:DOCTOR_ALLOW_CRLF) {
    throw "labautomation has CRLF line endings. Run from an LF worktree: git -c core.autocrlf=false worktree add --detach <dir> HEAD (set DOCTOR_ALLOW_CRLF=1 only for labs already provisioned from CRLF)."
}
$ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'

$names = ($ResourceGroup | ForEach-Object { "'$($_.ToLowerInvariant())'" }) -join ','
$query = "resourcecontainers | where type =~ 'microsoft.resources/subscriptions/resourcegroups' and tolower(name) in ($names) | project name, subscriptionId, location, tags"
$groups = @((az graph query -q $query --first 1000 -o json | ConvertFrom-Json).data)
$missing = @($ResourceGroup | Where-Object { $_ -notin $groups.name })
if ($missing.Count) { Write-Warning "Not found: $($missing -join ', ')" }

$labs = foreach ($g in ($groups | Sort-Object name)) {
    $scope = "/subscriptions/$($g.subscriptionId)/resourceGroups/$($g.name)"
    $ra = az rest --method get --url "https://management.azure.com$scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" -o json | ConvertFrom-Json
    $owners = @($ra.value | Where-Object {
        $_.properties.scope -eq $scope -and $_.properties.principalType -eq 'User' -and
        ($_.properties.roleDefinitionId -split '/')[-1] -eq $ownerRoleId
    } | ForEach-Object { $_.properties.principalId } | Select-Object -Unique)
    [pscustomobject]@{ ResourceGroup = $g.name; SubscriptionId = $g.subscriptionId; Location = $g.location; Participants = $owners }
}
$labs | Format-Table ResourceGroup, SubscriptionId, Location, @{ n = 'Participants'; e = { $_.Participants -join ',' } } -AutoSize | Out-Host
$noParticipant = @($labs | Where-Object { $_.Participants.Count -eq 0 })
if ($noParticipant.Count) { throw "No participant Owner on: $($noParticipant.ResourceGroup -join ', '). Nothing was changed." }
if (-not $Fix) { Write-Host 'Detect only. Rerun with -Fix to rerun deploy-lab.ps1 for these labs.'; return }

$null = New-Item -ItemType Directory -Path $OutDir -Force
$bicepDir = Join-Path $env:USERPROFILE '.azure\bin'
if (-not (Get-Command bicep -ErrorAction SilentlyContinue) -and (Test-Path (Join-Path $bicepDir 'bicep.exe'))) { $env:PATH = "$bicepDir;$env:PATH" }

# Private azd config with the runner's pinned extensions; the operator's own azd setup is left untouched.
$azdConfig = Join-Path $OutDir 'azd-config'
$env:AZD_CONFIG_DIR = $azdConfig
$env:AZURE_DEV_COLLECT_TELEMETRY = 'no'
. (Join-Path $repo 'labautomation\azd-bootstrap.ps1')
Invoke-BootcampAzd @('config', 'set', 'auth.useAzCliAuth', 'true')
$azdTemp = Join-Path $OutDir 'azd-tmp'; $null = New-Item -ItemType Directory -Path $azdTemp -Force
$saved = $env:TMP, $env:TEMP
try {
    $env:TMP = $env:TEMP = $azdTemp
    foreach ($extension in $script:BootcampAzdExtensions.GetEnumerator()) {
        Invoke-BootcampAzd @('extension', 'install', $extension.Key, '--version', $extension.Value, '--force', '--no-prompt')
    }
} finally { $env:TMP, $env:TEMP = $saved }
Write-Host "azd extensions pinned in $azdConfig."

$runner = Join-Path $OutDir 'run-lab.ps1'
@'
param([string]$Repo, [string]$SubscriptionId, [string]$ResourceGroupName, [string]$Location, [string[]]$Participants, [string]$CredentialFile)
$ErrorActionPreference = 'Stop'
$null = Disable-AzContextAutosave -Scope Process
$global:DoctorSubscription = $SubscriptionId
$global:DoctorExpiresOn = 0
function global:Update-DoctorAz {
    # Az cmdlets keep the token handed to Connect-AzAccount and can't refresh it. az CLI returns a cached token until
    # about 5 minutes before expiry, so a lab can start with only minutes left: reconnect whenever az has a newer one.
    # Two ARM audiences are cached separately; take the one that lives longest.
    $arm = @('https://management.azure.com/', 'https://management.core.windows.net/') | ForEach-Object {
        az account get-access-token --resource $_ -o json 2>$null | ConvertFrom-Json
    } | Where-Object { $_.accessToken } | Sort-Object { [long]$_.expires_on } | Select-Object -Last 1
    if (-not $arm) { if ($global:DoctorExpiresOn) { return }; throw 'az CLI returned no token. Run az login.' }
    if ([long]$arm.expires_on -le $global:DoctorExpiresOn) { return }
    $account = az account show -o json | ConvertFrom-Json
    $graph = (az account get-access-token --resource-type ms-graph -o json | ConvertFrom-Json).accessToken
    $null = Connect-AzAccount -AccessToken $arm.accessToken -MicrosoftGraphAccessToken $graph -AccountId $account.user.name `
        -Tenant $account.tenantId -Subscription $global:DoctorSubscription -Scope Process -WarningAction SilentlyContinue
    $global:DoctorExpiresOn = [long]$arm.expires_on
}
function global:Get-DoctorAccessToken {
    param([string]$ResourceUrl = 'https://management.azure.com/', [string]$ResourceTypeName, [switch]$AsSecureString, [string]$TenantId)
    if ($global:DoctorExpiresOn - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -lt 600) { Update-DoctorAz }
    Set-StrictMode -Off
    # Parallel labs share the az CLI's MSAL cache; its lock file can briefly refuse access.
    $t = $null
    for ($i = 1; -not $t.accessToken -and $i -le 6; $i++) {
        $t = az account get-access-token --resource $ResourceUrl -o json 2>$null | ConvertFrom-Json
        if (-not $t.accessToken) { Start-Sleep -Seconds (5 * $i) }
    }
    if (-not $t.accessToken) { throw "az CLI returned no token for $ResourceUrl." }
    [pscustomobject]@{ Token = $t.accessToken; ExpiresOn = [DateTimeOffset]::FromUnixTimeSeconds([long]$t.expires_on); Type = 'Bearer' }
}
Update-DoctorAz
# Az cmdlets don't pass through Get-AzAccessToken, so also refresh between statements.
$doctorTimer = [System.Timers.Timer]::new(60000)
$null = Register-ObjectEvent -InputObject $doctorTimer -EventName Elapsed -Action { try { Update-DoctorAz } catch { } }
$doctorTimer.Start()
Set-Alias -Name Get-AzAccessToken -Value Get-DoctorAccessToken -Scope Global
$env:TMP = $env:TEMP = $env:TMPDIR = Join-Path ([IO.Path]::GetTempPath()) "doctor-lab-$ResourceGroupName"
$null = New-Item -ItemType Directory -Path $env:TMP -Force
$out = & (Join-Path $Repo 'labautomation\deploy-lab.ps1') -DeploymentType resourcegroup -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName -PreferredLocation $Location -AllowedEntraUserIds $Participants
$credentials = [ordered]@{}
foreach ($item in @($out)) {
    if ($item -is [hashtable] -and $item.ContainsKey('HackboxCredential')) { $credentials[$item.HackboxCredential.name] = $item.HackboxCredential.value }
}
$credentials | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $CredentialFile -Encoding utf8
Write-Host "DOCTOR-DONE $ResourceGroupName credentials=$($credentials.Count)"
'@ | Set-Content -LiteralPath $runner -Encoding utf8

$started = Get-Date
$results = $labs | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $lab = $_
    $log = Join-Path $using:OutDir "$($lab.ResourceGroup).log"
    $cred = Join-Path $using:OutDir "$($lab.ResourceGroup)-credentials.json"
    $errLog = "$log.err"
    $idle = $using:IdleTimeoutMinutes
    $t0 = Get-Date
    $argList = @('-NoProfile', '-File', $using:runner, '-Repo', $using:repo, '-SubscriptionId', $lab.SubscriptionId,
        '-ResourceGroupName', $lab.ResourceGroup, '-Location', $lab.Location, '-Participants', ($lab.Participants -join ','),
        '-CredentialFile', $cred) | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
    $proc = Start-Process pwsh -ArgumentList $argList -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError $errLog
    $null = $proc.Handle
    # Watchdog: a rerun hung on 11 December 2026 with no child process (az/azd/bicep) and an idle log for 30+ minutes.
    $hung = $false; $lastActivity = Get-Date; $lastSize = -1
    while (-not $proc.WaitForExit(30000)) {
        $size = (Get-Item -LiteralPath $log, $errLog -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        $children = if ($IsWindows) { @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($proc.Id)" -ErrorAction SilentlyContinue | Where-Object Name -ne 'conhost.exe') } else { @() }
        if ($size -ne $lastSize -or $children.Count) { $lastActivity = Get-Date; $lastSize = $size }
        if (((Get-Date) - $lastActivity).TotalMinutes -ge $idle) {
            Write-Host "[doctor] $($lab.ResourceGroup): no output and no child process for $idle min; stopping PID $($proc.Id)"
            $proc.Kill($true)
            $hung = $true; break
        }
    }
    if (Test-Path -LiteralPath $errLog) { Get-Content -LiteralPath $errLog | Add-Content -LiteralPath $log; Remove-Item -LiteralPath $errLog }
    $ok = -not $hung -and $proc.ExitCode -eq 0 -and (Select-String -LiteralPath $log -Pattern "DOCTOR-DONE $($lab.ResourceGroup)" -Quiet)
    $status = if ($hung) { 'Hung' } elseif ($ok) { 'Succeeded' } else { 'Failed' }
    Write-Host "[doctor] $($lab.ResourceGroup): $status after $([int]((Get-Date) - $t0).TotalMinutes) min (log $log)"
    [pscustomobject]@{ ResourceGroup = $lab.ResourceGroup; SubscriptionId = $lab.SubscriptionId; Status = $status; Log = $log; Credentials = $(if ($ok) { $cred }) }
}

foreach ($r in @($results | Where-Object Status -eq 'Succeeded')) {
    $id = "/subscriptions/$($r.SubscriptionId)/resourceGroups/$($r.ResourceGroup)"
    $current = az tag list --resource-id $id -o json | ConvertFrom-Json
    $existing = if ($current.properties.tags -and $current.properties.tags.PSObject.Properties['DoctorFixed']) { $current.properties.tags.DoctorFixed } else { '' }
    $value = (@($existing -split ',' | Where-Object { $_ }) + 'lab-rerun' | Select-Object -Unique) -join ','
    $null = az tag update --resource-id $id --operation Merge --tags "DoctorFixed=$value" -o none
}
$results | Format-Table ResourceGroup, Status, Log -AutoSize | Out-Host
$succeeded = @($results | Where-Object Status -eq 'Succeeded' | ForEach-Object ResourceGroup)
if ($succeeded.Count -and -not $SkipFollowUp) {
    # A rerun doesn't seed SupportCalls (#98), and a core rerun puts mcp-time back on Docker Hub (#96).
    Write-Host "[doctor] Follow-up on $($succeeded.Count) rerun labs: SupportCalls seed and mcp-time image."
    & (Join-Path $PSScriptRoot 'fix-support-calls-seed.ps1') -ResourceGroup $succeeded -Fix -OutDir (Join-Path $OutDir 'support-calls-seed') | Out-Host
    & (Join-Path $PSScriptRoot 'fix-mcp-image.ps1') -ResourceGroup $succeeded -Fix -OutDir (Join-Path $OutDir 'mcp-image') | Out-Host
}
$report = Join-Path $OutDir 'report.json'
$results | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $report -Encoding utf8
Write-Host "[doctor] $(@($results | Where-Object Status -eq 'Succeeded').Count)/$(@($results).Count) labs rerun in $([int]((Get-Date) - $started).TotalMinutes) min. Report: $report. Verify with check-labs.ps1 -Only."
