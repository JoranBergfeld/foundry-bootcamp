// Runtime access for one project's managed identity: AI Gateway Models User on every alias and AI Gateway Tools User
// on every tool server of the platform catalogue. Grants calls only, no management.
targetScope = 'resourceGroup'

param gatewayName string
param principalId string

var catalog = loadJsonContent('ai-platform-catalog.json')
var modelsUserRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea')
var toolsUserRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'dce03f8d-857f-4e40-a90d-67770fa6ecd2')

#disable-next-line BCP081
resource gateway 'Microsoft.ApiManagement/aigateways@2026-11-01' existing = {
  name: gatewayName
}

#disable-next-line BCP081
resource workspace 'Microsoft.ApiManagement/aigateways/workspaces@2026-11-01' existing = {
  parent: gateway
  name: 'default'
}

#disable-next-line BCP081
resource aliases 'Microsoft.ApiManagement/aigateways/workspaces/aliases@2026-11-01' existing = [for alias in catalog.aliases: {
  parent: workspace
  name: alias.name
}]

#disable-next-line BCP081
resource toolServers 'Microsoft.ApiManagement/aigateways/workspaces/toolServers@2026-11-01' existing = [for server in catalog.toolServers: {
  parent: workspace
  name: server.name
}]

resource modelAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (alias, i) in catalog.aliases: {
  name: guid(aliases[i].id, principalId, modelsUserRoleId)
  scope: aliases[i]
  properties: {
    roleDefinitionId: modelsUserRoleId
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}]

resource toolAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (server, i) in catalog.toolServers: {
  name: guid(toolServers[i].id, principalId, toolsUserRoleId)
  scope: toolServers[i]
  properties: {
    roleDefinitionId: toolsUserRoleId
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}]
