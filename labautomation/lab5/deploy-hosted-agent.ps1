param(
    [Parameter(Mandatory = $true)][string]$ProjectResourceId,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'HostedDeployment.psm1')
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1') -Force
if ($ProjectResourceId -notmatch '^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft.CognitiveServices/accounts/([^/]+)/projects/([^/]+)$') {
    throw 'Supply the existing Foundry project ARM resource ID.'
}
$config = @{
    AZURE_SUBSCRIPTION_ID = $Matches[1]; AZURE_RESOURCE_GROUP = $Matches[2]
    AZURE_AI_ACCOUNT_NAME = $Matches[3]; AZURE_AI_PROJECT_NAME = $Matches[4]
    AZURE_AI_PROJECT_RESOURCE_ID = $ProjectResourceId
}
$context = Get-AzContext
if (-not $context -or $context.Subscription.Id -ne $config.AZURE_SUBSCRIPTION_ID) {
    throw 'Select the target subscription in Azure PowerShell before deploying.'
}
$config.AZURE_TENANT_ID = $context.Tenant.Id
Sync-LabCostControls -ProjectResourceId $ProjectResourceId -BestEffort
$project = Invoke-LabRequest $config GET "https://management.azure.com$ProjectResourceId`?api-version=2025-06-01"
$config.AZURE_AI_PROJECT_ENDPOINT = $project.properties.endpoints['AI Foundry API']
$config.AZURE_LOCATION = $project.location
$agent = Invoke-LabRequest $config GET (
    "$($config.AZURE_AI_PROJECT_ENDPOINT)/agents/lab5-support-agent-copilot?api-version=v1")
$definition = $agent.versions.latest.definition
$config.COPILOT_MODEL_DEPLOYMENT_NAME = $definition.model
$config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = $definition.rai_config.rai_policy_name
foreach ($tool in $definition.tools) {
    switch ($tool['server_label']) {
        'support-calls' { $config.SUPPORT_CALLS_MCP_ENDPOINT = $tool.server_url }
        'knowledge-base' { $config.KNOWLEDGE_BASE_MCP_ENDPOINT = $tool.server_url }
    }
}
Deploy-HostedCopilot $config -Force:$Force
