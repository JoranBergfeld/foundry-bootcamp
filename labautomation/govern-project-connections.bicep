// Connects one existing Foundry project to the AI Gateway: a model connection that lists the aliases the project may
// see, and one MCP connection per tool server of its environment. The project signs in to the gateway with its own
// managed identity, so it holds no key. govern-hub.bicep uses it for the platform project, and
// govern-environment.bicep for a participant's dev and prod projects.
targetScope = 'resourceGroup'

param accountName string
param projectName string

@description('Environment in govern-catalog.json: dev, prod or platform.')
param environmentId string

param gatewayName string
param gatewayId string
param gatewayUrl string
param gatewayLocation string

var catalog = loadJsonContent('govern-catalog.json')
var settings = toObject(catalog.environments, item => item.id)[environmentId]
var aliasBackends = toObject(catalog.aliases, alias => alias.name, alias => alias.backend)
var backendModels = toObject(catalog.models, model => model.deployment, model => {
  name: model.model
  version: model.version
})
// Connection names share one namespace across all projects of a Foundry account. Only one project per account gets
// these connections, and no other bootcamp connection starts with 'govern-'. The connections API allows 3-33
// characters matching ^[a-zA-Z0-9][a-zA-Z0-9_-]{2,32}$.
var modelConnectionName = 'govern-gateway'

// The same metadata that Add consuming project writes. The values are strings; two of them are JSON documents.
var gatewayResource = {
  id: gatewayId
  name: gatewayName
  gatewayUrl: gatewayUrl
  location: gatewayLocation
  subscriptionId: split(gatewayId, '/')[2]
  resourceGroup: split(gatewayId, '/')[4]
}
// Projects also see aliases their environment can't call, so participants can watch the gateway refuse them.
var connectedModels = map(settings.visibleAliases, alias => {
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

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' existing = {
  parent: account
  name: projectName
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

resource toolConnections 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = [for server in settings.toolServers: {
  parent: project
  name: 'govern-${server}'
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

output connectionNames array = concat([modelConnection.name], map(settings.toolServers, server => 'govern-${server}'))
