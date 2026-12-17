#Requires -Version 7.2
<#
.SYNOPSIS
    Bootcamp doctor runner: one entry point over the fault catalog (faults.json) and the existing fix-*.ps1 scripts.
.DESCRIPTION
    doctor.ps1 preflight                     Auth preflight (all audiences). Exit 1 = stop and log in again.
    doctor.ps1 faults                        The catalog: faults, tiers, runner, approval, structural issue.
    doctor.ps1 detect [-Fault x] [-Lab 383,...] [-MaxTier 0|1|2] [-Suspects]
                                             Tier 0 (Resource Graph) on all labs, higher tiers only where asked or on
                                             suspects; prints the impact matrix fault x event (affected/total).
    doctor.ps1 fix -ManagementGroup mh-lab-... -Fault x [-Ring 1|known|all] [-Lab ...] [-Approve] [-Parallel 10]
                                             Fixes in widening rings with progress every minute, skips labs with a
                                             deployment active or finished in the last 15 minutes, then re-detects.
    doctor.ps1 lab 383                       One-lab triage across all faults, then how many other labs share each.

    detect, fix and lab write a run record to runs/<yyyyMMdd-HHmmss>-<verb>-<subject>.json and regenerate the
    run table in LOG.md and STATUS.md (render-log.ps1). The doctor never fixes without 'fix'; detect and lab are
    read-only.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)] [ValidateSet('preflight', 'faults', 'detect', 'fix', 'lab')] [string]$Verb,
    # For 'lab': the lab (383, labuser-0383 or rg-labuser-0383).
    [Parameter(Position = 1)] [string[]]$Target,
    [string[]]$Fault,
    [string]$ManagementGroup,
    [string[]]$Lab,
    # detect: run tiers up to this one on all labs (0 = Resource Graph only, the default).
    [ValidateRange(0, 2)] [int]$MaxTier = 0,
    # detect: run the higher tiers on the labs tier 0 flagged.
    [switch]$Suspects,
    [ValidateSet('1', 'known', 'all')] [string]$Ring = '1',
    [switch]$Approve,
    # Labs in flight at once during a fix.
    [ValidateRange(1, 50)] [int]$Parallel = 10,
    [int]$SkipActiveMinutes = 15,
    # Ring 'known' without -Lab: at most this many affected labs.
    [int]$KnownMax = 5,
    [int]$ProgressSeconds = 60,
    # 'lab': don't size tier-1 faults across all labs.
    [switch]$NoFleet,
    [switch]$SkipPreflight,
    [switch]$NoRecord,
    [string]$RunsDir = (Join-Path $PSScriptRoot '..\runs'),
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-$(Get-Date -Format yyyyMMdd-HHmmss)-$([guid]::NewGuid().ToString('N'))")
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'DoctorRunner.psm1') -Force
. (Join-Path $PSScriptRoot 'doctor-progress.ps1')

