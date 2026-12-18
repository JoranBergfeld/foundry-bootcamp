# Readiness table of every Foundry lab: one row per resource group, one column per doctor check (✅ ok, ❌ issue, ⚠️ unverified).
# Read-only. Runs all detectors and the strict validator in parallel, then writes status.md and status.csv to -OutDir.
# -FromOutDir rebuilds the table from an earlier run's outputs without calling Azure.
# Events are discovered, not configured: an event is the management group directly above its lab subscriptions, and its
# rg-ai-platform lives in a subscription under the same management group.
param(
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) "doctor-status-$([DateTime]::Now.ToString('yyyyMMdd-HHmm'))"),
    [string[]]$Only,
    [switch]$FromOutDir,
    # Skip preflight-auth.ps1 (run it yourself when the sweep needs fewer audiences).
    [switch]$SkipPreflight
)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$ok = '✅'; $bad = '❌'; $unk = '⚠️'
$null = New-Item -ItemType Directory -Force -Path $OutDir
$s = $PSScriptRoot

Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
# Fail fast on a missing or expiring token instead of partway through a 15-minute run.
if (-not $FromOutDir -and -not $SkipPreflight) {
    & (Join-Path $PSScriptRoot 'preflight-auth.ps1') -Skip Graph
    if ($LASTEXITCODE) { throw 'Auth preflight failed; fix the login above and rerun.' }
}

$completionPath = Join-Path $OutDir 'detectors.json'
$completed = @{}
if ($FromOutDir) {
    if (Test-Path -LiteralPath $completionPath) {
        $completed = Get-Content -LiteralPath $completionPath -Raw | ConvertFrom-Json -AsHashtable
    } else { Write-Warning 'No detector completion record. Archived checks cannot be verified.' }
    $events = @(Get-Content -LiteralPath (Join-Path $OutDir 'events.json') -Raw | ConvertFrom-Json)
    $labs = @($events | ForEach-Object { $_.Rgs } | ForEach-Object { [pscustomobject]@{ rg = $_ } })
} else {
$labs = @(Invoke-DoctorResourceGraph "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | project subscriptionId, rg = resourceGroup")
if ($Only) { $Only = @($Only -split ','); $labs = @($labs | Where-Object rg -in $Only) }
$mgOf = @{}; Invoke-DoctorResourceGraph "resourcecontainers | where type =~ 'microsoft.resources/subscriptions' | project subscriptionId, mg = tostring(properties.managementGroupAncestorsChain[0].name)" | ForEach-Object { $mgOf[$_.subscriptionId] = $_.mg }
$platforms = @(Invoke-DoctorResourceGraph "resourcecontainers | where type =~ 'microsoft.resources/subscriptions/resourcegroups' and name =~ 'rg-ai-platform' | project subscriptionId")
$events = @($labs | Group-Object { $mgOf[$_.subscriptionId] } | Sort-Object { @($_.Group.rg | Sort-Object)[0] } | ForEach-Object -Begin { $i = 0 } -Process {
    $mg = $_.Name; $i++
    [pscustomobject]@{ Name = "E$i"; Mg = $mg; Platform = ($platforms | Where-Object { $mgOf[$_.subscriptionId] -eq $mg } | Select-Object -First 1 -ExpandProperty subscriptionId)
        Subs = @($_.Group.subscriptionId | Sort-Object -Unique); Rgs = @($_.Group.rg) }
})
}
if (!$labs.Count -or ($labs | Group-Object rg | Where-Object Count -gt 1)) { throw 'Missing or ambiguous lab names. Use doctor.ps1 detect -ManagementGroup for event-specific results.' }
$events | Select-Object Name, Mg, Platform, @{ n = 'Labs'; e = { $_.Rgs.Count } } | Format-Table -AutoSize | Out-String | Write-Host

