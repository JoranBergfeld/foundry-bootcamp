// The event's AI platform: a central Foundry run by a company platform team, published through an Azure AI Gateway.
// deploy-ai-platform.ps1 deploys it once per event from global-event-deploy.ps1. Participants get read-only views of
// the Foundry, the gateway and their telemetry. They reach the models and tools only through the gateway.
targetScope = 'resourceGroup'

@description('Platform region, chosen by deploy-ai-platform.ps1 from the platform-supplied regions.')
param location string = resourceGroup().location

param foundryAccountName string

@description('AI Gateway name (lowercase, at most 24 characters).')
@maxLength(24)
param gatewayName string

param logAnalyticsName string
param appInsightsName string

@description('Capacity (thousands of tokens per minute) of each central deployment, keyed by deployment name.')
param capacities object

@description('Principals that get the read-only views and may call the gateway tool servers: [{ principalId, principalType }].')
param viewers array

@description('Resource ID of the custom read-only Foundry data-plane role (ai-platform-viewer-role.bicep).')
param foundryViewerRoleId string

var catalog = loadJsonContent('ai-platform-catalog.json')
var roles = {
  reader: 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
  logAnalyticsReader: '73c42c96-874c-492b-b04d-ab87d138a893'
  monitoringMetricsPublisher: '3913510d-42f4-4e42-8a64-420c390055eb'
  foundryUser: '53ca6127-db72-4b80-b1b0-d745d6d5456d'
  aiGatewayDeveloper: 'e71899cc-9858-44a9-a0e3-7b95f671540f'
  aiGatewayToolsUser: 'dce03f8d-857f-4e40-a90d-67770fa6ecd2'
}
var providerName = 'central-foundry'

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: logAnalyticsName
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    features: {
      disableLocalAuth: true
      enableLogAccessUsingOnlyResourcePermissions: true
    }
  }
}

// OTLP ingestion gives the gateway its telemetry endpoints; the published Bicep types predate the property.
resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  kind: 'web'
  properties: union({
    Application_Type: 'web'
    WorkspaceResourceId: logs.id
    DisableLocalAuth: true
  }, {
    AzureMonitorWorkspaceIngestionMode: 'Enabled'
  })
}

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: foundryAccountName
  location: location
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    allowProjectManagement: true
    customSubDomainName: foundryAccountName
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
  }
}

resource accountDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'ai-platform-foundry'
  scope: account
  properties: {
    workspaceId: logs.id
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: account
  name: 'platform'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: 'AI platform'
    description: 'The platform team\'s central models and tools. Teams reach them through the AI Gateway.'
  }
}

@batchSize(1)
resource deployments 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for model in catalog.models: {
  parent: account
  name: model.deployment
  sku: {
    name: 'GlobalStandard'
    capacity: capacities[model.deployment]
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: model.model
      version: model.version
    }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
  dependsOn: [
    project
  ]
}]

// The resource provider requires this routing metadata even with project-managed identity.
resource tracingConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = {
  parent: project
  name: 'ai-platform-tracing'
  properties: {
    category: 'AppInsights'
    target: insights.id
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    isSharedToAll: true
    metadata: {
      ApiType: 'Azure'
      ResourceId: insights.id
      ApplicationInsightsConnectionString: insights.properties.ConnectionString
    }
  }
}

resource projectTraceIngestion 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(insights.id, project.id, roles.monitoringMetricsPublisher)
  scope: insights
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.monitoringMetricsPublisher)
    principalId: project.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

#disable-next-line BCP081
resource gateway 'Microsoft.ApiManagement/aigateways@2026-11-01' = {
  name: gatewayName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {}
}

#disable-next-line BCP081
resource workspace 'Microsoft.ApiManagement/aigateways/workspaces@2026-11-01' existing = {
  parent: gateway
  name: 'default'
}

// The gateway is the only caller of the central models; no person holds an inference role on this account.
resource gatewayFoundryUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(account.id, gateway.id, roles.foundryUser)
  scope: account
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.foundryUser)
    principalId: gateway.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

#disable-next-line BCP081
resource provider 'Microsoft.ApiManagement/aigateways/workspaces/modelProviders@2026-11-01' = {
  parent: workspace
  name: providerName
  properties: {
    modelProviderType: 'Foundry'
    displayName: 'AI platform Foundry'
    description: 'The platform team\'s central Foundry. The gateway calls it with its managed identity.'
    foundry: {
      endpoint: {
        url: endsWith(account.properties.endpoint, '/') ? account.properties.endpoint : '${account.properties.endpoint}/'
      }
      resourceIds: [
        account.id
      ]
    }
    authentication: {
      managedIdentity: {
        resource: 'https://cognitiveservices.azure.com/'
      }
    }
  }
  dependsOn: [
    gatewayFoundryUser
  ]
}