$catalog = Get-DoctorCatalog (Join-Path $PSScriptRoot 'faults.json')
$problems = @(Test-DoctorCatalog -Catalog $catalog -ScriptsDir $PSScriptRoot)
if ($problems.Count) { throw "faults.json is invalid:`n  $($problems -join "`n  ")" }
$started = Get-Date
$RunsDir = [IO.Path]::GetFullPath($RunsDir)
$eventArgument = if ($ManagementGroup) { $ManagementGroup } else { '<event-mg-id>' }
function Write-Step([string]$Message) { Write-Host "[doctor] $Message" -ForegroundColor Cyan }

if ($Verb -eq 'faults') {
    $catalog.faults | ForEach-Object {
        [pscustomobject]@{
            Fault = $_.id; Tier = $_.tier; Runner = $_.runner
            Fix = if ($_.runner -eq 'manual') { 'manual' } elseif ($null -eq $_.fixer) { 'detect-only' } else { $_.fixer.script }
            Approval = $_.needsApproval; Tag = $_.doctorFixedTag; Issue = if ($null -ne $_.structuralIssue) { "#$($_.structuralIssue)" } else { '' }; Symptom = $_.symptom
        }
    } | Format-Table -AutoSize -Wrap | Out-String -Width 220 | Write-Host
    return
}

function Invoke-Preflight([string[]]$Skip = @()) {
    $s = @{ ManagementGroup = $ManagementGroup }
    if ($Skip.Count) { $s.Skip = $Skip }
    if ('Storage' -in $Skip -and 'Foundry' -in $Skip -and 'Search' -in $Skip) { $s.NoDiscovery = $true }
    # preflight-auth.ps1 ends with 'exit', which only leaves that script when it is called with '&'.
    & (Join-Path $PSScriptRoot 'preflight-auth.ps1') @s | Out-Host
    $LASTEXITCODE
}

if ($Verb -eq 'preflight') { exit (Invoke-Preflight) }

# ---- Shared: inventory, detection, records ------------------------------------------------------------------------

function Get-Inventory {
    $scope = Get-DoctorLabScope -ManagementGroup $ManagementGroup -Fix:($Verb -eq 'fix')
    $labs = $scope.Labs
    if (!$labs.Count) { throw 'No Foundry labs in scope.' }
    # The text-only legacy detectors cannot distinguish repeated names.
    if ($labs | Group-Object resourceGroup | Where-Object Count -gt 1) {
        throw 'Ambiguous lab names. Narrow to one -ManagementGroup or use a standalone fixer with full resource group IDs.'
    }
    $mgOf = @{}
    if ($ManagementGroup) {
        foreach ($sub in $scope.Subscriptions) { $mgOf[$sub] = $ManagementGroup }
    } else {
        Invoke-DoctorResourceGraph "resourcecontainers | where type =~ 'microsoft.resources/subscriptions' | project subscriptionId, mg = tostring(properties.managementGroupAncestorsChain[0].name)" | ForEach-Object { $mgOf[$_.subscriptionId] = $_.mg }
    }
    $platforms = @(Invoke-DoctorResourceGraph "resourcecontainers | where type =~ 'microsoft.resources/subscriptions/resourcegroups' and name =~ 'rg-ai-platform' | project subscriptionId" -Subscription $scope.Subscriptions)
    $events = @(Get-DoctorEventMap -Labs $labs -MgOf $mgOf -Platforms $platforms)
    $eventOf = @{}; foreach ($e in $events) { foreach ($g in $e.Rgs) { $eventOf[$g] = $e.Name } }
    [pscustomobject]@{ Labs = $labs; Events = $events; EventOf = $eventOf }
}

$aiCatalog = Join-Path $PSScriptRoot '..\..\..\..\labautomation\ai-platform\ai-platform-catalog.json'
$expectedProjectRoles = if (Test-Path $aiCatalog) { $c = Get-Content $aiCatalog -Raw | ConvertFrom-Json; @($c.aliases).Count + @($c.toolServers).Count } else { 3 }

function Invoke-Detection {
    <# Runs detectors as parallel thread jobs. -Items: @{ Fault = <catalog entry>; Labs = <inventory rows>; All = <bool> }. #>
    param([object[]]$Items, $Inventory, [string]$Phase)
    $jobs = [Collections.Generic.List[object]]::new()
    $results = [Collections.Generic.List[object]]::new()
    foreach ($it in $Items) {
        $f = $it.Fault; $d = $f.detector
        $calls = if ((Get-DoctorProp $d 'perEvent') -eq $true) {
            foreach ($e in $Inventory.Events) {
                $labs = @($it.Labs | Where-Object { $_.resourceGroup -in $e.Rgs })
                if (-not $labs.Count) { continue }
                if (-not $e.Platform) {
                    foreach ($l in $labs) { $results.Add((New-DoctorResult $l.resourceGroup $l.subscriptionId $f.id 'affected' "event $($e.Name) ($($e.Mg)) has no rg-ai-platform")) }
                    continue
                }
                @{ Name = "$($f.id)-$($e.Name)"; Labs = $labs; Vars = @{ platformSubscriptionId = $e.Platform; labSubscriptionIds = $e.Subs }; All = $it.All }
            }
        } else { @{ Name = $f.id; Labs = @($it.Labs); Vars = @{}; All = $it.All } }
        foreach ($c in $calls) {
            $dir = Join-Path $OutDir "$Phase\$($c.Name)"
            $null = New-Item -ItemType Directory -Force -Path $dir
            $c.Vars.outDir = $dir
            $splat = [hashtable](ConvertTo-DoctorSplat -Arguments @($d.args) -Vars $c.Vars)
            if (!$c.Labs.Count) { continue }
            $splat.ManagementGroup = $ManagementGroup
            $splat.ResourceGroup = @($c.Labs | ForEach-Object { "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)" })
            $job = Start-ThreadJob -Name $c.Name -ThrottleLimit 8 -ArgumentList (Join-Path $PSScriptRoot $d.script), $splat {
                param($path, $splat) & $path @splat
            }
            $jobs.Add([pscustomobject]@{ Job = $job; Fault = $f; Labs = $c.Labs; Dir = $dir })
        }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $running = @($jobs | Where-Object { $_.Job.State -in 'NotStarted', 'Running' })
        if (-not $running.Count) { break }
        Write-Step ("{0:mm\:ss} detecting: {1}" -f $sw.Elapsed, (($running.Job.Name) -join ', '))
        $null = Wait-Job -Job $running.Job -Any -Timeout 15
    }
    foreach ($j in $jobs) {
        $failed = $j.Job.State -ne 'Completed' -or $j.Job.Error.Count
        $out = @(Receive-Job $j.Job -ErrorAction Continue *>&1)
        $out | ForEach-Object { "$_" } | Set-Content (Join-Path $j.Dir 'output.log')
        if ($failed) {
            $reason = [string]$j.Job.JobStateInfo.Reason
            if (-not $reason) { $reason = (@($out | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) | Select-Object -Last 1 | ForEach-Object { "$_" }) }
            foreach ($l in $j.Labs) { $results.Add((New-DoctorResult $l.resourceGroup $l.subscriptionId $j.Fault.id 'error' "detector failed: $reason")) }
        } else {
            try {
                foreach ($r in ConvertFrom-DoctorDetector -Adapter $j.Fault.detector.adapter -Fault $j.Fault.id -Labs $j.Labs -Output $out -OutDir $j.Dir -ExpectedProjectRoles $expectedProjectRoles) { $results.Add($r) }
            } catch {
                foreach ($l in $j.Labs) { $results.Add((New-DoctorResult $l.resourceGroup $l.subscriptionId $j.Fault.id 'error' "adapter: $($_.Exception.Message)")) }
            }
        }
        Remove-Job $j.Job -Force
    }
    Write-Step ("detection ({0}) took {1:N0} s; logs in {2}" -f $Phase, $sw.Elapsed.TotalSeconds, (Join-Path $OutDir $Phase))
    $results.ToArray()
}

function Get-Counts([object[]]$Results, $Inventory, [string[]]$FleetFaults) {
    $counts = Measure-DoctorResults -Results $Results -EventOf $Inventory.EventOf
    foreach ($k in @($counts.Keys)) { $counts[$k].fleet = !$ManagementGroup -and $k -in $FleetFaults }
    $counts
}

function Get-Who {
    try { (az account show -o json --only-show-errors | ConvertFrom-Json).user.name } catch { "$env:USERNAME" }
}

function Save-Record([System.Collections.IDictionary]$Record, [string]$Subject) {
    if ($NoRecord) { return }
    if ($ManagementGroup) { $Subject = "$ManagementGroup-$Subject" }
    $path = Save-DoctorRunRecord -Record $Record -RunsDir $RunsDir -Name (Get-DoctorRunRecordName $started $Verb $Subject)
    Write-Step "Run record: $path"
    & (Join-Path $PSScriptRoot 'render-log.ps1') -RunsDir $RunsDir | Out-Null
    Write-Step 'LOG.md run table and STATUS.md regenerated (render-log.ps1).'
}

function New-Record([string[]]$Faults, $Inventory, [hashtable]$Extra) {
    $r = [ordered]@{
        schemaVersion = 1; verb = $Verb; faults = @($Faults); ring = $null; managementGroup = $ManagementGroup
        who = Get-Who; startedAt = $started.ToString('o'); finishedAt = (Get-Date).ToString('o')
        args = [ordered]@{}
        scope = [ordered]@{ labs = @($Inventory.Labs).Count; events = @($Inventory.Events | ForEach-Object { [ordered]@{ name = $_.Name; mg = $_.Mg; platform = $_.Platform; labs = @($_.Rgs).Count } }) }
        artifacts = $OutDir
    }
    foreach ($k in $script:BoundArgs.Keys) { $r.args[$k] = $script:BoundArgs[$k] }
    foreach ($k in $Extra.Keys) { $r[$k] = $Extra[$k] }
    $r
}
$script:BoundArgs = [ordered]@{}
foreach ($k in $PSBoundParameters.Keys) { $v = $PSBoundParameters[$k]; $script:BoundArgs[$k] = if ($v -is [switch]) { $v.IsPresent } else { $v } }

function Get-PreflightSkip([object[]]$Faults) {
    $skip = @('Graph', 'Foundry', 'Search')
    if (-not @($Faults | Where-Object { $_.tier -eq 2 -and $_.runner -eq 'auto' }).Count) { $skip += 'Storage' }
    $skip
}

function Show-Matrix($Counts, $Inventory) {
    Write-Host ''
    Format-DoctorMatrix -Counts $Counts -Events @($Inventory.Events.Name) -Catalog $catalog | ForEach-Object { Write-Host $_ }
    Write-Host ''
    Write-Host ('Events: ' + ((@($Inventory.Events) | ForEach-Object { "$($_.Name)=$($_.Mg) ($(@($_.Rgs).Count) labs$(if (-not $_.Platform) { ', no rg-ai-platform' }))" }) -join '; '))
}

function Show-Errors([object[]]$Results) {
    foreach ($g in @($Results | Where-Object Status -eq 'error' | Group-Object Fault)) {
        $first = @($g.Group | Group-Object Detail | Sort-Object Count -Descending | Select-Object -First 3)
        foreach ($d in $first) { Write-Warning "$($g.Name): $($d.Count) lab(s) error: $($d.Name) [$((@($d.Group.ResourceGroup | Select-Object -First 5) -replace 'rg-labuser-', '') -join ' ')]" }
    }
}

function Get-ArmDeployments([object[]]$Labs) {
    $doctor = Get-DoctorShare
    $null = Get-DoctorToken arm
    $map = @{}
    $rows = @($Labs | ForEach-Object -ThrottleLimit $Parallel -Parallel {
        $d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d
        $r = Invoke-DoctorArm "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)/providers/Microsoft.Resources/deployments?api-version=2021-04-01"
        [pscustomobject]@{ Sub = $_.subscriptionId; Rg = $_.resourceGroup; Status = $r.Status; Deployments = @(if ($r.Status -eq 200 -and $r.Json) { $r.Json.value }) }
    })
    foreach ($row in $rows) { $map["$($row.Sub)/$($row.Rg)"] = $row }
    $map
}

# ---- detect --------------------------------------------------------------------------------------------------------

function Invoke-DetectPlan($Inventory, [object[]]$Plan, [string[]]$LabRgs) {
    $labRows = @($Inventory.Labs | Where-Object { $_.resourceGroup -in $LabRgs })
    $phase1 = foreach ($p in @($Plan | Where-Object Scope -in 'all', 'labs')) {
        @{ Fault = (Get-DoctorFault $catalog $p.Fault); Labs = $(if ($p.Scope -eq 'all') { $Inventory.Labs } else { $labRows }); All = $p.Scope -eq 'all' }
    }
    $results = @(if (@($phase1).Count) { Invoke-Detection -Items @($phase1) -Inventory $Inventory -Phase 'detect' })
    $suspectPlan = @($Plan | Where-Object Scope -eq 'suspects')
    if ($suspectPlan.Count) {
        $suspects = @(Get-DoctorSuspect -Results $results)
        Write-Step "Suspects from tier 0: $($suspects.Count) labs."
        if ($suspects.Count) {
            $rows = @($Inventory.Labs | Where-Object { $_.resourceGroup -in $suspects })
            $phase2 = foreach ($p in $suspectPlan) { @{ Fault = (Get-DoctorFault $catalog $p.Fault); Labs = $rows; All = $false } }
            $results += @(Invoke-Detection -Items @($phase2) -Inventory $Inventory -Phase 'suspects')
        }
    }
    $results
}

if ($Verb -eq 'detect') {
    $LabRgs = @(if ($Lab) { Resolve-DoctorLabName $Lab })
    if ($Fault) { foreach ($x in $Fault) { $null = Get-DoctorFault $catalog $x } }
    $plan = @(Get-DoctorDetectPlan -Catalog $catalog -Fault $Fault -Lab $LabRgs -MaxTier $MaxTier -Suspects:$Suspects)
    if (-not $SkipPreflight) {
        $runFaults = @($plan | Where-Object Scope -notin 'manual', 'not-run' | ForEach-Object { Get-DoctorFault $catalog $_.Fault })
        if (Invoke-Preflight (Get-PreflightSkip $runFaults)) { throw 'Auth preflight failed; run the az login command above, then rerun.' }
    }
    $inv = Get-Inventory
    Write-Step "Foundry labs: $(@($inv.Labs).Count) in $(@($inv.Events).Count) events."
    $results = @(Invoke-DetectPlan $inv $plan $LabRgs)
    $fleet = @($plan | Where-Object Scope -eq 'all' | ForEach-Object Fault)
    $counts = Get-Counts $results $inv $fleet
    Show-Matrix $counts $inv
    Show-Errors $results
    foreach ($p in @($plan | Where-Object Scope -eq 'not-run')) { Write-Host "  not run (tier $($p.Tier)): $($p.Fault). Add -MaxTier $($p.Tier), -Suspects, -Lab or -Fault $($p.Fault)." }
    foreach ($p in @($plan | Where-Object Scope -eq 'manual')) { $m = (Get-DoctorFault $catalog $p.Fault).manual; Write-Host "  manual: $($p.Fault): $($m.detect)" }
    foreach ($k in @($counts.Keys | Where-Object { $counts[$_].affected })) {
        $f = Get-DoctorFault $catalog $k
        if ($f.runner -eq 'auto' -and $null -ne $f.fixer) { Write-Host "  next: doctor.ps1 fix -ManagementGroup $eventArgument -Fault $k -Ring 1$(if ($f.needsApproval) { ' -Approve   # needs approval' })" }
    }
    $subject = if ($Fault) { $Fault -join '+' } elseif ($LabRgs) { 'labs' } else { "tier$MaxTier" }
    Save-Record (New-Record @($counts.Keys) $inv @{
        counts = $counts; plan = $plan
        results = @($results | Where-Object Status -ne 'ok')
    }) $subject
    return
}

# ---- lab -----------------------------------------------------------------------------------------------------------

if ($Verb -eq 'lab') {
    if (-not $Target) { throw 'Usage: doctor.ps1 lab <383 | labuser-0383 | rg-labuser-0383>' }
    $rgs = @(Resolve-DoctorLabName $Target)
    $plan = @(Get-DoctorDetectPlan -Catalog $catalog -Lab $rgs)
    if (-not $SkipPreflight) {
        if (Invoke-Preflight (Get-PreflightSkip @($catalog.faults))) { throw 'Auth preflight failed; run the az login command above, then rerun.' }
    }
    $inv = Get-Inventory
    $missing = @($rgs | Where-Object { $_ -notin $inv.Labs.resourceGroup })
    if ($missing.Count) { Write-Warning "Not a Foundry lab (no rg-labuser-* with a foundry-bootcamp-* account): $($missing -join ', ')" }
    $rgs = @($rgs | Where-Object { $_ -in $inv.Labs.resourceGroup })
    if (-not $rgs.Count) { return }
    foreach ($rg in $rgs) { Write-Step "Lab $rg, event $($inv.EventOf[$rg]); all faults." }
    $results = @(Invoke-DetectPlan $inv $plan $rgs)

    $found = @($results | Where-Object { $_.ResourceGroup -in $rgs -and $_.Status -in 'affected', 'error' })
    $fleet = @($plan | Where-Object Scope -eq 'all' | ForEach-Object Fault)
    # Size tier-1 faults this lab has across all labs; tier 0 already ran fleet-wide.
    $size = @($found | Where-Object Status -eq 'affected' | ForEach-Object Fault | Sort-Object -Unique | ForEach-Object { Get-DoctorFault $catalog $_ } | Where-Object { $_.tier -eq 1 -and $_.id -notin $fleet })
    if ($size.Count -and -not $NoFleet) {
        Write-Step "Sizing across all labs: $($size.id -join ', ')"
        $more = Invoke-Detection -Items @($size | ForEach-Object { @{ Fault = $_; Labs = $inv.Labs; All = $true } }) -Inventory $inv -Phase 'fleet'
        $results = @($results | Where-Object { $_.Fault -notin $size.id }) + @($more)
        $fleet += @($size.id)
    }
    $counts = Get-Counts $results $inv $fleet
    Write-Host ''
    foreach ($rg in $rgs) {
        Write-Host "== $rg ($($inv.EventOf[$rg])) =="
        foreach ($f in $catalog.faults) {
            $r = $results | Where-Object { $_.ResourceGroup -eq $rg -and $_.Fault -eq $f.id } | Select-Object -First 1
            $status = if ($r) { $r.Status } elseif ($f.runner -eq 'manual') { 'manual' } else { '-' }
            $share = ''
            if ($r -and $r.Status -eq 'affected') {
                if ($f.id -in $fleet) {
                    $c = $counts[$f.id]
                    $share = "shared: $($c.affected)/$($c.total) labs (" + (($c.byEvent.Keys | Where-Object { $c.byEvent[$_].affected } | ForEach-Object { "$_ $($c.byEvent[$_].affected)/$($c.byEvent[$_].total)" }) -join ', ') + ')'
                } else { $share = "size it: doctor.ps1 detect -Fault $($f.id) (tier $($f.tier))" }
            }
            $detail = if ($r) { $r.Detail } elseif ($f.runner -eq 'manual') { $f.manual.detect -replace '<rg-labuser-NNNN,\.\.\.>', $rg } else { '' }
            Write-Host ('  {0,-22} {1,-9} {2} {3}' -f $f.id, $status, $detail, $share)
        }
    }
    foreach ($id in @($found | Where-Object Status -eq 'affected' | ForEach-Object Fault | Sort-Object -Unique)) {
        $f = Get-DoctorFault $catalog $id
        if ($f.runner -ne 'auto' -or $null -eq $f.fixer) { continue }
        $approve = if ($f.needsApproval) { ' -Approve   # needs approval' } else { '' }
        Write-Host "  fix: doctor.ps1 fix -ManagementGroup $eventArgument -Fault $id -Ring 1 -Lab $(($rgs -replace 'rg-labuser-', '') -join ',')$approve; then -Ring known / all if shared"
        if ($f.structuralIssue) { Write-Host "       structural: #$($f.structuralIssue)" }
    }
    Save-Record (New-Record @($counts.Keys) $inv @{
        labs = $rgs; counts = $counts
        results = @($results | Where-Object { $_.Status -ne 'ok' -and ($_.ResourceGroup -in $rgs -or $_.Status -eq 'affected') })
    }) ($rgs -replace 'rg-labuser-', '' -join '+')
    return
}

# ---- fix -----------------------------------------------------------------------------------------------------------

if ($Verb -eq 'fix') {
    if (@($Fault).Count -ne 1) { throw 'fix takes exactly one -Fault.' }
    $f = Get-DoctorFault $catalog $Fault[0]
    $gate = Test-DoctorApprovalGate -Fault $f -Approve:$Approve
    if (-not $gate.Allowed) { throw $gate.Reason }
    if (!$ManagementGroup) { throw 'Fix requires -ManagementGroup mh-lab-<id>.' }
    if ($Target) { throw 'Use -Lab, not a positional target, for fix.' }
    $ringGate = Test-DoctorRingGate -Ring $Ring -Fault $f.id -Records (Get-DoctorRunRecords $RunsDir) -ManagementGroup $ManagementGroup
    if (-not $ringGate.Allowed) { throw $ringGate.Reason }
    if (-not $SkipPreflight) { if (Invoke-Preflight (Get-PreflightSkip @($f))) { throw 'Auth preflight failed; run the az login command above, then rerun.' } }
    $inv = Get-Inventory
    $LabRgs = @(if ($Lab) { Resolve-DoctorLabName $Lab })

    # 1. Fresh detection: the named labs for rings 1/known, otherwise (and always for tier 0) all labs.
    if ($PSBoundParameters.ContainsKey('Lab') -and (!$LabRgs.Count -or @($LabRgs | Where-Object { $_ -notin $inv.Labs.resourceGroup }).Count)) {
        throw 'Every requested lab must exist in the selected Foundry event.'
    }
    $all = $f.tier -eq 0 -or -not $LabRgs.Count -or $Ring -eq 'all'
    $scopeLabs = @($inv.Labs | Where-Object { $all -or $_.resourceGroup -in $LabRgs })
    $before = @(Invoke-Detection -Items @(@{ Fault = $f; Labs = $scopeLabs; All = $all }) -Inventory $inv -Phase 'before')
    $beforeCounts = Get-Counts $before $inv @(if ($all) { $f.id })
    Show-Matrix $beforeCounts $inv
    Show-Errors $before
    if ($before.Count -ne $scopeLabs.Count -or @($before | Where-Object Status -eq 'error').Count) {
        throw 'Incomplete detection. Resolve the reported errors before attempting a repair.'
    }
    $affected = @($before | Where-Object Status -eq 'affected' | ForEach-Object ResourceGroup)
    $ringRgs = @(Select-DoctorRing -Ring $Ring -Affected $affected -Lab $LabRgs -KnownMax $KnownMax)
    $notAffected = @($LabRgs | Where-Object { $_ -notin $affected })
    if ($notAffected.Count) { Write-Step "Not affected now, left alone: $($notAffected -join ', ')" }
    $record = @{ ring = $Ring; counts = $beforeCounts; before = $beforeCounts; after = [ordered]@{}; results = @(); deployments = @() }
    if (-not $ringRgs.Count) {
        Write-Step "Nothing to fix for $($f.id) in ring $Ring."
        $record.note = 'nothing to fix'
        $record.after[$f.id] = [ordered]@{ total = 0; ok = 0; affected = 0; fixed = 0; skipped = 0; error = 0 }
        Save-Record (New-Record @($f.id) $inv $record) "$($f.id)-ring$Ring"
        return
    }
    $ringBefore = @($before | Where-Object { $_.ResourceGroup -in $ringRgs })
    Write-Step "Ring $Ring of $($f.id): $($ringRgs.Count) lab(s): $((@($ringRgs | Select-Object -First 12) -replace 'rg-labuser-', '') -join ' ')$(if ($ringRgs.Count -gt 12) { ' ...' })"

    # 2. Don't race others: skip labs with a deployment active or finished in the last -SkipActiveMinutes.
    $ringLabs = @($inv.Labs | Where-Object { $_.resourceGroup -in $ringRgs })
    $deps = Get-ArmDeployments $ringLabs
    $skipped = @{}
    $nowUtc = [datetime]::UtcNow
    foreach ($l in $ringLabs) {
        $row = $deps["$($l.subscriptionId)/$($l.resourceGroup)"]
        if ($row.Status -ne 200) { $skipped[$l.resourceGroup] = "could not list deployments (HTTP $($row.Status))"; continue }
        $block = Test-DoctorDeploymentActive -Deployments $row.Deployments -Now $nowUtc -Minutes $SkipActiveMinutes
        if ($block) { $skipped[$l.resourceGroup] = "deployment $($block.Name) $($block.State) at $($block.Timestamp)" }
    }
    foreach ($k in $skipped.Keys) { Write-Step "skip ${k}: $($skipped[$k])" }
    $todo = @($ringLabs | Where-Object { -not $skipped.ContainsKey($_.resourceGroup) })

    # 3. Fix in units, -Parallel labs in flight, progress every -ProgressSeconds.
    $unit = $f.fixer.unit
    $units = [Collections.Generic.List[object]]::new()
    $fixDir = Join-Path $OutDir 'fix'
    $null = New-Item -ItemType Directory -Force -Path $fixDir
    foreach ($batch in Get-DoctorFixBatch -Labs $todo -Fixer $f.fixer -Parallel $Parallel) {
        $throttle = $batch.Throttle
        $vars = @{}
        if ($unit -eq 'event') {
            if ($inv.Events.Count -ne 1) { throw 'Expected exactly one event for a platform repair.' }
            $e = $inv.Events[0]
            if (!$e.Platform) {
                foreach ($l in $batch.Labs) { $skipped[$l.resourceGroup] = "event $($e.Name) has no rg-ai-platform: review a separate event-wide platform deployment" }
                continue
            }
            $vars = @{ platformSubscriptionId = $e.Platform; labSubscriptionIds = $e.Subs }
        }
        $units.Add(@{ Name = "$($f.id)-$($units.Count + 1)"; Labs = @($batch.Labs.resourceGroup); Vars = $vars })
    }
    foreach ($u in $units) {
        $u.Dir = Join-Path $fixDir $u.Name
        $null = New-Item -ItemType Directory -Force -Path $u.Dir
        $u.Vars.outDir = $u.Dir
        $s = [hashtable](ConvertTo-DoctorSplat -Arguments @($f.fixer.args) -Vars $u.Vars)
        $s.ManagementGroup = $ManagementGroup
        if ($unit -eq 'event') { $s.ThrottleLimit = $Parallel }
        $s.ResourceGroup = @($ringLabs | Where-Object { $_.resourceGroup -in $u.Labs } | ForEach-Object { "/subscriptions/$($_.subscriptionId)/resourceGroups/$($_.resourceGroup)" })
        $u.Splat = $s
        $u.Script = Join-Path $PSScriptRoot $f.fixer.script
    }
    $unitResults = @{}
    if ($units.Count) {
        Write-Step "Fixing $($todo.Count) lab(s) in $($units.Count) unit(s) of '$unit', $throttle at a time; progress every $ProgressSeconds s ($fixDir\progress.json)"
        $wave = [hashtable]::Synchronized(@{ Stop = $false })
        $job = $units | ForEach-Object -ThrottleLimit $throttle -AsJob -Parallel {
            $u = $_; $splat = $u.Splat
            $state = $using:wave
            $result = 'ran'
            $log = try {
                if ($state.Stop) { throw 'Previous event wave did not complete safely.' }
                Import-Module (Join-Path (Split-Path $u.Script) 'DoctorCommon.psm1')
                Import-Module (Join-Path (Split-Path $u.Script) 'DoctorRunner.psm1')
                foreach ($id in $splat.ResourceGroup) {
                    $response = Invoke-DoctorArm "$id/providers/Microsoft.Resources/deployments?api-version=2021-04-01" -ThrowOnError
                    if (Test-DoctorDeploymentActive -Deployments @($response.Json.value) -Minutes $using:SkipActiveMinutes) {
                        throw "Deployment started while queued: $id"
                    }
                }
                & $u.Script @splat *>&1 | ForEach-Object { "$_" }
            } catch {
                if ($using:unit -eq 'event') { $state.Stop = $true }
                $result = "error: $($_.Exception.Message)"; "$_"
            }
            $log | Set-Content (Join-Path $u.Dir 'output.log')
            foreach ($rg in $u.Labs) { [pscustomobject]@{ ResourceGroup = $rg; Result = $result } }
        }
        $ran = Watch-DoctorJob -Job $job -Total $todo.Count -Label $f.id -IntervalSeconds $ProgressSeconds -ProgressFile (Join-Path $fixDir 'progress.json')
        foreach ($r in @($ran)) { $unitResults[$r.ResourceGroup] = $r.Result }
    }

    # 4. Verify: re-detect the ring (after the catalog's settle time for Resource Graph lag).
    $settle = [int](Get-DoctorProp $f.verify 'settleSeconds' 0)
    $recheck = @($ringLabs | Where-Object { -not $skipped.ContainsKey($_.resourceGroup) })
    $after = @()
    if ($recheck.Count) {
        if ($settle) { Write-Step "Waiting $settle s for Resource Graph before re-detecting."; Start-Sleep -Seconds $settle }
        $after = @(Invoke-Detection -Items @(@{ Fault = $f; Labs = $recheck; All = $false }) -Inventory $inv -Phase 'after')
    }
    $final = @(Resolve-DoctorFixOutcome -Fault $f.id -Before $ringBefore -Skipped $skipped -UnitResults $unitResults -After $after)
    $afterCounts = Measure-DoctorResults -Results $final -EventOf $inv.EventOf
    $deployments = @()
    $fixedLabs = @($inv.Labs | Where-Object { $_.resourceGroup -in @($final | Where-Object Status -ne 'skipped' | ForEach-Object ResourceGroup) })
    if ($fixedLabs.Count) {
        $since = $started.ToUniversalTime()
        $now = Get-ArmDeployments $fixedLabs
        foreach ($k in $now.Keys) {
            foreach ($d in @($now[$k].Deployments | Where-Object { $_.properties.timestamp -and ([DateTimeOffset]::Parse("$($_.properties.timestamp)", [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime -ge $since })) {
                $deployments += [ordered]@{ subscriptionId = $now[$k].Sub; resourceGroup = $now[$k].Rg; name = $d.name; id = $d.id; state = $d.properties.provisioningState }
            }
        }
    }
    $final | Sort-Object Status, ResourceGroup | Format-Table ResourceGroup, Status, Detail -AutoSize -Wrap | Out-String -Width 200 | Write-Host
    $a = $afterCounts[$f.id]
    Write-Step "Ring $Ring of $($f.id): fixed $($a.fixed), still affected $($a.affected), skipped $($a.skipped), error $($a.error) of $($a.total)."
    if (@($f.followUp).Count) { Write-Step "Follow-up after this fix: $(@($f.followUp) -join ', ')" }
    if ($a.fixed -and $f.doctorFixedTag) { Write-Step "Fixed labs are tagged DoctorFixed=$($f.doctorFixedTag) by $($f.fixer.script)." }
    $next = switch ($Ring) { '1' { 'known' } 'known' { 'all' } default { $null } }
    if ($next -and $a.fixed -and -not $a.error -and -not $a.affected) { Write-Step "Next ring: doctor.ps1 fix -ManagementGroup $ManagementGroup -Fault $($f.id) -Ring $next$(if ($f.needsApproval) { ' -Approve' })" }
    $record.after[$f.id] = $a
    $record.results = $final
    $record.deployments = $deployments
    $record.labs = $ringRgs
    Save-Record (New-Record @($f.id) $inv $record) "$($f.id)-ring$Ring"
}
