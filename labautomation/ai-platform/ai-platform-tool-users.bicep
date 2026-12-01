// AI Gateway Tools User on every tool server for the event's participants, so their user-token tool connections can
// call the governed tools as themselves. Participants get no role on the model aliases.
targetScope = 'resourceGroup'

param gatewayName string

@description('[{ principalId, principalType }]')
param viewers array

var catalog = loadJsonContent('ai-platform-catalog.json')
var toolsUserRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'dce03f8d-857f-4e40-a90d-67770fa6ecd2')
var grants = flatten(map(range(0, length(catalog.toolServers)), i => map(viewers, viewer => {
  server: i
  principalId: viewer.principalId
  principalType: viewer.principalType
})))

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
resource toolServers 'Microsoft.ApiManagement/aigateways/workspaces/toolServers@2026-11-01' existing = [for server in catalog.toolServers: {
  parent: workspace
  name: server.name
}]

resource toolAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for grant in grants: {
  name: guid(toolServers[grant.server].id, grant.principalId, toolsUserRoleId)
  scope: toolServers[grant.server]
  properties: {
    roleDefinitionId: toolsUserRoleId
    principalId: grant.principalId
    principalType: grant.principalType
  }
}]
