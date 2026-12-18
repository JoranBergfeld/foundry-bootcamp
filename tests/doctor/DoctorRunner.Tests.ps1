BeforeAll {
    $script:Dir = Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts'
    Import-Module (Join-Path $script:Dir 'DoctorRunner.psm1') -Force
    $script:Catalog = Get-DoctorCatalog (Join-Path $script:Dir 'faults.json')
    function New-Lab([int]$N, [string]$Sub = 'sub-a') { [pscustomobject]@{ subscriptionId = $Sub; resourceGroup = 'rg-labuser-{0:D4}' -f $N } }
}

Describe 'faults.json' {
    It 'is valid: unique kebab ids, scripts exist, adapters, units, tags and follow-ups' {
        Test-DoctorCatalog -Catalog $script:Catalog -ScriptsDir $script:Dir | Should -BeNullOrEmpty
    }

    It 'catches a duplicate id and a missing script' {
        $bad = $script:Catalog | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $bad.faults[1].id = $bad.faults[0].id
        $bad.faults[2].detector.script = 'nope.ps1'
        $problems = Test-DoctorCatalog -Catalog $bad -ScriptsDir $script:Dir
        $problems | Should -Contain "duplicate id $($bad.faults[0].id)"
        $problems -join "`n" | Should -Match "detector script 'nope.ps1' not found"
    }

    It 'expands every auto fault''s args into a splat' {
        $vars = @{ outDir = 'C:\out'; platformSubscriptionId = 'p'; labSubscriptionIds = @('a', 'b') }
        foreach ($f in @($script:Catalog.faults | Where-Object runner -eq 'auto')) {
            { ConvertTo-DoctorSplat -Arguments @($f.detector.args) -Vars $vars } | Should -Not -Throw
        }
    }
}

Describe 'ConvertTo-DoctorSplat' {
    It 'handles switches, values, placeholders and arrays' {
        $s = ConvertTo-DoctorSplat -Arguments '-Fix', '-OutDir', '{outDir}', '-ReportPath', '{outDir}\r.json', '-LabSubscriptionId', '{subs}' -Vars @{ outDir = 'C:\o'; subs = @('a', 'b') }
        $s.Fix | Should -BeTrue
        $s.OutDir | Should -Be 'C:\o'
        $s.ReportPath | Should -Be 'C:\o\r.json'
        $s.LabSubscriptionId | Should -Be @('a', 'b')
    }
}

Describe 'Resolve-DoctorLabName' {
    It 'maps numbers, logins and resource groups' {
        Resolve-DoctorLabName '383', 'labuser-0012@contoso.com,RG-LABUSER-0007', '383' | Should -Be @('rg-labuser-0383', 'rg-labuser-0012', 'rg-labuser-0007')
    }
}

Describe 'Get-DoctorDetectPlan' {
    It 'runs tier 0 on all labs and higher tiers only when asked (#109)' {
        $plan = Get-DoctorDetectPlan -Catalog $script:Catalog
        ($plan | Where-Object Fault -eq 'mcp-image').Scope | Should -Be 'all'
        ($plan | Where-Object Fault -eq 'project-storage').Scope | Should -Be 'not-run'
        ($plan | Where-Object Fault -eq 'capacity').Scope | Should -Be 'manual'
        (Get-DoctorDetectPlan -Catalog $script:Catalog -Suspects | Where-Object Fault -eq 'support-calls-seed').Scope | Should -Be 'suspects'
        (Get-DoctorDetectPlan -Catalog $script:Catalog -MaxTier 1 | Where-Object Fault -eq 'project-storage').Scope | Should -Be 'all'
    }

    It 'runs everything but tier 0 on the named labs only' {
        $plan = Get-DoctorDetectPlan -Catalog $script:Catalog -Lab 'rg-labuser-0383'
        ($plan | Where-Object Fault -eq 'mcp-image').Scope | Should -Be 'all'
        ($plan | Where-Object Fault -eq 'support-calls-seed').Scope | Should -Be 'labs'
    }
}

