#Requires -Version 7.2
[CmdletBinding()]
param([string]$AgentName = $env:FOUNDRY_AGENT_NAME)

$ErrorActionPreference = 'Stop'
$yaml = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'azure.yaml') -Raw
$names = [regex]::Matches($yaml, '(?m)^        name: ([^\r\n]+)')
if (-not $AgentName -or $names.Count -ne 1 -or $names[0].Groups[1].Value -cne $AgentName) {
    throw 'azure.yaml agent name differs from the selected environment. Run ./lab.ps1 -Action Configure -Environment dev (or prod), then Preflight before deploying.'
}
