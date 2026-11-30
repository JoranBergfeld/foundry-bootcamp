# Structural check for the six-lab MicroHack content pack.
# Scope: package structure only (labs, order, guide sections, solution pointer pages, Student ZIP contents).
# It does not run lab code or validate provisioning or deployed resources.
param([Parameter(Mandatory)][string]$Root)

$labs = (Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'Labs.psd1')).Labs

# Student ZIP per MicroHack contentPreparation rules (99-MicroHack-Template/labautomation/README.md):
# ZIP root is the pack root; top-level files, walkthrough/, labautomation/ and challenge .md pages are not included;
# studentZipExclusions remove a top-level entry by name or an exact path.
$rootFull = (Resolve-Path -LiteralPath $Root).Path.TrimEnd('\', '/')
$files = Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force |
    ForEach-Object { $_.FullName.Substring($rootFull.Length + 1) -replace '\\', '/' } |
    Where-Object { $_ -notmatch '^\.git/' }
$defaultsPath = Join-Path $rootFull 'labautomation/lab-defaults.json'
$exclusions = @()
if (Test-Path -LiteralPath $defaultsPath) {
    $exclusions = @((Get-Content -LiteralPath $defaultsPath -Raw | ConvertFrom-Json).contentPreparation.studentZipExclusions)
} else { 'Missing labautomation/lab-defaults.json' }
$studentZip = @($files | Where-Object {
    $path = $_
    $path -match '/' -and
    $path -notmatch '^(walkthrough|labautomation)/' -and
    $path -notmatch '^challenges/.*\.md$' -and
    -not ($exclusions | Where-Object { $_ -and ($path -ceq $_ -or $path.StartsWith("$_/", [StringComparison]::Ordinal)) })
})
$participantEntries = @('labs', 'challenges', 'img')

$overviewPath = Join-Path $rootFull 'Readme.md'
if (Test-Path -LiteralPath $overviewPath) {
    $overview = Get-Content -LiteralPath $overviewPath -Raw
    $overviewLinks = @([regex]::Matches($overview, '\]\(challenges/challenge-(\d+)\.md\)') | ForEach-Object { $_.Groups[1].Value })
    if (($overviewLinks -join ',') -cne (($labs | ForEach-Object { $_.N }) -join ',')) {
        'Readme.md must link to the six challenges in order'
    }
} else { 'Missing Readme.md' }

foreach ($lab in $labs) {
    $followAlong = if ($lab.FollowAlongHeading) { $lab.FollowAlongHeading } else { '## Follow-along (40-45 minutes)' }
    $requiredSections = @('## Prerequisites', $followAlong, '## Checkpoints', '## Troubleshooting')
    $label = "Lab $($lab.N) ($($lab.Name))"
    $challenge = "challenges/challenge-$($lab.N).md"
    $challengePath = Join-Path $Root $challenge
    if (Test-Path -LiteralPath $challengePath) {
        $text = Get-Content -LiteralPath $challengePath -Raw
        $title = "# Challenge $($lab.N): $($lab.Name)"
        if (($text -split "`r?`n")[0].Trim() -ne $title) { "${label}: $challenge must be titled '$title'" }
        $guideLink = "../labs/$($lab.Dir)/README.md"
        if (-not $text.Contains("]($guideLink)")) { "${label}: $challenge must link to $guideLink" }
    } else { "${label}: missing $challenge" }

    # MicroHack discovery requires walkthrough/solution-NN.md. Most are pointers to the shared lab guide; a lab that
    # declares CoachGuide keeps the same title and pointer and adds presenter material below them.
    $solution = "walkthrough/solution-$($lab.N).md"
    $solutionPath = Join-Path $Root $solution
    if (Test-Path -LiteralPath $solutionPath) {
        $solutionTitle = "# Solution $($lab.N): $($lab.Name)"
        $solutionPointer = "Follow the participant [lab guide](../labs/$($lab.Dir)/README.md)."
        $lines = @(Get-Content -LiteralPath $solutionPath | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($lab['CoachGuide']) {
            if ($lines.Count -lt 2 -or $lines[0] -cne $solutionTitle -or $lines[1] -cne $solutionPointer) {
                "${label}: $solution must start with '$solutionTitle' and '$solutionPointer'"
            }
        } elseif ($lines.Count -ne 2 -or $lines[0] -cne $solutionTitle -or $lines[1] -cne $solutionPointer) {
            "${label}: $solution must contain only '$solutionTitle' and '$solutionPointer'"
        }
    } else { "${label}: missing $solution" }

    $guide = "labs/$($lab.Dir)/README.md"
    $guidePath = Join-Path $Root $guide
    if (-not (Test-Path -LiteralPath $guidePath)) { "${label}: missing $guide"; continue }
    if ($guide -notin $studentZip) { "${label}: Student ZIP is missing $guide" }
    $sections = @(Get-Content -LiteralPath $guidePath | Where-Object { $_ -match '^## ' } | ForEach-Object { $_.Trim() })
    foreach ($section in $requiredSections) {
        if ($section -notin $sections) { "${label}: $guide is missing section '$section'" }
    }
    if ($sections.Count -eq 0 -or $sections[0] -ne $requiredSections[0]) {
        "${label}: $guide must state '$($requiredSections[0])' as its first section"
    }

    $content = Get-Content -LiteralPath $guidePath -Raw
    foreach ($other in ($labs | Where-Object { $_.Dir -ne $lab.Dir })) {
        if ($content -and $content.Contains($other.Dir)) { "${label}: $guide references another lab ($($other.Dir))" }
    }
}

$requiredParticipantFiles = [ordered]@{
    '01' = @(
        'labs/01-build-basic/assets/products.md'
        'labs/01-build-basic/assets/store-policies.md'
    )
    '02' = @('labs/02-build-advanced/lab.ps1')
    '03' = @(
        'labs/03-evaluate/lab.ps1'
        'labs/03-evaluate/SOURCE-LICENSE.txt'
        'labs/03-evaluate/dataset/support-golden-v2.jsonl'
        'labs/03-evaluate/knowledge/support-policy.txt'
        'labs/03-evaluate/knowledge/KB-BIL-003_invoice-doesnt-match-plan-discrepancies-and-refunds.md'
        'labs/03-evaluate/knowledge/KB-DEX-005_exporting-data-formats-limits-and-scheduling.md'
        'labs/03-evaluate/optional/foundry-evals.yml'
    )
}
foreach ($n in $requiredParticipantFiles.Keys) {
    $requiredParticipantFiles[$n] | Where-Object { $_ -notin $studentZip } |
        ForEach-Object { "Lab ${n}: Student ZIP is missing $_" }
}

$studentZip | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique |
    Where-Object { $_ -notin $participantEntries } |
    ForEach-Object { "Student ZIP includes repository-only entry '$_'" }

$expectedSolutions = $labs | ForEach-Object { "walkthrough/solution-$($_.N).md" }
$files | Where-Object { $_ -match '^walkthrough/' -and $_ -notin $expectedSolutions } |
    ForEach-Object { "Unexpected walkthrough file: $_" }

$expectedChallenges = $labs | ForEach-Object { "challenges/challenge-$($_.N).md" }
$files | Where-Object { $_ -match '^challenges/[^/]+\.md$' -and $_ -notin $expectedChallenges } |
    ForEach-Object { "Unexpected challenge page: $_" }

# Relative links in published pages must resolve with exact case (Windows and macOS hide case mistakes), and must
# stay inside the copy that ships them: lab guides only reach Student ZIP content; coach pages never reach challenges/
# or labautomation/, which the Coach ZIP leaves out.
$fileSet = [Collections.Generic.HashSet[string]]::new([string[]]$files, [StringComparer]::Ordinal)
$directorySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$studentSet = [Collections.Generic.HashSet[string]]::new([string[]]$studentZip, [StringComparer]::Ordinal)
foreach ($file in $files) {
    $shipsToStudents = $studentSet.Contains($file)
    for ($parent = ($file -replace '/[^/]+$', ''); $parent -and $parent -ne $file; $parent = ($parent -replace '/?[^/]+$', '')) {
        $null = $directorySet.Add($parent)
        if ($shipsToStudents) { $null = $studentSet.Add($parent) }
    }
}
foreach ($page in $files | Where-Object { $_ -ceq 'Readme.md' -or $_ -match '^(labs|challenges|walkthrough)/.*\.md$' }) {
    $text = Get-Content -LiteralPath (Join-Path $rootFull $page) -Raw
    if (-not $text) { continue }
    $folder = if ($page -match '/') { $page -replace '/[^/]+$', '' } else { '' }
    foreach ($match in [regex]::Matches($text, '\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)')) {
        $link = $match.Groups[1].Value
        if ($link -match '^[A-Za-z][A-Za-z0-9+.-]*:' -or $link.StartsWith('#')) { continue }
        $relative = [Uri]::UnescapeDataString(($link -split '[#?]')[0])
        $segments = [Collections.Generic.List[string]]::new()
        if ($folder) { $segments.AddRange([string[]]($folder -split '/')) }
        $escapes = $false
        foreach ($segment in $relative -split '/') {
            if ($segment -eq '..') {
                if ($segments.Count -eq 0) { $escapes = $true; break }
                $segments.RemoveAt($segments.Count - 1)
            } elseif ($segment -and $segment -ne '.') {
                $segments.Add($segment)
            }
        }
        $target = $segments -join '/'
        if ($escapes -or -not ($fileSet.Contains($target) -or $directorySet.Contains($target))) {
            "${page}: link '$link' does not resolve to a pack file with exactly that case"
        } elseif ($page -match '^labs/' -and -not $studentSet.Contains($target)) {
            "${page}: link '$link' leaves the Student ZIP"
        } elseif ($page -match '^walkthrough/' -and $target -match '^(challenges|labautomation)(/|$)') {
            "${page}: link '$link' leaves the Coach ZIP"
        }
    }
}
