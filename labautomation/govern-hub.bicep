// Lab 06 (Govern it): the governance hub of one subscription, deployed once per subscription by govern-deploy.ps1
// from the shared hook. The platform team (the organizer) owns everything here. The subscription's participants get
// Reader on this resource group only, so they can inspect the gateway, its policies and access, and the platform
// project, but change nothing.
targetScope = 'resourceGroup'

@description('Hub region, chosen by govern-deploy.ps1 from the platform regions.')
param location string = resourceGroup().location

@description('AI Gateway name (lowercase, at most 24 characters).')
@maxLength(24)
param gatewayName string

@description('Central Foundry account name, also its custom subdomain.')
param hubAccountName string

param logAnalyticsName string
param appInsightsName string
param containerEnvironmentName string

@maxLength(32)
param supportCasesAppName string

@description('Participants in this subscription who get read-only access to this resource group.')
param readerObjectIds array

@description('Capacity (thousands of tokens per minute) of each central deployment, keyed by deployment name.')
param capacities object

@secure()
@description('Key that the gateway sends to the support cases backend. The backend rejects calls without it.')
param supportCasesGatewayKey string

@description('Reference the PII blocklist from the production guardrail. Preflight rejects the reference until the blocklist exists, so govern-deploy.ps1 deploys a new hub with false first, then again with true.')
param attachPiiBlocklist bool = true

var catalog = loadJsonContent('govern-catalog.json')
// The PII guardrail is self-contained: "enabled": false in govern-pii.json leaves out the blocklist and its reference.
var pii = loadJsonContent('govern-pii.json')
var piiBlocklistName = pii.blocklistName
var piiBlocklists = [
  {
    blocklistName: piiBlocklistName
    blocking: true
    source: 'Completion'
  }
]
var readerRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'acdd72a7-3385-48ef-bd42-f606fba81ae7')
var foundryUserRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '53ca6127-db72-4b80-b1b0-d745d6d5456d')
var providerName = 'central-foundry'
var learnUrl = 'https://learn.microsoft.com/api/mcp'
var learnServers = filter(catalog.toolServers, server => server.backend == 'learn')
var casesServers = filter(catalog.toolServers, server => server.backend == 'support-cases')
var toolServerPolicies = [
  {
    type: 'requestRateLimit'
    count: 30
    period: 'minute'
    counterKey: [
      'identity'
    ]
  }
]
var standardGuardrailName = 'govern-standard-guardrail'
var productionGuardrailName = 'govern-production-guardrail'
// Both guardrails block the default harm categories, jailbreaks and protected text. The production guardrail adds the
// PII blocklist on model output.
var guardrailFilters = concat(flatten(map(['Hate', 'Sexual', 'Selfharm', 'Violence'], category => map(['Prompt', 'Completion'], source => {
  name: category
  blocking: true
  enabled: true
  severityThreshold: 'Medium'
  source: source
}))), [
  {
    name: 'Jailbreak'
    blocking: true
    enabled: true
    source: 'Prompt'
  }
  {
    name: 'Protected Material Text'
    blocking: true
    enabled: true
    source: 'Completion'
  }
  {
    name: 'Protected Material Code'
    blocking: false
    enabled: true
    source: 'Completion'
  }
])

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

// OTLP ingestion lets the gateway export metrics, logs and traces; the Bicep types predate the property.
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

resource hubAccount 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: hubAccountName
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
    customSubDomainName: hubAccountName
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
  }
}

// The platform team's project: the central deployments and guardrails, plus connections to the full catalogue.
resource platformProject 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = {
  parent: hubAccount
  name: 'platform'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: 'Platform team (central models)'
    description: 'Central models and guardrails behind the AI Gateway. Dev and prod projects reach them only through the gateway.'
  }
}

// The RAI policy schema documents no PII filter fields, so central PII blocking uses regex blocklist items.
resource piiBlocklist 'Microsoft.CognitiveServices/accounts/raiBlocklists@2025-06-01' = if (pii.enabled) {
  parent: hubAccount
  name: piiBlocklistName
  properties: {
    description: pii.description
  }
  // The provider can reject concurrent child operations on one account.
  dependsOn: [
    platformProject
  ]
}