Describe 'Gates' {
    It 'refuses a needsApproval fault without -Approve' {
        $f = Get-DoctorFault $script:Catalog 'participant-telemetry'
        (Test-DoctorApprovalGate -Fault $f).Allowed | Should -BeFalse
        (Test-DoctorApprovalGate -Fault $f -Approve).Allowed | Should -BeTrue
        (Test-DoctorApprovalGate -Fault (Get-DoctorFault $script:Catalog 'mcp-image')).Allowed | Should -BeTrue
    }

    It 'refuses manual and detect-only faults' {
        (Test-DoctorApprovalGate -Fault (Get-DoctorFault $script:Catalog 'search-replace') -Approve).Allowed | Should -BeFalse
        { & (Join-Path $script:Dir 'fix-search-replace.ps1') -Fix } | Should -Throw '*disabled*'
        (Test-DoctorApprovalGate -Fault (Get-DoctorFault $script:Catalog 'lab-rerun') -Approve).Allowed | Should -BeFalse
        (Test-DoctorApprovalGate -Fault (Get-DoctorFault $script:Catalog 'capacity') -Approve).Allowed | Should -BeFalse
    }

    Context 'ring gate' {
        BeforeAll {
            $script:Now = [datetime]'2026-12-10T12:00:00Z'
            function New-FixRecord([string]$Ring, [int]$Fixed, [int]$Affected = 0, [int]$Errors = 0, [string]$At = '2026-12-10T11:00:00+00:00') {
                [pscustomobject]@{ verb = 'fix'; faults = @('mcp-image'); ring = $Ring; startedAt = $At
                    after = [pscustomobject]@{ 'mcp-image' = [pscustomobject]@{ fixed = $Fixed; affected = $Affected; error = $Errors } } }
            }
        }
        It 'always allows ring 1' { (Test-DoctorRingGate -Ring '1' -Fault 'mcp-image' -Now $script:Now).Allowed | Should -BeTrue }
        It 'needs a clean ring-1 fix before known' {
            (Test-DoctorRingGate -Ring 'known' -Fault 'mcp-image' -Now $script:Now).Allowed | Should -BeFalse
            (Test-DoctorRingGate -Ring 'known' -Fault 'mcp-image' -Now $script:Now -Records (New-FixRecord '1' 1)).Allowed | Should -BeTrue
            (Test-DoctorRingGate -Ring 'known' -Fault 'mcp-image' -Now $script:Now -Records (New-FixRecord '1' 0)).Allowed | Should -BeFalse
            (Test-DoctorRingGate -Ring 'known' -Fault 'mcp-image' -Now $script:Now -Records (New-FixRecord '1' 1 -Errors 1)).Allowed | Should -BeFalse
            (Test-DoctorRingGate -Ring 'known' -Fault 'mcp-image' -Now $script:Now -Records (New-FixRecord '1' 1 -At '2026-12-08T11:00:00+00:00')).Allowed | Should -BeFalse
        }
        It 'needs a clean known ring before all, judged on the newest record' {
            (Test-DoctorRingGate -Ring 'all' -Fault 'mcp-image' -Now $script:Now -Records (New-FixRecord '1' 1)).Allowed | Should -BeFalse
            $records = (New-FixRecord 'known' 3 -Affected 1 -At '2026-12-10T10:00:00+00:00'), (New-FixRecord 'known' 4 -At '2026-12-10T11:30:00+00:00')
            (Test-DoctorRingGate -Ring 'all' -Fault 'mcp-image' -Now $script:Now -Records $records).Allowed | Should -BeTrue
        }
        It 'requires a verified fix in this event, not an empty ring or another bootcamp' {
            $prior = New-FixRecord 'known' 0
            $prior | Add-Member -NotePropertyName managementGroup -NotePropertyValue 'mh-lab-one'
            $params = @{ Ring='all'; Fault='mcp-image'; Now=$script:Now; Records=@($prior) }
            (Test-DoctorRingGate @params -ManagementGroup mh-lab-one).Allowed | Should -BeFalse
            $prior.after.'mcp-image'.fixed = 1
            (Test-DoctorRingGate @params -ManagementGroup mh-lab-two).Allowed | Should -BeFalse
            (Test-DoctorRingGate @params -ManagementGroup mh-lab-one).Allowed | Should -BeTrue
        }
    }
}

