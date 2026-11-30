// Runtime access for one project's managed identity, scoped to single aliases and MCP servers in the hub.
// AI Gateway Models User on an alias and AI Gateway Tools User on an MCP server grant calls only; no management.
targetScope = 'resourceGroup'

param gatewayName string
param principalId string
param aliasNames array
param toolServerNames array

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
resource aliases 'Microsoft.ApiManagement/aigateways/workspaces/aliases@2026-11-01' existing = [for name in aliasNames: {
  parent: workspace
  name: name
}]

#disable-next-line BCP081
resource toolServers 'Microsoft.ApiManagement/aigateways/workspaces/toolServers@2026-11-01' existing = [for name in toolServerNames: {
  parent: workspace
  name: name
}]

resource modelAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (name, i) in aliasNames: {
  name: guid(aliases[i].id, principalId, modelsUserRoleId)
  scope: aliases[i]
  properties: {
    roleDefinitionId: modelsUserRoleId
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}]

resource toolAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (name, i) in toolServerNames: {
  name: guid(toolServers[i].id, principalId, toolsUserRoleId)
  scope: toolServers[i]
  properties: {
    roleDefinitionId: toolsUserRoleId
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}]