@batchSize(1)
resource piiBlocklistItems 'Microsoft.CognitiveServices/accounts/raiBlocklists/raiBlocklistItems@2025-06-01' = [for item in pii.patterns: if (pii.enabled) {
  parent: piiBlocklist
  name: item.name
  properties: {
    isRegex: true
    pattern: item.pattern
  }
}]

// The dev models' guardrail: synthetic data, so no PII blocklist.
resource standardGuardrail 'Microsoft.CognitiveServices/accounts/raiPolicies@2025-06-01' = {
  parent: hubAccount
  name: standardGuardrailName
  properties: {
    basePolicyName: 'Microsoft.DefaultV2'
    mode: 'Default'
    contentFilters: guardrailFilters
  }
  // The provider can reject concurrent child operations on one account, so the guardrails follow the blocklist.
  dependsOn: [
    piiBlocklistItems
  ]
}

// The production models' guardrail. Production handles real customer data, so it also blocks contact details.
resource productionGuardrail 'Microsoft.CognitiveServices/accounts/raiPolicies@2025-06-01' = {
  parent: hubAccount
  name: productionGuardrailName
  properties: {
    basePolicyName: 'Microsoft.DefaultV2'
    // Default (synchronous) filtering holds output back until it is checked, so streamed PII never reaches callers.
    mode: 'Default'
    contentFilters: guardrailFilters
    customBlocklists: pii.enabled && attachPiiBlocklist ? piiBlocklists : []
  }
  dependsOn: [
    standardGuardrail
  ]
}

@batchSize(1)
resource deployments 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = [for model in catalog.models: {
  parent: hubAccount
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
    raiPolicyName: model.guardrail == 'production' ? productionGuardrail.name : standardGuardrail.name
  }
}]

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

// The gateway is the only caller of the central models. Teams get no role on this account.
resource gatewayFoundryUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(hubAccount.id, gateway.id, foundryUserRoleId)
  scope: hubAccount
  properties: {
    roleDefinitionId: foundryUserRoleId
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
    displayName: 'Central Foundry'
    description: 'The platform team\'s Foundry account. The gateway calls it with its managed identity, without keys.'
    foundry: {
      endpoint: {
        url: endsWith(hubAccount.properties.endpoint, '/') ? hubAccount.properties.endpoint : '${hubAccount.properties.endpoint}/'
      }
      resourceIds: [
        hubAccount.id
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

// Aliases are what projects call. Access is granted per alias, so a project only reaches the aliases of its team.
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
        // A stable ID keeps the spend counted so far when the amount changes.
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

// A deployment PUTs each whole MCP server, so a hook rerun restores these tool controls. Each environment reaches its
// own view of a backend: its tool server's allow and block lists decide which tools it may call.
#disable-next-line BCP081
resource learnTools 'Microsoft.ApiManagement/aigateways/workspaces/toolServers@2026-11-01' = [for server in learnServers: {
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
        namespace: 'learn'
        kind: 'mcp'
        mode: 'failClosed'
        mcp: {
          endpoint: {
            url: learnUrl
          }
          transport: 'streamableHttp'
        }
      }
    ]
    policies: toolServerPolicies
  }
}]

resource containerEnvironment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: containerEnvironmentName
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
  }
}

resource containerDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'govern-container-logs'
  scope: containerEnvironment
  properties: {
    workspaceId: logs.id
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
  }
}

