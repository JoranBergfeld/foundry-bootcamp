BeforeAll {
    $script:Dir = Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts'
    $script:Render = Join-Path $script:Dir 'render-log.ps1'
    Import-Module (Join-Path $script:Dir 'DoctorRunner.psm1') -Force
}

Describe 'render-log.ps1' {
    BeforeEach {
        $script:Runs = Join-Path $TestDrive 'runs'
        $script:Log = Join-Path $TestDrive 'LOG.md'
        $script:Status = Join-Path $TestDrive 'STATUS.md'
        Remove-Item $script:Runs, $script:Log, $script:Status -Recurse -Force -ErrorAction SilentlyContinue
        $null = New-Item -ItemType Directory $script:Runs
        $script:Hand = "# Bootcamp doctor log`r`n`r`nIntro paragraph.`r`nSecond line.`r`n`r`n## 2026-12-09`r`n`r`n- hand-written | entry`r`n"
        [IO.File]::WriteAllText($script:Log, $script:Hand)
        $detect = [ordered]@{
            schemaVersion = 1; verb = 'detect'; faults = @('mcp-image'); ring = $null; who = 'op@contoso.com'
            startedAt = '2026-12-10T09:00:00.0000000+01:00'; scope = [ordered]@{ labs = 3 }
            counts = [ordered]@{ 'mcp-image' = [ordered]@{ total = 3; ok = 1; affected = 2; fixed = 0; skipped = 0; error = 0; fleet = $true
                byEvent = [ordered]@{ E1 = [ordered]@{ total = 3; affected = 2; error = 0 } } } }
        }
        $null = Save-DoctorRunRecord -Record $detect -RunsDir $script:Runs -Name '20261210-090000-detect-tier0.json'
        $fix = [ordered]@{
            schemaVersion = 1; verb = 'fix'; faults = @('mcp-image'); ring = '1'; who = 'op@contoso.com'; labs = @('rg-labuser-0001')
            startedAt = '2026-12-10T09:05:00.0000000+01:00'; scope = [ordered]@{ labs = 3 }
            before = [ordered]@{ 'mcp-image' = [ordered]@{ total = 3; affected = 2 } }
            after = [ordered]@{ 'mcp-image' = [ordered]@{ total = 1; fixed = 1; affected = 0; skipped = 0; error = 0 } }
        }
        $null = Save-DoctorRunRecord -Record $fix -RunsDir $script:Runs -Name '20261210-090500-fix-mcp-image-ring1.json'
    }

    It 'inserts the run table after the intro and keeps the hand-written log' {
        & $script:Render -RunsDir $script:Runs -LogPath $script:Log -StatusPath $script:Status | Out-Null
        $text = [IO.File]::ReadAllText($script:Log)
        $text | Should -BeLike "# Bootcamp doctor log`r`n`r`nIntro paragraph.`r`nSecond line.`r`n`r`n<!-- doctor-runs:begin*"
        $text | Should -BeLike '*<!-- doctor-runs:end -->*## 2026-12-09*- hand-written | entry*'
        $rows = @($text -split "`r`n" | Where-Object { $_ -like '| 2026-*' })
        $rows.Count | Should -Be 2
        $rows[0] | Should -Match 'fix \| mcp-image \| 1 \| 0001 \| affected 2/3 before; ring: fixed 1'
        $rows[1] | Should -Match 'detect \| mcp-image \|  \| 3 \| mcp-image 2/3'
        [IO.File]::ReadAllText($script:Status) | Should -Match '\| `mcp-image` \| 0 \| 2/3 \| 2/3 \| 0 \|'
    }

    It 'is idempotent: rendering again changes nothing' {
        & $script:Render -RunsDir $script:Runs -LogPath $script:Log -StatusPath $script:Status | Out-Null
        $log1 = [IO.File]::ReadAllText($script:Log); $status1 = [IO.File]::ReadAllText($script:Status)
        $second = & $script:Render -RunsDir $script:Runs -LogPath $script:Log -StatusPath $script:Status
        $second.LogChanged | Should -BeFalse
        $second.StatusChanged | Should -BeFalse
        [IO.File]::ReadAllText($script:Log) | Should -BeExactly $log1
        [IO.File]::ReadAllText($script:Status) | Should -BeExactly $status1
    }

    It 'replaces only the generated section when a record is added' {
        & $script:Render -RunsDir $script:Runs -LogPath $script:Log -StatusPath $script:Status | Out-Null
        $null = Save-DoctorRunRecord -RunsDir $script:Runs -Name '20261210-100000-detect-tier0.json' -Record ([ordered]@{
            verb = 'detect'; faults = @('mcp-image'); who = 'op'; startedAt = '2026-12-10T10:00:00+01:00'; scope = @{ labs = 3 }
            counts = @{ 'mcp-image' = @{ total = 3; affected = 0; error = 0; fleet = $true; byEvent = @{ E1 = @{ total = 3; affected = 0 } } } } })
        & $script:Render -RunsDir $script:Runs -LogPath $script:Log -StatusPath $script:Status | Out-Null
        $text = [IO.File]::ReadAllText($script:Log)
        ([regex]::Matches($text, 'doctor-runs:begin')).Count | Should -Be 1
        @($text -split "`r`n" | Where-Object { $_ -like '| 2026-*' }).Count | Should -Be 3
        $text | Should -BeLike '*## 2026-12-09*- hand-written | entry*'
        [IO.File]::ReadAllText($script:Status) | Should -Match '\| `mcp-image` \| 0 \| 0/3 \| 0/3 \|'
    }
}