Describe 'Select-DoctorRing' {
    BeforeAll { $script:Affected = 'rg-labuser-0009', 'rg-labuser-0002', 'rg-labuser-0005', 'rg-labuser-0001' }
    It 'never substitutes another lab for an explicit target' {
        foreach ($ring in '1','known','all') {
            @(Select-DoctorRing -Ring $ring -Affected $script:Affected -Lab 'rg-labuser-0400').Count | Should -Be 0
        }
    }
    It 'ring 1 selects the first affected lab only when none was specified' {
        Select-DoctorRing -Ring '1' -Affected $script:Affected | Should -Be 'rg-labuser-0001'
        Select-DoctorRing -Ring '1' -Affected $script:Affected -Lab 'rg-labuser-0005' | Should -Be 'rg-labuser-0005'
        @(Select-DoctorRing -Ring '1' -Affected @()).Count | Should -Be 0
    }
    It 'known is the named affected labs or the first KnownMax' {
        Select-DoctorRing -Ring 'known' -Affected $script:Affected -Lab 'rg-labuser-0005', 'rg-labuser-0042' | Should -Be 'rg-labuser-0005'
        Select-DoctorRing -Ring 'known' -Affected $script:Affected -KnownMax 2 | Should -Be @('rg-labuser-0001', 'rg-labuser-0002')
    }
    It 'all is every affected lab' { @(Select-DoctorRing -Ring 'all' -Affected $script:Affected).Count | Should -Be 4 }
}

Describe 'Doctor repair limits' {
    It 'serializes both event and batch repairs at a one-lab budget' {
        foreach ($fault in 'project-storage','lab6-ai-platform') {
            $fixer = (Get-DoctorFault $script:Catalog $fault).fixer
            $batches = @(Get-DoctorFixBatch -Labs (1..3) -Fixer $fixer -Parallel 1)
            $batches.Count | Should -Be 3
            $batches.Throttle | Should -Be @(1,1,1)
            $batches.Labs | Should -Be @(1,2,3)
        }
    }
    It 'holds the event budget for a complete wave, including a short final wave' {
        $waves = @(Get-DoctorFixBatch -Labs (1..5) -Fixer @{ unit='event' } -Parallel 2)
        $waves.Throttle | Should -Be @(1,1,1)
        $waves[1].Labs | Should -Be @(3,4)
        $waves[2].Labs | Should -Be @(5)
    }
    It 'triages absent apps without offering an image patch' {
        $results = @(
            New-DoctorResult 'rg-labuser-0001' 's' 'mcp-image' 'skipped' 'no mcp-time app'
            New-DoctorResult 'rg-labuser-0002' 's' 'mcp-image' 'skipped' 'not in detector output'
            New-DoctorResult 'rg-labuser-0003' 's' 'core-redeploy' 'affected'
        )
        Get-DoctorSuspect $results | Should -Be @('rg-labuser-0001','rg-labuser-0003')
        $results[0].Status | Should -Be 'skipped'
    }
}

