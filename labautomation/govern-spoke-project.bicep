// One team project of one participant: no model deployments, only connections to the event AI Gateway.
// The project's managed identity is the caller the gateway authorizes, per alias and per MCP server.
targetScope = 'resourceGroup'

param location string
param accountName string
param projectName string

@description('Team in govern-catalog.json, for example support or engineering.')
param teamId string

param participantObjectId string

@description('The participant\'s lab user name, such as labuser-0015, shown in the project\'s display name.')
param labUserName string

param hubResourceGroupName string
param gatewayName string
param gatewayId string
param gatewayUrl string
param gatewayLocation string

var catalog = loadJsonContent('govern-catalog.json')
var team = toObject(catalog.teams, candidate => candidate.id)[teamId]
var aliasBackends = toObject(catalog.aliases, alias => alias.name, alias => alias.backend)
var backendModels = toObject(catalog.models, model => model.deployment, model => {
  name: model.model
  version: model.version
})
var foundryUserRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '53ca6127-db72-4b80-b1b0-d745d6d5456d')
// Connection names share one namespace across all projects of a Foundry account, so each starts with its project's
// name, which is unique there. The connections API allows 3-33 characters matching ^[a-zA-Z0-9][a-zA-Z0-9_-]{2,32}$.
var modelConnectionName = '${projectName}-gateway'

// The same metadata that Add consuming project writes. The values are strings; two of them are JSON documents.
var gatewayResource = {
  id: gatewayId
  name: gatewayName
  gatewayUrl: gatewayUrl
  location: gatewayLocation
  subscriptionId: split(gatewayId, '/')[2]
  resourceGroup: split(gatewayId, '/')[4]
}
// Projects also see aliases their team can't call, so participants can watch the gateway refuse them.
var connectedModels = map(team.visibleAliases, alias => {
  name: alias
  properties: {
    model: {
      name: backendModels[aliasBackends[alias]].name
      version: backendModels[aliasBackends[alias]].version
      format: 'OpenAI'
    }
  }
})

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: accountName
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: account
  name: projectName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: '${team.displayName} (${labUserName})'
    description: 'Govern it spoke project. It has no model deployments: models and tools come from the event AI Gateway.'
  }
}

resource modelConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: modelConnectionName
  properties: {
    category: 'ApiManagement'
    target: '${gatewayUrl}/default/models/openai/v1'
    // The project signs in to the gateway with its own identity. The Bicep types don't list this value yet.
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    audience: 'https://azure-api.net/aigateway'
    isSharedToAll: false
    metadata: {
      apimResourceKind: 'AiGateway'
      apimResource: string(gatewayResource)
      deploymentInPath: 'false'
      inferenceAPIVersion: ''
      models: string(connectedModels)
      upstreamSurface: 'responses'
    }
  }
}

resource toolConnections 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = [for server in team.toolServers: {
  parent: project
  name: '${projectName}-${server}'
  properties: {
    category: 'RemoteTool'
    target: '${gatewayUrl}/default/toolservers/${server}/mcp'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    audience: 'https://ai.gateway.azure.com'
    isSharedToAll: false
    metadata: {
      type: 'generic_mcp'
    }
  }
  dependsOn: [
    modelConnection
  ]
}]

// The participant may build in this project only; the account-level Reader comes from the account template.
resource participantAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(project.id, participantObjectId, foundryUserRoleId)
  scope: project
  properties: {
    roleDefinitionId: foundryUserRoleId
    principalId: participantObjectId
    principalType: 'User'
  }
}

module gatewayAccess 'govern-gateway-roles.bicep' = {
  name: 'govern-roles-${projectName}'
  scope: resourceGroup(hubResourceGroupName)
  params: {
    gatewayName: gatewayName
    principalId: project.identity.principalId
    aliasNames: team.aliases
    toolServerNames: team.toolServers
  }
}

output projectName string = project.name
output projectPrincipalId string = project.identity.principalId
