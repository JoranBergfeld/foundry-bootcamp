// Read-only views on the AI platform for one batch of participants. ai-platform.bicep deploys it once per batch,
// because several assignments per participant exceed ARM's 800-resources-per-template limit at about 130 participants.
// Reader on the resource group makes rg-ai-platform browsable and covers every resource in it, with one assignment per
// participant: per-resource Readers exhausted the subscription's 4000 role assignments at about 350 participants.
// Reader alone shows the resources but not their contents, so some resources also get the read role their portal needs.
// Nobody here receives an inference or write role.
targetScope = 'resourceGroup'

param foundryAccountName string
param gatewayName string
param logAnalyticsName string
param foundryViewerRoleId string

@description('[{ principalId, principalType }]')
param viewers array

var roles = {
  reader: 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
  logAnalyticsReader: '73c42c96-874c-492b-b04d-ab87d138a893'
  aiGatewayDeveloper: 'e71899cc-9858-44a9-a0e3-7b95f671540f'
}

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: foundryAccountName
}

#disable-next-line BCP081
resource gateway 'Microsoft.ApiManagement/aigateways@2026-11-01' existing = {
  name: gatewayName
}

#disable-next-line BCP081
resource workspace 'Microsoft.ApiManagement/aigateways/workspaces@2026-11-01' existing = {
  parent: gateway
  name: 'default'
}

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: logAnalyticsName
}

resource groupReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(resourceGroup().id, viewer.principalId, roles.reader)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.reader)
    principalId: viewer.principalId
    principalType: viewer.principalType
  }
}]

resource foundryViewers 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(account.id, viewer.principalId, foundryViewerRoleId)
  scope: account
  properties: {
    roleDefinitionId: foundryViewerRoleId
    principalId: viewer.principalId
    principalType: viewer.principalType
  }
}]

// Reads the configuration of models, aliases and tool servers; can't change or call them.
resource gatewayDevelopers 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(gateway.id, viewer.principalId, roles.aiGatewayDeveloper)
  scope: workspace
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.aiGatewayDeveloper)
    principalId: viewer.principalId
    principalType: viewer.principalType
  }
}]

resource logReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(logs.id, viewer.principalId, roles.logAnalyticsReader)
  scope: logs
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.logAnalyticsReader)
    principalId: viewer.principalId
    principalType: viewer.principalType
  }
}]