Describe 'Archived status table' {
    It 'does not trust stale output after a failed detector or missing platform' {
        $dir = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'archive')).FullName
        '{"Name":"E1","Mg":"event","Platform":null,"Rgs":["rg-labuser-0001"]}' | Set-Content "$dir\events.json"
        '{"check-labs":true,"storage":true,"subreader":false}' | Set-Content "$dir\detectors.json"
        '{"Rg":"rg-labuser-0001","Sets":{},"Issues":[],"Unverified":[]}' | Set-Content "$dir\check-labs.json"
        'No findings' | Set-Content "$dir\storage.log"
        'Request failed' | Set-Content "$dir\subreader.log"
        & (Join-Path $script:Dir 'status-table.ps1') -FromOutDir -OutDir $dir 6>$null
        $row = Import-Csv "$dir\status.csv"
        $row.'Storage RBAC' | Should -Be '✅'
        $row.'Sub Reader' | Should -Be '⚠️'
        $row.Lab6 | Should -Be '⚠️'
        $row.Ready | Should -Be '❌'
    }

    It 'requires completed strict readiness and propagates Lab 5 failures' {
        $dir = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'strict')).FullName
        '{"Name":"E1","Mg":"event","Platform":null,"Rgs":["rg-labuser-0001"]}' | Set-Content "$dir\events.json"
        '{"check-labs":true,"strict-readiness":true,"storage":true,"subreader":true}' | Set-Content "$dir\detectors.json"
        '{"Rg":"rg-labuser-0001","Sets":{},"Issues":[],"Unverified":[]}' | Set-Content "$dir\check-labs.json"
        'No findings' | Set-Content "$dir\storage.log"
        'No findings' | Set-Content "$dir\subreader.log"
        $strictDir = New-Item -ItemType Directory -Path "$dir\strict-readiness"
        @{
            Status = 'Failed'; ResourceGroupName = 'rg-labuser-0001'
            Checks = @(@{ Lab = 5; Check = 'Prepared agent tools'; Status = 'Fail'; Detail = 'approval drift' })
        } | ConvertTo-Json -Depth 5 | Set-Content "$strictDir\rg-labuser-0001-sub.json"
        & (Join-Path $script:Dir 'status-table.ps1') -FromOutDir -OutDir $dir 6>$null
        $row = Import-Csv "$dir\status.csv"
        $row.Lab5 | Should -Be '❌'
        $row.Strict | Should -Be '❌'
        $row.Ready | Should -Be '❌'
    }
}

Describe 'Test-DoctorDeploymentActive' {
    BeforeAll {
        $script:Now = [datetime]'2026-12-10T12:00:00Z'
        function New-Dep([string]$Name, [string]$State, [string]$At) { [pscustomobject]@{ name = $Name; properties = [pscustomobject]@{ provisioningState = $State; timestamp = $At } } }
    }
    It 'blocks on a running deployment or one finished in the window' {
        (Test-DoctorDeploymentActive -Now $script:Now -Deployments (New-Dep 'bootcamp-core' 'Running' '2026-12-10T10:00:00Z')).Name | Should -Be 'bootcamp-core'
        (Test-DoctorDeploymentActive -Now $script:Now -Deployments (New-Dep 'lab4' 'Succeeded' '2026-12-10T11:50:00Z')).Name | Should -Be 'lab4'
    }
    It 'lets old deployments and platform noise through' {
        Test-DoctorDeploymentActive -Now $script:Now -Deployments (New-Dep 'lab4' 'Succeeded' '2026-12-10T11:40:00Z'), (New-Dep 'Failure-Anomalies-Alert-Rule' 'Running' '2026-12-10T11:59:00Z') | Should -BeNullOrEmpty
    }
}