#disable-next-line BCP081
resource models 'Microsoft.ApiManagement/aigateways/workspaces/modelProviders/models@2026-11-01' = [for (model, i) in catalog.models: {
  parent: provider
  name: model.deployment
  properties: {
    displayName: model.deployment
    description: model.description
    supportedEndpoints: [
      '/openai/v1/chat/completions'
      '/openai/v1/responses'
    ]
    deployment: {
      resourceId: deployments[i].id
      modelName: model.deployment
      modelVersion: model.version
    }
  }
}]

// Aliases are what callers use. Limits count per calling identity, so one team can't exhaust the room's quota.
#disable-next-line BCP081
resource aliases 'Microsoft.ApiManagement/aigateways/workspaces/aliases@2026-11-01' = [for alias in catalog.aliases: {
  parent: workspace
  name: alias.name
  properties: {
    description: alias.description
    backendModels: [
      {
        resourceId: resourceId('Microsoft.ApiManagement/aigateways/workspaces/modelProviders/models', gateway.name, workspace.name, provider.name, alias.backend)
      }
    ]
    policies: concat(alias.?tokensPerMinute == null ? [] : [
      {
        type: 'tokenLimit'
        count: alias.?tokensPerMinute
        period: 'minute'
        counterKey: [
          'identity'
        ]
      }
    ], alias.?costLimit == null ? [] : [
      {
        type: 'costLimit'
        id: alias.?costLimit.?id
        amount: json(alias.?costLimit.?amountUsd ?? '0')
        period: alias.?costLimit.?period
        counterKey: [
          'identity'
        ]
      }
    ])
  }
  dependsOn: [
    models
  ]
}]

#disable-next-line BCP081
resource toolServers 'Microsoft.ApiManagement/aigateways/workspaces/toolServers@2026-11-01' = [for server in catalog.toolServers: {
  parent: workspace
  name: server.name
  properties: {
    displayName: server.displayName
    description: server.description
    toolServerType: 'mcp'
    accessState: 'active'
    allowList: server.allowList
    blockList: server.blockList
    endpoints: [
      {
        namespace: server.namespace
        kind: 'mcp'
        mode: 'failClosed'
        // Without it the endpoint exposes no tools. Exposed names get the namespace prefix, as the allow list expects.
        tools: server.upstreamTools
        mcp: {
          endpoint: {
            url: server.url
          }
          transport: 'streamableHttp'
        }
      }
    ]
    policies: [
      {
        type: 'requestRateLimit'
        count: 30
        period: 'minute'
        counterKey: [
          'identity'
        ]
      }
    ]
  }
}]

// The platform project shows the catalogue the way a team sees it: the gateway's models and tools as connections.
module platformConnections 'ai-platform-connections.bicep' = {
  name: 'ai-platform-connections-platform'
  params: {
    accountName: account.name
    projectName: project.name
    gatewayId: gateway.id
    gatewayName: gateway.name
    gatewayUrl: 'https://${gateway.properties.frontend.defaultHostname}'
    gatewayLocation: location
    includeUserTokenTools: false
  }
  dependsOn: [
    aliases
    toolServers
  ]
}

module platformAccess 'ai-platform-access.bicep' = {
  name: 'ai-platform-access-platform'
  params: {
    gatewayName: gateway.name
    principalId: project.identity.principalId
  }
  dependsOn: [
    aliases
    toolServers
  ]
}

// Read-only views. Reader alone shows the resources but not their contents, so each resource also gets the
// read role its portal needs. Nobody here receives an inference or write role.
resource foundryReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(account.id, viewer.principalId, roles.reader)
  scope: account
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

resource gatewayReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(gateway.id, viewer.principalId, roles.reader)
  scope: gateway
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.reader)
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

resource insightsReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for viewer in viewers: {
  name: guid(insights.id, viewer.principalId, roles.reader)
  scope: insights
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.reader)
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

// Lets the participants' user-token tool connections call the governed tools. Models stay project-identity only.
module viewerToolAccess 'ai-platform-tool-users.bicep' = {
  name: 'ai-platform-tool-users'
  params: {
    gatewayName: gateway.name
    viewers: viewers
  }
  dependsOn: [
    toolServers
  ]
}

output gatewayName string = gateway.name
output gatewayId string = gateway.id
output gatewayLocation string = location
output gatewayUrl string = 'https://${gateway.properties.frontend.defaultHostname}'
output gatewayPrincipalId string = gateway.identity.principalId
output foundryAccountName string = account.name
output foundryProjectName string = project.name
output foundryProjectEndpoint string = uri(account.properties.endpoints['AI Foundry API'], 'api/projects/${project.name}')
output appInsightsId string = insights.id
