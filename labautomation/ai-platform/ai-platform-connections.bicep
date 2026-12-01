// Connects one existing Foundry project to the AI platform gateway, without keys:
// - one model connection that lists the gateway's aliases, signed in with the project's managed identity;
// - one MCP connection per gateway tool server, signed in with the project's managed identity;
// - optionally, one MCP connection per tool server that calls the gateway with the signed-in user's own token.
// Used by ai-platform.bicep for the platform project and by connect-ai-platform.ps1 for participant projects.
targetScope = 'resourceGroup'

param accountName string
param projectName string
param gatewayName string
param gatewayId string
param gatewayUrl string
param gatewayLocation string
param includeUserTokenTools bool

var catalog = loadJsonContent('ai-platform-catalog.json')
var names = catalog.connections
var backendModels = toObject(catalog.models, model => model.deployment, model => {
  name: model.model
  version: model.version
})
var gatewayResource = {
  id: gatewayId
  name: gatewayName
  gatewayUrl: gatewayUrl
  location: gatewayLocation
  subscriptionId: split(gatewayId, '/')[2]
  resourceGroup: split(gatewayId, '/')[4]
}
var connectedModels = map(catalog.aliases, alias => {
  name: alias.name
  properties: {
    model: {
      name: backendModels[alias.backend].name
      version: backendModels[alias.backend].version
      format: 'OpenAI'
    }
  }
})

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: accountName
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' existing = {
  parent: account
  name: projectName
}

// Agents reference a model as '<connection>/<alias>', for example 'ai-platform-models/platform-chat'.
resource modelConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: names.models
  properties: {
    category: 'ApiManagement'
    target: '${gatewayUrl}/default/models/openai/v1'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    audience: names.modelAudience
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

resource toolConnections 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = [for server in catalog.toolServers: {
  parent: project
  name: '${names.toolPrefix}${server.name}'
  properties: {
    category: 'RemoteTool'
    target: '${gatewayUrl}/default/toolservers/${server.name}/mcp'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    audience: names.toolAudience
    isSharedToAll: false
    metadata: {
      type: 'generic_mcp'
    }
  }
  dependsOn: [
    modelConnection
  ]
}]

resource userToolConnections 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = [for server in catalog.toolServers: if (includeUserTokenTools) {
  parent: project
  name: '${names.toolPrefix}${server.name}${names.userToolSuffix}'
  properties: {
    category: 'RemoteTool'
    target: '${gatewayUrl}/default/toolservers/${server.name}/mcp'
    #disable-next-line BCP036
    authType: 'UserEntraToken'
    audience: names.toolAudience
    isSharedToAll: false
    metadata: {
      type: 'generic_mcp'
    }
  }
  dependsOn: [
    toolConnections
  ]
}]