Describe 'Adapters and counts' {
    It 'named-labs: lines naming a lab are affected, warnings are errors, the rest ok' {
        $labs = 1..4 | ForEach-Object { New-Lab $_ }
        $out = @(
            [System.Management.Automation.InformationRecord]::new('  rg-labuser-0001: missing proj-1', 'x'),
            [System.Management.Automation.WarningRecord]::new('rg-labuser-0002: HTTP 500'),
            'Checked 4 labs; 1 affected.'
        )
        $r = ConvertFrom-DoctorDetector -Adapter 'named-labs' -Fault 'project-storage' -Labs $labs -Output $out
        ($r | Where-Object ResourceGroup -eq 'rg-labuser-0001').Status | Should -Be 'affected'
        ($r | Where-Object ResourceGroup -eq 'rg-labuser-0001').Detail | Should -Be 'missing proj-1'
        ($r | Where-Object ResourceGroup -eq 'rg-labuser-0002').Status | Should -Be 'error'
        @($r | Where-Object Status -eq 'ok').Count | Should -Be 2
    }

    It 'mcp-image: reads before.json, labs missing from it are skipped' {
        @(@{ subscriptionId = 'sub-a'; resourceGroup = 'RG-LABUSER-0001'; State = 'at-risk'; img = 'mcp/time' }, @{ subscriptionId = 'sub-a'; resourceGroup = 'rg-labuser-0002'; State = 'ok'; img = 'acr' },
          @{ subscriptionId = 'sub-b'; resourceGroup = 'rg-labuser-0001'; State = 'ok'; img = 'acr' }) |
            ConvertTo-Json | Set-Content (Join-Path $TestDrive 'before.json')
        $r = ConvertFrom-DoctorDetector -Adapter 'mcp-image' -Fault 'mcp-image' -Labs (1..3 | ForEach-Object { New-Lab $_ }) -OutDir $TestDrive
        $r.Status | Should -Be @('affected', 'ok', 'skipped')
    }

    It 'lab6: affected when connections or roles are missing' {
        @(@{ SubscriptionId = 'sub-a'; ResourceGroup = 'rg-labuser-0001'; MissingConnections = @('ai-platform-models'); ProjectRoles = 3; ViewerRolesMissing = @() },
          @{ SubscriptionId = 'sub-a'; ResourceGroup = 'rg-labuser-0002'; MissingConnections = @(); ProjectRoles = 3; ViewerRolesMissing = @() }) |
            ConvertTo-Json -Depth 4 | Set-Content (Join-Path $TestDrive 'lab6.json')
        $r = ConvertFrom-DoctorDetector -Adapter 'lab6' -Fault 'lab6-ai-platform' -Labs (1..2 | ForEach-Object { New-Lab $_ }) -OutDir $TestDrive
        $r.Status | Should -Be @('affected', 'ok')
    }

    It 'counts per fault and event and lists the first affected' {
        $results = @(
            New-DoctorResult 'rg-labuser-0001' 's' 'mcp-image' 'affected'
            New-DoctorResult 'rg-labuser-0002' 's' 'mcp-image' 'ok'
            New-DoctorResult 'rg-labuser-0003' 's' 'mcp-image' 'error' 'boom'
        )
        $c = (Measure-DoctorResults -Results $results -EventOf @{ 'rg-labuser-0001' = 'E1'; 'rg-labuser-0002' = 'E1'; 'rg-labuser-0003' = 'E2' })['mcp-image']
        $c.total | Should -Be 3; $c.affected | Should -Be 1; $c.error | Should -Be 1
        $c.byEvent['E1'].affected | Should -Be 1
        $c.byEvent['E2'].total | Should -Be 1
        $c.firstAffected | Should -Be 'rg-labuser-0001'
        (Format-DoctorMatrix -Counts (Measure-DoctorResults -Results $results -EventOf @{ 'rg-labuser-0001' = 'E1' }) -Events 'E1' -Catalog $script:Catalog)[2] | Should -Match '^mcp-image\s+0\s+1/1\s'
    }
}

Describe 'Resolve-DoctorFixOutcome' {
    It 'cannot verify a repair using another subscription or a missing worker result' {
        $b = New-DoctorResult 'rg-labuser-0001' 'a' 'mcp-image' 'affected'
        $a = New-DoctorResult 'rg-labuser-0001' 'b' 'mcp-image' 'ok'
        (Resolve-DoctorFixOutcome mcp-image @($b) @{} @{'rg-labuser-0001'='ran'} @($a)).Status | Should -Be 'error'
        $a.SubscriptionId = 'a'
        (Resolve-DoctorFixOutcome mcp-image @($b) @{} @{} @($a)).Status | Should -Be 'error'
    }
    It 'classifies fixed, still affected, skipped and fixer errors' {
        $before = 1..4 | ForEach-Object { New-DoctorResult ('rg-labuser-{0:D4}' -f $_) 's' 'mcp-image' 'affected' }
        $after = @(
            New-DoctorResult 'rg-labuser-0001' 's' 'mcp-image' 'ok'
            New-DoctorResult 'rg-labuser-0002' 's' 'mcp-image' 'affected' 'image mcp/time'
        )
        $r = Resolve-DoctorFixOutcome -Fault 'mcp-image' -Before $before -After $after -Skipped @{ 'rg-labuser-0003' = 'deployment lab4 Running' } -UnitResults @{ 'rg-labuser-0001' = 'ran'; 'rg-labuser-0002' = 'ran'; 'rg-labuser-0004' = 'error: throttled' }
        $r.Status | Should -Be @('fixed', 'affected', 'skipped', 'error')
        $r[3].Detail | Should -Be 'throttled'
    }
}