if (-not $FromOutDir) {
    $completed | ConvertTo-Json | Set-Content -LiteralPath $completionPath
    $events | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $OutDir 'events.json')
    $rgs = @($labs.rg)
    $jobs = @(
        Start-ThreadJob -ThrottleLimit 16 -Name check-labs -ArgumentList $s, $OutDir, $rgs { param($s, $o, $g) & "$s\check-labs.ps1" -Only $g -Out "$o\check-labs.json" }
        Start-ThreadJob -ThrottleLimit 16 -Name strict-readiness -ArgumentList $s, $OutDir, $rgs { param($s, $o, $g) & "$s\validate-labs.ps1" -ResourceGroup $g -OutDir "$o\strict-readiness" }
        Start-ThreadJob -ThrottleLimit 16 -Name mcp-image -ArgumentList $s, $OutDir, $rgs { param($s, $o, $g) & "$s\fix-mcp-image.ps1" -ResourceGroup $g -OutDir "$o\mcp" }
        Start-ThreadJob -ThrottleLimit 16 -Name seed -ArgumentList $s, $OutDir, $rgs { param($s, $o, $g) & "$s\fix-support-calls-seed.ps1" -ResourceGroup $g -OutDir "$o\seed" }
        Start-ThreadJob -ThrottleLimit 16 -Name subreader -ArgumentList $s, $rgs { param($s, $g) & "$s\fix-subscription-reader.ps1" -ResourceGroup $g }
        Start-ThreadJob -ThrottleLimit 16 -Name storage -ArgumentList $s, $rgs { param($s, $g) & "$s\fix-project-storage.ps1" -ResourceGroup $g }
        foreach ($e in $events | Where-Object Platform) {
            Start-ThreadJob -ThrottleLimit 16 -Name "lab6-$($e.Name)" -ArgumentList $s, $OutDir, $e { param($s, $o, $e)
                & "$s\fix-lab6-ai-platform.ps1" -PlatformSubscriptionId $e.Platform -LabSubscriptionId $e.Subs -ReportPath "$o\lab6-$($e.Name).json" }
        }
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $running = @($jobs | Where-Object { $_.State -in 'NotStarted', 'Running' } | ForEach-Object Name)
        if (-not $running.Count) { break }
        Write-Host ("[doctor] {0:mm\:ss} running: {1}" -f $sw.Elapsed, ($running -join ', '))
        Start-Sleep 30
    }
    foreach ($j in $jobs) {
        $null = Wait-Job $j
        $completed[$j.Name] = $j.State -eq 'Completed' -and !$j.Error.Count
        Receive-Job $j -ErrorAction Continue *>&1 | ForEach-Object { "$_" } | Set-Content (Join-Path $OutDir "$($j.Name).log")
        Write-Host "[doctor] $($j.Name): $($j.State)"
        Remove-Job $j
    }
    $completed | ConvertTo-Json | Set-Content -LiteralPath $completionPath
}

# ---- Build the table ------------------------------------------------------------------------------------------------
$noise = 'Failure-Anomalies|PolicyDeployment'
function Read-Report([string]$Detector, [string]$File) {
    $path = Join-Path $OutDir $File
    if ($completed[$Detector] -eq $true -and (Test-Path -LiteralPath $path)) {
        Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    }
}
$check = @{}; foreach ($r in Read-Report 'check-labs' 'check-labs.json') { $check[$r.Rg] = $r }
$strict = @{}
if ($completed['strict-readiness'] -eq $true) {
    $strictDir = Join-Path $OutDir 'strict-readiness'
    foreach ($file in @(Get-ChildItem -LiteralPath $strictDir -Filter '*.json' -File -ErrorAction SilentlyContinue |
        Where-Object Name -notin 'summary.json', 'progress.json')) {
        $report = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 20
        $strict[$report.ResourceGroupName] = $report
    }
}
$mcp = @{}; foreach ($r in Read-Report 'mcp-image' 'mcp\before.json') { $mcp[$r.resourceGroup] = $r.State }
$seed = @{}; foreach ($r in Read-Report 'seed' 'seed\results.json') { $seed[$r.rg] = $r.Result }
$lab6 = @{}
foreach ($e in $events | Where-Object Platform) {
    foreach ($r in Read-Report "lab6-$($e.Name)" "lab6-$($e.Name).json") {
        if ($r.ResourceGroup -notin $e.Rgs) { continue }
        $lab6[$r.ResourceGroup] = (@($r.MissingConnections).Count -eq 0) -and ([int]$r.ProjectRoles -ge 3) -and (@($r.ViewerRolesMissing).Count -eq 0)
    }
}
# These two only print text; any lab they name needs a fix.
function Get-NamedLabs([string]$Log) { if (Test-Path $Log) { , @(Select-String -Path $Log -Pattern 'rg-labuser-\d+' -AllMatches | ForEach-Object { $_.Matches.Value } | Sort-Object -Unique) } else { $null } }
$subReader = if ($completed['subreader']) { Get-NamedLabs "$OutDir\subreader.log" }
$storage = if ($completed['storage']) { Get-NamedLabs "$OutDir\storage.log" }

$all = @($check.Values)
$majority = @{}
foreach ($k in 'resources', 'connections', 'indexes', 'knowledgeBases', 'agents', 'containers') {
    $majority[$k] = @($all | ForEach-Object { if ($_.Sets.PSObject.Properties[$k]) { @($_.Sets.$k) | Sort-Object -Unique } } |
        Group-Object | Where-Object { $_.Count -ge 0.9 * $all.Count } | ForEach-Object Name)
}
function Get-Area([string]$Text) {
    if ($Text -match '\blab([1-6])(-dev|-prod)?/') { return "Lab$($Matches[1])" }
    if ($Text -match 'lab5-') { return 'Lab5' }
    if ($Text -match 'index|knowledge|baseline|search') { return 'Search' }
    'Core'
}
function Mark($Value, $Good) { if ($null -eq $Value) { $unk } elseif ($Value -in $Good) { $ok } else { $bad } }

