BeforeAll {
    $script:Check = Join-Path $PSScriptRoot 'Test-ContentPack.ps1'

    $script:Labs = (Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'Labs.psd1')).Labs

    function Write-PackFile([string]$Root, [string]$Path, [string]$Text) {
        $full = Join-Path $Root $Path
        New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
        Set-Content -LiteralPath $full -Value $Text -Encoding utf8
    }

    function New-ValidPack {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory $root | Out-Null
        $overview = "# Bootcamp`n`n" + (($script:Labs | ForEach-Object {
            "[$($_.Name)](challenges/challenge-$($_.N).md)"
        }) -join "`n")
        Write-PackFile $root 'Readme.md' $overview
        Write-PackFile $root 'AGENTS.md' '# Agents'
        Write-PackFile $root 'GLOSSARY.md' '# Glossary'
        Write-PackFile $root 'docs/agents/domain.md' '# Domain'
        Write-PackFile $root 'tests/content-pack/x.ps1' '#'
        Write-PackFile $root 'labautomation/lab-defaults.json' (@{
            contentPreparation = @{ studentZipExclusions = @('docs', 'AGENTS.md', 'GLOSSARY.md', 'tests') }
        } | ConvertTo-Json -Depth 5)
        foreach ($lab in $script:Labs) {
            $followAlong = if ($lab.FollowAlongHeading) { $lab.FollowAlongHeading } else { '## Follow-along (40-45 minutes)' }
            Write-PackFile $root "challenges/challenge-$($lab.N).md" "# Challenge $($lab.N): $($lab.Name)`n`n[Lab guide](../labs/$($lab.Dir)/README.md)"
            Write-PackFile $root "walkthrough/solution-$($lab.N).md" "# Solution $($lab.N): $($lab.Name)`n`nFollow the participant [lab guide](../labs/$($lab.Dir)/README.md)."
            Write-PackFile $root "labs/$($lab.Dir)/README.md" @"
# Lab $($lab.N): $($lab.Name)

## Prerequisites

- Access to the participant environment.

$followAlong

1. Step.

## Checkpoints

- Checkpoint.

## Troubleshooting

- Fix.
"@
        }
        Write-PackFile $root 'labs/01-build-basic/assets/products.md' 'Product catalog'
        Write-PackFile $root 'labs/01-build-basic/assets/store-policies.md' 'Store policy'
        Write-PackFile $root 'labs/02-build-advanced/lab.ps1' '# Participant script'
        foreach ($file in 'lab.ps1', 'SOURCE-LICENSE.txt', 'dataset/support-golden-v2.jsonl', 'knowledge/support-policy.txt',
            'knowledge/KB-BIL-003_invoice-doesnt-match-plan-discrepancies-and-refunds.md',
            'knowledge/KB-DEX-005_exporting-data-formats-limits-and-scheduling.md', 'optional/foundry-evals.yml') {
            Write-PackFile $root "labs/03-evaluate/$file" 'Lab asset'
        }
        $root
    }

    function Invoke-Check([string]$Root) { & $script:Check -Root $Root }
}

