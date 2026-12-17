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
# partial lab never published them. On Windows a watchdog stops an idle lab (-IdleTimeoutMinutes) and reports it as
# Hung; rerun it with a fresh -OutDir. Successful labs then get the SupportCalls seed and mcp-time image fixes.
param(
    [string]$ManagementGroup,
    # Unique names in the selected event or /subscriptions/<id>/resourceGroups/<name> ids.
    [Parameter(Mandatory = $true)] [string[]]$ResourceGroup,
    [switch]$Fix,
    [int]$ThrottleLimit = 4,
    [ValidateRange(0, 1440)] [int]$SkipActiveMinutes = 15,
    # Windows only: stop an idle rerun only when we can verify it has no child processes.
    [int]$IdleTimeoutMinutes = 25,
    # Skip the follow-up fixes a rerun always needs: SupportCalls seed (#98) and the MCR mcp-time image (#96).
    [switch]$SkipFollowUp,
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-rerun-$(Get-Date -Format yyyyMMddHHmmss)")
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path
# provision-evals.ps1 compares agent instructions byte-exactly with what the event created from LF sources; a CRLF
# checkout (Windows core.autocrlf=true) fails "no compatible provisioning baseline" wherever lab3 already ran.
if ((Get-Content -Raw (Join-Path $repo 'labautomation\provision-evals.ps1')).Contains("`r`n") -and -not $env:DOCTOR_ALLOW_CRLF) {
    throw "labautomation has CRLF line endings. Run from an LF worktree: git -c core.autocrlf=false worktree add --detach <dir> HEAD (set DOCTOR_ALLOW_CRLF=1 only for labs already provisioned from CRLF)."
}
$ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
$doctorModule = (Get-DoctorShare).ModulePath
$runnerModule = Join-Path $PSScriptRoot 'DoctorRunner.psm1'

# Only participant labs: rg-labuser-* groups that hold a foundry-bootcamp-* account. Names repeat across
# subscriptions, so every lab is keyed by its subscription-qualified resource group id. -ResourceGroup takes names
# only if unambiguous, otherwise supply full /subscriptions/<id>/resourceGroups/<name> ids.
$wanted = @($ResourceGroup | ForEach-Object { $_.Trim().TrimEnd('/').ToLowerInvariant() } | Where-Object { $_ })
$foundry = (Get-DoctorLabScope -ManagementGroup $ManagementGroup -ResourceGroup $wanted -Fix:$Fix).ById
$groups = @(Invoke-DoctorResourceGraph "resourcecontainers | where type =~ 'microsoft.resources/subscriptions/resourcegroups' and name startswith 'rg-labuser-' | project id, name, subscriptionId, location" |
    ForEach-Object { $_ | Add-Member -NotePropertyName Key -NotePropertyValue ("/subscriptions/$($_.subscriptionId)/resourcegroups/$($_.name)".ToLowerInvariant()) -PassThru } |
    Where-Object { $foundry.ContainsKey($_.Key) -and ($_.Key -in $wanted -or $_.name.ToLowerInvariant() -in $wanted) })
$missing = @($wanted | Where-Object { $w = $_; -not @($groups | Where-Object { $_.Key -eq $w -or $_.name.ToLowerInvariant() -eq $w }).Count })
if ($missing.Count) { Write-Warning "Not found as an rg-labuser-* group with a foundry-bootcamp-* account: $($missing -join ', ')" }

$labs = foreach ($g in ($groups | Sort-Object name, subscriptionId)) {
    $scope = "/subscriptions/$($g.subscriptionId)/resourceGroups/$($g.name)"
    $ra = (Invoke-DoctorArm -Method GET "$scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" -ThrowOnError).Json
    $owners = @($ra.value | Where-Object {
        $_.properties.scope -eq $scope -and $_.properties.principalType -eq 'User' -and
        ($_.properties.roleDefinitionId -split '/')[-1] -eq $ownerRoleId
    } | ForEach-Object { $_.properties.principalId } | Select-Object -Unique)
    [pscustomobject]@{ Key = $g.Key; ResourceGroup = $g.name; SubscriptionId = $g.subscriptionId; Location = $g.location; Participants = $owners }
}
$labs | Format-Table ResourceGroup, SubscriptionId, Location, @{ n = 'Participants'; e = { $_.Participants -join ',' } } -AutoSize | Out-Host
$noParticipant = @($labs | Where-Object { $_.Participants.Count -eq 0 })
if ($noParticipant.Count) { throw "No participant Owner on: $($noParticipant.Key -join ', '). Nothing was changed." }
if (-not @($labs).Count) { Write-Warning 'No labs to rerun.'; return }
if (-not $Fix) { Write-Host 'Detect only. Rerun with -Fix to rerun deploy-lab.ps1 for these labs.'; return }

$null = New-Item -ItemType Directory -Path $OutDir -Force
# az CLI installs bicep under ~/.azure/bin (bicep.exe on Windows, bicep elsewhere). USERPROFILE is unset on Linux.
$userHome = [Environment]::GetFolderPath('UserProfile'); if (-not $userHome) { $userHome = $HOME }
$bicepDir = Join-Path (Join-Path $userHome '.azure') 'bin'
if (-not (Get-Command bicep -ErrorAction SilentlyContinue) -and
    ((Test-Path (Join-Path $bicepDir 'bicep.exe')) -or (Test-Path (Join-Path $bicepDir 'bicep')))) {
    $env:PATH = "$bicepDir$([IO.Path]::PathSeparator)$env:PATH"
}

# Private azd config with the runner's pinned extensions; the operator's own azd setup is left untouched.
$azdConfig = Join-Path $OutDir 'azd-config'
. (Join-Path $repo 'labautomation\azd-bootstrap.ps1')
# Installs azd when missing (Linux runner); it points AZD_CONFIG_DIR at its own directory, so set ours afterwards.
Initialize-BootcampAzd
$env:AZD_CONFIG_DIR = $azdConfig
$env:AZURE_DEV_COLLECT_TELEMETRY = 'no'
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
param([string]$Repo, [string]$SubscriptionId, [string]$ResourceGroupName, [string]$Location, [string[]]$Participants, [string]$CredentialFile, [string]$DoctorModule)
$ErrorActionPreference = 'Stop'
# pwsh -File hands "-Participants a,b" over as one string.
$Participants = @($Participants | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
Import-Module $DoctorModule
$null = Disable-AzContextAutosave -Scope Process
$global:DoctorSubscription = $SubscriptionId
$global:DoctorExpiresOn = 0
function global:Update-DoctorAz {
    # Az cmdlets keep the token handed to Connect-AzAccount and can't refresh it. az CLI returns a cached token until
    # about 5 minutes before expiry, so a lab can start with only minutes left: reconnect whenever az has a newer one.
    # Two ARM audiences are cached separately; take the one that lives longest.
    $arm = @('https://management.azure.com/', 'https://management.core.windows.net/') | ForEach-Object {
        try { Get-DoctorTokenInfo $_ } catch { }
    } | Where-Object { $_ -and $_.Token } | Sort-Object { $_.ExpiresOn } | Select-Object -Last 1
    if (-not $arm) { if ($global:DoctorExpiresOn) { return }; throw 'az CLI returned no token. Run az login.' }
    if ($arm.ExpiresOn.ToUnixTimeSeconds() -le $global:DoctorExpiresOn) { return }
    $account = az account show -o json | ConvertFrom-Json
    $graph = Get-DoctorToken graph
    $null = Connect-AzAccount -AccessToken $arm.Token -MicrosoftGraphAccessToken $graph -AccountId $account.user.name `
        -Tenant $account.tenantId -Subscription $global:DoctorSubscription -Scope Process -WarningAction SilentlyContinue
    $global:DoctorExpiresOn = $arm.ExpiresOn.ToUnixTimeSeconds()
}
function global:Get-DoctorAccessToken {
    param([string]$ResourceUrl = 'https://management.azure.com/', [string]$ResourceTypeName, [switch]$AsSecureString, [string]$TenantId)
    if ($global:DoctorExpiresOn - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -lt 600) { Update-DoctorAz }
    # DoctorCommon caches per audience and retries the az CLI when parallel labs contend on its MSAL cache lock.
    $t = Get-DoctorTokenInfo $ResourceUrl
    [pscustomobject]@{ Token = $t.Token; ExpiresOn = $t.ExpiresOn; Type = 'Bearer' }
}
Update-DoctorAz
# Az cmdlets don't pass through Get-AzAccessToken, so also refresh between statements.
$doctorTimer = [System.Timers.Timer]::new(60000)
$null = Register-ObjectEvent -InputObject $doctorTimer -EventName Elapsed -Action { try { Update-DoctorAz } catch { } }
$doctorTimer.Start()
Set-Alias -Name Get-AzAccessToken -Value Get-DoctorAccessToken -Scope Global
$env:TMP = $env:TEMP = $env:TMPDIR = Join-Path ([IO.Path]::GetTempPath()) "doctor-lab-$SubscriptionId-$ResourceGroupName"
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
    $log = Join-Path $using:OutDir "$($lab.SubscriptionId)-$($lab.ResourceGroup).log"
    $cred = Join-Path $using:OutDir "$($lab.SubscriptionId)-$($lab.ResourceGroup)-credentials.json"
    $errLog = "$log.err"
    $idle = $using:IdleTimeoutMinutes
    $t0 = Get-Date
    $argList = @('-NoProfile', '-File', $using:runner, '-Repo', $using:repo, '-SubscriptionId', $lab.SubscriptionId,
        '-ResourceGroupName', $lab.ResourceGroup, '-Location', $lab.Location, '-Participants', ($lab.Participants -join ','),
        '-CredentialFile', $cred, '-DoctorModule', $using:doctorModule) | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
    try {
        Import-Module $using:doctorModule -ErrorAction Stop
        Import-Module $using:runnerModule -ErrorAction Stop
        $id = "/subscriptions/$($lab.SubscriptionId)/resourceGroups/$($lab.ResourceGroup)"
        $null = Get-DoctorLabScope -ManagementGroup $using:ManagementGroup -ResourceGroup $id -Fix
        $response = Invoke-DoctorArm "$id/providers/Microsoft.Resources/deployments?api-version=2021-04-01" -ThrowOnError
        $block = Test-DoctorDeploymentActive -Deployments @($response.Json.value) -Minutes $using:SkipActiveMinutes
        if ($block) { throw "Busy: $($block.Name) $($block.State) at $($block.Timestamp)" }
    } catch {
        Write-Warning "$($lab.ResourceGroup): skipping rerun: $_"
        return [pscustomobject]@{ ResourceGroup = $lab.ResourceGroup; SubscriptionId = $lab.SubscriptionId; Status = 'Skipped'; Reason = "$_"; Log = $null; Credentials = $null }
    }
    $proc = Start-Process pwsh -ArgumentList $argList -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError $errLog
    $null = $proc.Handle
    # Watchdog: a rerun hung on 11 December 2026 with no child process (az/azd/bicep) and an idle log for 30+ minutes.
    $hung = $false; $lastActivity = Get-Date; $lastSize = -1
    while (-not $proc.WaitForExit(30000)) {
        if (!$IsWindows) { continue }
        $size = (Get-Item -LiteralPath $log, $errLog -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        try { $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($proc.Id)" -ErrorAction Stop | Where-Object Name -ne 'conhost.exe') }
        catch { $lastActivity = Get-Date; continue }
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
    $path = "/subscriptions/$($r.SubscriptionId)/resourceGroups/$($r.ResourceGroup)/providers/Microsoft.Resources/tags/default?api-version=2021-04-01"
    try {
        $current = (Invoke-DoctorArm -Method GET $path -ThrowOnError).Json
        $existing = if ($current.properties.tags -and $current.properties.tags.PSObject.Properties['DoctorFixed']) { $current.properties.tags.DoctorFixed } else { '' }
        $value = (@($existing -split ',' | Where-Object { $_ }) + 'lab-rerun' | Select-Object -Unique) -join ','
        $null = Invoke-DoctorArm -Method PATCH $path -Body @{ operation = 'Merge'; properties = @{ tags = @{ DoctorFixed = $value } } } -ThrowOnError
    } catch { Write-Warning "$($r.ResourceGroup) ($($r.SubscriptionId)): could not tag DoctorFixed: $_" }
}
$report = Join-Path $OutDir 'report.json'
$results | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $report -Encoding utf8
$results | Format-Table ResourceGroup, SubscriptionId, Status, Log -AutoSize | Out-Host
$succeeded = @($results | Where-Object Status -eq 'Succeeded' | ForEach-Object { "/subscriptions/$($_.SubscriptionId)/resourceGroups/$($_.ResourceGroup)" })
if ($succeeded.Count -and -not $SkipFollowUp) {
    $cooldown = [datetime]::UtcNow.AddMinutes($SkipActiveMinutes)
    # A rerun doesn't seed SupportCalls (#98), and a core rerun puts mcp-time back on Docker Hub (#96).
    Write-Host "[doctor] Follow-up on $($succeeded.Count) rerun labs: SupportCalls seed and mcp-time image."
    & (Join-Path $PSScriptRoot 'fix-support-calls-seed.ps1') -ManagementGroup $ManagementGroup -ResourceGroup $succeeded -Fix -OutDir (Join-Path $OutDir 'support-calls-seed') | Out-Host
    while ([datetime]::UtcNow -lt $cooldown) {
        $seconds = [Math]::Ceiling(($cooldown - [datetime]::UtcNow).TotalSeconds)
        Write-Host "[doctor] Waiting for rerun cooldown before MCP follow-up: $seconds s remaining."
        Start-Sleep -Seconds ([Math]::Min(60.0, $seconds))
    }
    & (Join-Path $PSScriptRoot 'fix-mcp-image.ps1') -ManagementGroup $ManagementGroup -ResourceGroup $succeeded -SkipActiveMinutes $SkipActiveMinutes -Fix -OutDir (Join-Path $OutDir 'mcp-image') | Out-Host
}
Write-Host "[doctor] $(@($results | Where-Object Status -eq 'Succeeded').Count)/$(@($results).Count) labs rerun in $([int]((Get-Date) - $started).TotalMinutes) min. Report: $report. Verify with check-labs.ps1 -Only."