// Synthetic support cases backend. It answers only requests that carry the gateway's key, so teams reach it through
// the gateway.
resource supportCasesApp 'Microsoft.App/containerApps@2025-01-01' = {
  name: supportCasesAppName
  location: location
  properties: {
    managedEnvironmentId: containerEnvironment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8000
        transport: 'http'
        allowInsecure: false
      }
      secrets: [
        {
          name: 'gateway-key'
          value: supportCasesGatewayKey
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'support-cases'
          image: 'python:3.12.12-slim'
          command: [
            '/bin/sh'
            '-c'
          ]
          // Embed the packaged server so MicroHack needs no separate image build or registry.
          args: [
            'set -e\npip install --no-cache-dir --disable-pip-version-check -r /dev/stdin <<\'REQUIREMENTS\'\n${loadTextContent('support-cases/requirements.txt')}\nREQUIREMENTS\nexec python -u -c "$MCP_SERVER_SOURCE"'
          ]
          env: [
            {
              name: 'MCP_SERVER_SOURCE'
              value: loadTextContent('support-cases/server.py')
            }
            {
              name: 'SUPPORT_CASES_GATEWAY_KEY'
              secretRef: 'gateway-key'
            }
          ]
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          probes: [
            {
              type: 'Startup'
              httpGet: {
                path: '/healthz'
                port: 8000
              }
              periodSeconds: 10
              failureThreshold: 30
            }
            {
              type: 'Readiness'
              httpGet: {
                path: '/healthz'
                port: 8000
              }
              periodSeconds: 10
            }
            {
              type: 'Liveness'
              httpGet: {
                path: '/healthz'
                port: 8000
              }
              periodSeconds: 30
            }
          ]
        }
      ]
      // One warm replica avoids cold starts while a whole room calls the tools.
      scale: {
        minReplicas: 1
        maxReplicas: 3
        rules: [
          {
            name: 'http'
            http: {
              metadata: {
                concurrentRequests: '20'
              }
            }
          }
        ]
      }
    }
  }
}

#disable-next-line BCP081
resource casesTools 'Microsoft.ApiManagement/aigateways/workspaces/toolServers@2026-11-01' = [for server in casesServers: {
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
        namespace: 'support'
        kind: 'mcp'
        mode: 'failClosed'
        mcp: {
          endpoint: {
            url: 'https://${supportCasesApp.properties.configuration.ingress.fqdn}/mcp'
          }
          transport: 'streamableHttp'
        }
        authentication: {
          headers: [
            {
              name: 'X-Gateway-Key'
              value: supportCasesGatewayKey
            }
          ]
        }
      }
    ]
    policies: toolServerPolicies
  }
}]

// The platform project shows the full catalogue: every alias and the full support cases server. Participants can open
// it read-only; only the platform team can build in it.
module platformConnections 'govern-project-connections.bicep' = {
  name: 'govern-connections-platform'
  params: {
    accountName: hubAccount.name
    projectName: platformProject.name
    environmentId: 'platform'
    gatewayName: gateway.name
    gatewayId: gateway.id
    gatewayUrl: 'https://${gateway.properties.frontend.defaultHostname}'
    gatewayLocation: location
  }
  dependsOn: [
    aliases
    learnTools
    casesTools
  ]
}

module platformAccess 'govern-gateway-roles.bicep' = {
  name: 'govern-access-platform'
  params: {
    gatewayName: gateway.name
    principalId: platformProject.identity.principalId
    aliasNames: toObject(catalog.environments, item => item.id).platform.aliases
    toolServerNames: toObject(catalog.environments, item => item.id).platform.toolServers
  }
  dependsOn: [
    aliases
    learnTools
    casesTools
  ]
}

// Read-only for participants: they can inspect the hub but hold no write or role-assignment rights on it.
resource participantReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for objectId in readerObjectIds: {
  name: guid(resourceGroup().id, objectId, readerRoleId)
  properties: {
    roleDefinitionId: readerRoleId
    principalId: objectId
    principalType: 'User'
  }
}]

output gatewayName string = gateway.name
output gatewayId string = gateway.id
output gatewayLocation string = location
output gatewayUrl string = 'https://${gateway.properties.frontend.defaultHostname}'
output gatewayPrincipalId string = gateway.identity.principalId
output hubAccountName string = hubAccount.name
output platformProjectName string = platformProject.name
output appInsightsId string = insights.id
