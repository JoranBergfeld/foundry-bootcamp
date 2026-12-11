#Requires -Version 7.2
<#
.SYNOPSIS
    Regenerates the run table in LOG.md and STATUS.md from the run records in runs/*.json.
.DESCRIPTION
    LOG.md: only the section between the doctor-runs markers is rewritten (inserted after the intro paragraph the
    first time); the hand-written history above and below is kept as is. STATUS.md is generated whole: one row per
    fault in faults.json, cells from the newest fleet-wide detection of that fault. Deterministic, so rerunning
    without new records changes nothing. doctor.ps1 calls this after every run.
#>
[CmdletBinding()]
param(
    [string]$RunsDir = (Join-Path $PSScriptRoot '..\runs'),
    [string]$LogPath = (Join-Path $PSScriptRoot '..\LOG.md'),
    [string]$StatusPath = (Join-Path $PSScriptRoot '..\STATUS.md'),
    [string]$CatalogPath = (Join-Path $PSScriptRoot 'faults.json')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DoctorRunner.psm1') -Force

function Write-IfChanged([string]$Path, [string]$Text) {
    $old = if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllText($Path) } else { $null }
    if ($old -ceq $Text) { return $false }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
    $true
}

$records = Get-DoctorRunRecords $RunsDir
$catalog = Get-DoctorCatalog $CatalogPath

$log = if (Test-Path -LiteralPath $LogPath) { [IO.File]::ReadAllText($LogPath) } else { "# Bootcamp doctor log`n" }
$logChanged = Write-IfChanged $LogPath (Update-DoctorLogText -Text $log -Section (Format-DoctorLogSection -Records $records))

$nl = if ($log.Contains("`r`n")) { "`r`n" } else { "`n" }
$statusChanged = Write-IfChanged $StatusPath (((Format-DoctorStatus -Catalog $catalog -Records $records) -join $nl) + $nl)

[pscustomobject]@{ Records = @($records).Count; LogChanged = $logChanged; StatusChanged = $statusChanged }