$eventOf = @{}; foreach ($e in $events) { foreach ($g in $e.Rgs) { $eventOf[$g] = $e.Name } }
$rows = @(foreach ($l in $labs | Sort-Object rg) {
    $c = $check[$l.rg]
    $row = [ordered]@{ Lab = $l.rg -replace 'rg-labuser-', ''; Event = $eventOf[$l.rg] }
    foreach ($a in 'Core', 'Search', 'Lab1', 'Lab2', 'Lab3', 'Lab4', 'Lab5', 'Lab6') { $row[$a] = if ($c) { $ok } else { $unk } }
    $issues = @()
    if ($c) {
        $issues = @(@($c.Issues) | Where-Object { $_ -and $_ -notmatch $noise })
        foreach ($k in $majority.Keys) {
            $have = if ($c.Sets.PSObject.Properties[$k]) { @($c.Sets.$k) } else { @() }
            $issues += @($majority[$k] | Where-Object { $_ -notin $have -and $_ -notmatch $noise } | ForEach-Object { "missing $k $_" })
        }
        $issues = @($issues | Select-Object -Unique)
        foreach ($i in $issues) { $row[(Get-Area $i)] = $bad }
        if (@($c.Unverified).Count) { foreach ($a in 'Lab3', 'Lab4', 'Lab5') { if ($row[$a] -eq $ok) { $row[$a] = $unk } } }
    }
    $strictReport = $strict[$l.rg]
    if ($strictReport) {
        $strictFailures = @($strictReport.Checks | Where-Object Status -in 'Fail', 'Error')
        foreach ($failure in $strictFailures) {
            if ($failure.Lab -ge 1 -and $failure.Lab -le 6) {
                $row["Lab$($failure.Lab)"] = $bad
            }
            $issues += "strict Lab$($failure.Lab): $($failure.Check)"
        }
        $row['Strict'] = if ($strictReport.Status -in 'Passed', 'Incomplete' -and $strictFailures.Count -eq 0) { $ok } else { $bad }
    } else {
        $row['Strict'] = $unk
        $issues += 'strict readiness not verified'
    }
    if (!$lab6.ContainsKey($l.rg)) {
        if ($row.Lab6 -eq $ok) { $row.Lab6 = $unk }
        $issues += 'lab6 platform missing or unverified'
    } elseif (!$lab6[$l.rg]) { $row.Lab6 = $bad; $issues += 'lab6 platform access' }
    $row['MCP image'] = Mark $mcp[$l.rg] 'ok'
    $row['Seed'] = Mark $seed[$l.rg] 'ok'
    $row['Sub Reader'] = if ($null -eq $subReader) { $unk } elseif ($l.rg -in $subReader) { $bad } else { $ok }
    $row['Storage RBAC'] = if ($null -eq $storage) { $unk } elseif ($l.rg -in $storage) { $bad } else { $ok }
    $row['Ready'] = if (@($row.Values | Where-Object { $_ -eq $bad -or $_ -eq $unk }).Count) { $bad } else { $ok }
    $row['Issues'] = ($issues | Select-Object -First 4) -join '; '
    [pscustomobject]$row
})
$rows | Export-Csv "$OutDir\status.csv" -NoTypeInformation -Encoding utf8

$cols = @($rows[0].PSObject.Properties.Name)
$md = [Collections.Generic.List[string]]::new()
$md.Add("# Foundry bootcamp lab status, $(Get-Date -Format 'yyyy-MM-dd HH:mm')"); $md.Add('')
$md.Add("**$(@($rows | Where-Object Ready -eq $ok).Count) / $($rows.Count) labs ready.** $ok ok, $bad issue, $unk unverified."); $md.Add('')
$md.Add('| Event | Management group | Labs | Ready |'); $md.Add('|---|---|---|---|')
foreach ($e in $events) { $md.Add("| $($e.Name) | $($e.Mg) | $($e.Rgs.Count) | $(@($rows | Where-Object { $_.Event -eq $e.Name -and $_.Ready -eq $ok }).Count) |") }
$md.Add(''); $md.Add('| ' + ($cols -join ' | ') + ' |'); $md.Add('|' + (($cols | ForEach-Object { '---' }) -join '|') + '|')
foreach ($r in $rows) { $md.Add('| ' + (($cols | ForEach-Object { "$($r.$_)" -replace '\|', '/' }) -join ' | ') + ' |') }
$md | Set-Content "$OutDir\status.md" -Encoding utf8

foreach ($e in $events) { Write-Host ("[doctor] {0}: {1}/{2} ready" -f $e.Name, @($rows | Where-Object { $_.Event -eq $e.Name -and $_.Ready -eq $ok }).Count, $e.Rgs.Count) }
$rows | Where-Object Ready -ne $ok | Format-Table Lab, Event, Core, Search, Lab3, Lab4, Lab5, Lab6, Strict, 'MCP image', Seed, Issues -AutoSize -Wrap | Out-String | Write-Host
Write-Host "[doctor] Table: $OutDir\status.md (and status.csv)"