Describe 'Content pack structural check' {
    It 'accepts a pack with six ordered labs, complete guides and a clean Student ZIP' {
        Invoke-Check (New-ValidPack) | Should -BeNullOrEmpty
    }

    It 'reports a missing lab' {
        $root = New-ValidPack
        Remove-Item (Join-Path $root 'challenges/challenge-05.md')
        Remove-Item (Join-Path $root 'labs/05-integrate') -Recurse

        Invoke-Check $root | Should -Contain 'Lab 05 (Integrate it): missing challenges/challenge-05.md'
    }

    It 'reports labs that are out of the agreed order' {
        $root = New-ValidPack
        Write-PackFile $root 'challenges/challenge-03.md' "# Challenge 03: Deploy it`n`n[Lab guide](../labs/04-deploy/README.md)"
        Write-PackFile $root 'challenges/challenge-04.md' "# Challenge 04: Evaluate it`n`n[Lab guide](../labs/03-evaluate/README.md)"

        $failures = Invoke-Check $root
        $failures | Should -Contain "Lab 03 (Evaluate it): challenges/challenge-03.md must be titled '# Challenge 03: Evaluate it'"
        $failures | Should -Contain 'Lab 03 (Evaluate it): challenges/challenge-03.md must link to ../labs/03-evaluate/README.md'
    }

    It 'reports an overview that lists labs out of order' {
        $root = New-ValidPack
        $overview = Join-Path $root 'Readme.md'
        $lines = @(Get-Content $overview)
        $temp = $lines[4]
        $lines[4] = $lines[5]
        $lines[5] = $temp
        Set-Content $overview $lines

        Invoke-Check $root | Should -Contain 'Readme.md must link to the six challenges in order'
    }

    It 'reports missing MicroHack configuration' {
        $root = New-ValidPack
        Remove-Item (Join-Path $root 'labautomation/lab-defaults.json')

        Invoke-Check $root | Should -Contain 'Missing labautomation/lab-defaults.json'
    }

    It 'reports a lab guide without a required section' {
        $root = New-ValidPack
        $guide = Join-Path $root 'labs/03-evaluate/README.md'
        (Get-Content $guide -Raw) -replace '## Troubleshooting', '## Help' | Set-Content $guide

        Invoke-Check $root | Should -Contain "Lab 03 (Evaluate it): labs/03-evaluate/README.md is missing section '## Troubleshooting'"
    }

    It 'requires the configured Lab 05 heading without changing other labs durations' {
        $root = New-ValidPack
        $guide = Join-Path $root 'labs/05-integrate/README.md'
        (Get-Content $guide -Raw) -replace '## Follow-along \(55-60 minutes, plus background job time\)',
            '## Follow-along (40-45 minutes)' | Set-Content $guide

        Invoke-Check $root | Should -Be @(
            "Lab 05 (Integrate it): labs/05-integrate/README.md is missing section '## Follow-along (55-60 minutes, plus background job time)'"
        )
    }

    It 'reports a lab guide whose first section is not prerequisites' {
        $root = New-ValidPack
        Write-PackFile $root 'labs/06-govern/README.md' @"
# Lab 06: Govern it

Run ``az login`` first.

## Follow-along (40-45 minutes)

## Prerequisites

## Checkpoints

## Troubleshooting
"@

        Invoke-Check $root | Should -Contain "Lab 06 (Govern it): labs/06-govern/README.md must state '## Prerequisites' as its first section"
    }

    It 'reports repository-only material that would reach the Student ZIP' {
        $root = New-ValidPack
        Write-PackFile $root 'labautomation/lab-defaults.json' (@{
            contentPreparation = @{ studentZipExclusions = @('AGENTS.md', 'GLOSSARY.md', 'tests') }
        } | ConvertTo-Json -Depth 5)

        Invoke-Check $root | Should -Contain "Student ZIP includes repository-only entry 'docs'"
    }

    It 'reports lab content that would be missing from the Student ZIP' {
        $root = New-ValidPack
        Write-PackFile $root 'labautomation/lab-defaults.json' (@{
            contentPreparation = @{ studentZipExclusions = @('docs', 'AGENTS.md', 'GLOSSARY.md', 'tests', 'labs/02-build-advanced') }
        } | ConvertTo-Json -Depth 5)

        Invoke-Check $root | Should -Contain 'Lab 02 (Build it (advanced, with advanced RAG)): Student ZIP is missing labs/02-build-advanced/README.md'
    }

    It 'reports a missing Lab 02 participant script in the Student ZIP' {
        $root = New-ValidPack
        Write-PackFile $root 'labautomation/lab-defaults.json' (@{
            contentPreparation = @{ studentZipExclusions = @('docs', 'AGENTS.md', 'GLOSSARY.md', 'tests', 'labs/02-build-advanced/lab.ps1') }
        } | ConvertTo-Json -Depth 5)

        Invoke-Check $root | Should -Contain 'Lab 02: Student ZIP is missing labs/02-build-advanced/lab.ps1'
    }

    It 'reports a missing Lab 01 catalog in the Student ZIP' {
        $root = New-ValidPack
        Remove-Item (Join-Path $root 'labs/01-build-basic/assets/products.md')

        Invoke-Check $root | Should -Contain 'Lab 01: Student ZIP is missing labs/01-build-basic/assets/products.md'
    }

    It 'reports an excluded Lab 01 policy in the Student ZIP' {
        $root = New-ValidPack
        Write-PackFile $root 'labautomation/lab-defaults.json' (@{
            contentPreparation = @{ studentZipExclusions = @('docs', 'AGENTS.md', 'GLOSSARY.md', 'tests', 'labs/01-build-basic/assets/store-policies.md') }
        } | ConvertTo-Json -Depth 5)

        Invoke-Check $root | Should -Contain 'Lab 01: Student ZIP is missing labs/01-build-basic/assets/store-policies.md'
    }

    It 'reports a missing Lab 03 evaluation asset in the Student ZIP' {
        $root = New-ValidPack
        Remove-Item (Join-Path $root 'labs/03-evaluate/dataset/support-golden-v2.jsonl')

        Invoke-Check $root | Should -Contain 'Lab 03: Student ZIP is missing labs/03-evaluate/dataset/support-golden-v2.jsonl'
    }

    It 'reports a missing solution pointer page' {
        $root = New-ValidPack
        Remove-Item (Join-Path $root 'walkthrough/solution-04.md')

        Invoke-Check $root | Should -Contain 'Lab 04 (Deploy it): missing walkthrough/solution-04.md'
    }

    It 'reports a solution page with coach-only content beyond the pointer' {
        $root = New-ValidPack
        Add-Content (Join-Path $root 'walkthrough/solution-02.md') "`n## Answer`n`nUse index settings X."

        Invoke-Check $root | Should -Contain "Lab 02 (Build it (advanced, with advanced RAG)): walkthrough/solution-02.md must contain only '# Solution 02: Build it (advanced, with advanced RAG)' and 'Follow the participant [lab guide](../labs/02-build-advanced/README.md).'"
    }

    It 'reports a solution page with coach-only prose on the link line' {
        $root = New-ValidPack
        Write-PackFile $root 'walkthrough/solution-03.md' "# Solution 03: Evaluate it`n`nAnswer: set the threshold to 0.8, then follow the participant [lab guide](../labs/03-evaluate/README.md)."

        Invoke-Check $root | Should -Contain "Lab 03 (Evaluate it): walkthrough/solution-03.md must contain only '# Solution 03: Evaluate it' and 'Follow the participant [lab guide](../labs/03-evaluate/README.md).'"
    }

    It 'reports a solution page that points to another lab' {
        $root = New-ValidPack
        Write-PackFile $root 'walkthrough/solution-05.md' "# Solution 05: Integrate it`n`nFollow the [lab guide](../labs/04-deploy/README.md)."

        Invoke-Check $root | Should -Contain "Lab 05 (Integrate it): walkthrough/solution-05.md must contain only '# Solution 05: Integrate it' and 'Follow the participant [lab guide](../labs/05-integrate/README.md).'"
    }

    It 'accepts coach material below the title and pointer of a lab that declares a coach guide' {
        $root = New-ValidPack
        Add-Content (Join-Path $root 'walkthrough/solution-06.md') "`n## Session plan`n`nPresent the hub, then run the live demo."

        Invoke-Check $root | Should -BeNullOrEmpty
    }

    It 'reports a coach guide without the participant pointer' {
        $root = New-ValidPack
        Write-PackFile $root 'walkthrough/solution-06.md' "# Solution 06: Govern it`n`n## Session plan`n`nPresent the hub."

        Invoke-Check $root | Should -Contain "Lab 06 (Govern it): walkthrough/solution-06.md must start with '# Solution 06: Govern it' and 'Follow the participant [lab guide](../labs/06-govern/README.md).'"
    }

    It 'reports a link that <Problem>' -ForEach @(
        @{
            Problem = 'differs from the file name only in case'; Page = 'labs/01-build-basic/README.md'; Link = 'assets/Products.md'
            Message = "labs/01-build-basic/README.md: link 'assets/Products.md' does not resolve to a pack file with exactly that case"
        }
        @{
            Problem = 'takes a lab guide outside the Student ZIP'; Page = 'labs/06-govern/README.md'; Link = '../../walkthrough/solution-06.md'
            Message = "labs/06-govern/README.md: link '../../walkthrough/solution-06.md' leaves the Student ZIP"
        }
        @{
            Problem = 'takes a coach guide to a challenge page'; Page = 'walkthrough/solution-06.md'; Link = '../challenges/challenge-06.md'
            Message = "walkthrough/solution-06.md: link '../challenges/challenge-06.md' leaves the Coach ZIP"
        }
    ) {
        $root = New-ValidPack
        Add-Content (Join-Path $root $Page) "`n[Link]($Link)"

        Invoke-Check $root | Should -Contain $Message
    }

    It 'reports walkthrough files beyond the six pointer pages' {
        $root = New-ValidPack
        Write-PackFile $root 'walkthrough/solutions/01-build-basic/answer.py' 'print(1)'

        Invoke-Check $root | Should -Contain 'Unexpected walkthrough file: walkthrough/solutions/01-build-basic/answer.py'
    }

    It 'reports challenge pages beyond the six labs' {
        $root = New-ValidPack
        Write-PackFile $root 'challenges/challenge-07.md' '# Challenge 07: Extra'

        Invoke-Check $root | Should -Contain 'Unexpected challenge page: challenges/challenge-07.md'
    }

    It "reports a guide that links to another lab's material" {
        $root = New-ValidPack
        Add-Content (Join-Path $root 'labs/03-evaluate/README.md') '[Other lab](../02-build-advanced/README.md)'

        Invoke-Check $root | Should -Contain 'Lab 03 (Evaluate it): labs/03-evaluate/README.md references another lab (02-build-advanced)'
    }

    It 'fails the command when the pack is invalid' {
        $root = New-ValidPack
        Remove-Item (Join-Path $root 'challenges/challenge-05.md')

        { & (Join-Path $PSScriptRoot 'check-pack.ps1') -Root $root } | Should -Throw '*missing challenges/challenge-05.md*'
    }

    It 'accepts the repository root as the content pack' {
        Invoke-Check (Resolve-Path (Join-Path $PSScriptRoot '../..')) | Should -BeNullOrEmpty
    }
}
