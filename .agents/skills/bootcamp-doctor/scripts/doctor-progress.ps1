# Dot-source from a fix-*.ps1: . "$PSScriptRoot\doctor-progress.ps1"
# Shared progress reporting for the doctor's parallel fixes (SKILL.md, Recipe).

function Watch-DoctorJob {
    <#
    .SYNOPSIS
        Waits for a ForEach-Object -Parallel -AsJob job and prints "done/total" every -IntervalSeconds.
    .DESCRIPTION
        Each item the job emits must have a Result property; its text up to the first ':' is the
        outcome bucket (patched, skipped, error, ...). Progress is printed and also written as JSON to
        -ProgressFile, so an agent or harness can follow a run without reading the console.
        Returns all results.
    #>
    param(
        [Parameter(Mandatory)] $Job,
        [Parameter(Mandatory)] [int]$Total,
        [string]$Label = 'fix',
        [int]$IntervalSeconds = 60,
        [string]$ProgressFile
    )
    $started = Get-Date
    while ($true) {
        $finished = $Job.State -notin 'NotStarted', 'Running'
        $results = @(Receive-Job $Job -Keep -ErrorAction SilentlyContinue | Where-Object { $_ -and $_.PSObject.Properties['Result'] })
        $buckets = [ordered]@{}
        $results | Group-Object { $_.Result -replace ':.*' } | Sort-Object Name | ForEach-Object { $buckets[$_.Name] = $_.Count }
        $pct = if ($Total) { [int](100 * $results.Count / $Total) } else { 100 }
        $elapsed = [int]((Get-Date) - $started).TotalMinutes
        $line = '[{0:HH:mm}] {1}: {2}/{3} done ({4}%), {5} min; {6}' -f (Get-Date), $Label, $results.Count, $Total, $pct, $elapsed,
            (($buckets.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', ')
        Write-Host $line
        if ($ProgressFile) {
            [ordered]@{ label = $Label; at = (Get-Date).ToString('o'); done = $results.Count; total = $Total; buckets = $buckets; finished = $finished } |
                ConvertTo-Json | Set-Content $ProgressFile
        }
        if ($finished) { Remove-Job $Job -Force; return $results }
        Wait-Job $Job -Timeout $IntervalSeconds | Out-Null
    }
}
