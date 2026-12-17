targetScope = 'resourceGroup'

@description('Chosen by MicroHack. Existing environments remain in their current resource group region.')
param location string = resourceGroup().location

@minLength(1)
@description('Participant Entra user object IDs supplied by MicroHack.')
param participantObjectIds array

@minLength(1)
@description('Object ID of the authenticated MicroHack provisioner.')
param provisionerObjectId string

@description('Stable MicroHack event ID used to distinguish Search services for new allocations.')
param eventId string = ''

@description('Existing Search service names in this resource group, supplied by the provisioning hook.')
param existingSearchServiceNames array = []

@description('Existing Search services verified as bootcamp-owned by a resource tag or prior deployment output.')
param ownedSearchServiceNames array = []

@description('Validated bootcamp Search name to preserve when the MicroHack event ID is unavailable.')
param preservedSearchServiceName string = ''

@description('Existing Storage tags by account name, supplied by the provisioning hook on reruns.')
param existingStorageAccountTags object = {}

@description('Existing Search SKUs by service name, supplied by the provisioning hook to prevent in-place serverless migrations.')
param existingSearchServiceSkus object = {}

@description('Provision the integrated lab5 project and support-call dependencies. Organizers may explicitly skip it.')
param enableLab5 bool = true

@description('Provision the lab4 dev and prod projects for the hosted-agent release loop. Organizers may explicitly skip it.')
param enableLab4 bool = true

@description('Existing Function tags, preserved by the hook when reconciling lab5.')
param existingFunctionAppTags object = {}

var suffix = uniqueString(resourceGroup().id)
var accountName = 'foundry-bootcamp-${suffix}'
// Per-participant model capacities, sized for labsPerSubscription participants sharing one subscription quota pool.
var models = loadJsonContent('lab-config.json').modelDeployments
// One project per lab on the single account. Indexes are fixed: other resources reference projects[i].
// Connection names are unique per account, not per project, so every per-project connection carries the lab name.
var labProjects = [
  {
    name: 'lab1'
    enabled: true
    displayName: 'Lab 1 - Build it (basic)'
    tracingConnectionName: 'lab1-tracing'
  }
  {
    name: 'lab2'
    enabled: true
    displayName: 'Lab 2 - Build it (advanced)'
    tracingConnectionName: 'lab2-tracing'
  }
  {
    name: 'lab3'
    enabled: true
    displayName: 'Lab 3 - Evaluate it'
    tracingConnectionName: 'lab3-tracing'
  }
  {
    name: 'lab4-dev'
    enabled: enableLab4
    displayName: 'Lab 4 - Deploy it (dev)'
    tracingConnectionName: 'lab4-dev-telemetry'
  }
  {
    name: 'lab4-prod'
    enabled: enableLab4
    displayName: 'Lab 4 - Deploy it (prod)'
    tracingConnectionName: 'lab4-prod-telemetry'
  }
  {
    name: 'lab5'
    enabled: enableLab5
    displayName: 'Lab 5 - Integrate it'
    tracingConnectionName: 'lab5-telemetry'
  }
  {
    name: 'lab6'
    enabled: true
    displayName: 'Lab 6 - Govern it'
    tracingConnectionName: 'lab6-tracing'
  }
]
var lab1 = 0
var lab2 = 1
var lab3 = 2
var lab4Dev = 3
var lab4Prod = 4
var lab5 = 5
var lab6 = 6
var mcpEnvironmentName = 'mcp-env-${uniqueString(resourceGroup().id)}'
var mcpAppName = 'mcp-time-${uniqueString(resourceGroup().id)}'
var legacySearchName = 'srch-${uniqueString(resourceGroup().id)}'
var eventSearchName = empty(eventId) ? legacySearchName : 'srch-${uniqueString(resourceGroup().id, eventId)}'
var selectedSearchName = !empty(preservedSearchServiceName)
  ? preservedSearchServiceName
  : contains(ownedSearchServiceNames, eventSearchName)
    ? eventSearchName
    : contains(ownedSearchServiceNames, legacySearchName)
      ? legacySearchName
      : eventSearchName
var searchName = contains(existingSearchServiceNames, selectedSearchName) && !contains(ownedSearchServiceNames, selectedSearchName)
  ? fail('The selected Search service name is already used by an unverified resource. No existing Search service was modified.')
  : selectedSearchName
var existingSearchSku = contains(existingSearchServiceSkus, searchName) ? existingSearchServiceSkus[searchName] : 'serverless'
var searchSku = contains(['basic', 'serverless'], existingSearchSku)
  ? existingSearchSku
  : fail('The existing bootcamp Search service has an unsupported SKU. An organizer must resolve it without an in-place serverless migration.')
var storageName = 'st${uniqueString(resourceGroup().id)}'
var logsName = 'log-${uniqueString(resourceGroup().id)}'
var insightsName = 'appi-${uniqueString(resourceGroup().id)}'
var lab5FunctionName = 'lab5-support-calls-${suffix}'
// Azure AI User is now displayed as Foundry User; the built-in role ID is unchanged.
var azureAiUserRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '53ca6127-db72-4b80-b1b0-d745d6d5456d')
var monitoringMetricsPublisherRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '3913510d-42f4-4e42-8a64-420c390055eb')
var monitoringReaderRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '43d0d8ad-25c7-4714-9337-8ba259a9fe05')
var searchServiceContributorRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7ca78c08-252a-4471-8644-bb5ff32d4ba0')
var searchIndexDataContributorRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '8ebe5a00-799e-43f5-93ac-243d3dce84a7')
var searchIndexDataReaderRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '1407120a-92aa-4202-b7e9-c0e197c71c8f')
var storageBlobDataContributorRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'ba92f5b4-2d11-453d-a403-e96b0029c9fe')
var storageBlobDataReaderRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
var provisionerIsParticipant = contains(map(participantObjectIds, participantId => toLower(participantId)), toLower(provisionerObjectId))

resource modelEligibilityPolicy 'Microsoft.Authorization/policyAssignments@2024-04-01' = {
  name: 'foundry-model-eligibility'
  properties: {
    displayName: 'Foundry model deployments should meet eligibility requirements'
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', '8791d062-ba96-4c34-b604-8538f7e30ca0')
    enforcementMode: 'Default'
    parameters: {
      effect: {
        value: 'Deny'
      }
      denyPreviewModels: {
        value: true
      }
      onlyAllowDirectFromAzure: {
        value: true
      }
    }
  }
  dependsOn: [
    judge
    lab5CopilotChat
  ]
}

resource approvedModelsPolicy 'Microsoft.Authorization/policyAssignments@2024-04-01' = {
  name: 'foundry-approved-models'
  properties: {
    displayName: 'Foundry model deployments should only use approved models'
    policyDefinitionId: tenantResourceId('Microsoft.Authorization/policyDefinitions', 'aafe3651-cb78-4f68-9f81-e7e41509110f')
    enforcementMode: 'Default'
    parameters: {
      effect: {
        value: 'Audit'
      }
      allowedPublishers: {
        value: [
          'OpenAI'
          'Mistral AI'
        ]
      }
      allowedAssetIds: {
        value: []
      }
    }
  }
  dependsOn: [
    judge
    lab5CopilotChat
  ]
}

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: accountName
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
    customSubDomainName: accountName
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
  }
}

// Projects are created one at a time because the provider rejects concurrent updates on the parent account.
@batchSize(1)
resource projects 'Microsoft.CognitiveServices/accounts/projects@2025-06-01' = [for lab in labProjects: if (lab.enabled) {
  parent: account
  name: lab.name
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: lab.displayName
    description: 'Participant project for ${lab.displayName}. All lab projects share the account model deployments.'
  }
}]

// Capacities come from lab-config.json; see labautomation/README.md for the TPM/RPM sizing.
resource chat 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: account
  name: models.chat.name
  sku: {
    name: models.chat.sku
    capacity: models.chat.capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: models.chat.model
      version: models.chat.version
    }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
  // The provider can reject concurrent project and model updates on the parent account.
  dependsOn: [
    projects
  ]
}

resource embedding 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: account
  name: models.embedding.name
  sku: {
    name: models.embedding.sku
    capacity: models.embedding.capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: models.embedding.model
      version: models.embedding.version
    }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
  dependsOn: [
    chat
  ]
}

resource judge 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: account
  name: models.judge.name
  sku: {
    name: models.judge.sku
    capacity: models.judge.capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: models.judge.model
      version: models.judge.version
    }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
  dependsOn: [
    embedding
  ]
}

resource lab5CopilotChat 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = if (enableLab5) {
  parent: account
  name: models.lab5CopilotChat.name
  sku: {
    name: models.lab5CopilotChat.sku
    capacity: models.lab5CopilotChat.capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: models.lab5CopilotChat.model
      version: models.lab5CopilotChat.version
    }
    versionUpgradeOption: 'NoAutoUpgrade'
  }
  dependsOn: [
    judge
  ]
}

resource provisionerFoundryAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!provisionerIsParticipant) {
  name: guid(account.id, provisionerObjectId, azureAiUserRoleId)
  scope: account
  properties: {
    roleDefinitionId: azureAiUserRoleId
    principalId: provisionerObjectId
  }
}

resource participantAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participantId in union(participantObjectIds, []): {
  name: guid(account.id, participantId, azureAiUserRoleId)
  scope: account
  properties: {
    roleDefinitionId: azureAiUserRoleId
    principalId: participantId
    principalType: 'User'
  }
}]

// Hosted agents and tools run as the project identity and call the account's model deployments.
resource projectFoundryAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (lab, i) in labProjects: if (lab.enabled) {
  name: guid(account.id, projects[i].id, azureAiUserRoleId)
  scope: account
  properties: {
    roleDefinitionId: azureAiUserRoleId
    principalId: projects[i]!.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

// New environments use consumption billing; existing Basic services cannot migrate in place.
resource search 'Microsoft.Search/searchServices@2026-11-01' = {
  name: searchName
  location: location
  tags: {
    'bootcamp-managed': 'foundry-bootcamp'
  }
  sku: {
    name: searchSku
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: union({
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
    semanticSearch: 'free'
  }, searchSku == 'basic' ? {
    replicaCount: 1
    partitionCount: 1
  } : {})
}

resource storage 'Microsoft.Storage/storageAccounts@2024-01-01' = {
  name: storageName
  location: location
  // MicroHack managed-tenant controls may otherwise disable the public endpoint.
  tags: union(contains(existingStorageAccountTags, storageName) ? existingStorageAccountTags[storageName] : {}, {
    SecurityControl: 'Ignore'
  })
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    accessTier: 'Hot'
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: 'Allow'
    }
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2024-01-01' = {
  parent: storage
  name: 'default'
}

resource baselineContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2024-01-01' = {
  parent: blobService
  name: 'shared-baseline'
  properties: {
    publicAccess: 'None'
  }
}

resource articlesContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2024-01-01' = {
  parent: blobService
  name: 'shared-articles'
  properties: {
    publicAccess: 'None'
  }
}

resource evalsContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2024-01-01' = {
  parent: blobService
  name: 'lab3-evaluation'
  properties: {
    publicAccess: 'None'
  }
}

// Lab 3 evaluation assets (dataset, File Search toolbox) live in the lab3 project.
resource evalsStorageConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = {
  parent: projects[lab3]
  name: 'bootcamp-evals-storage'
  properties: {
    category: 'AzureStorageAccount'
    target: 'https://${storage.name}.blob.core.windows.net'
    // Foundry datasets reject ProjectManagedIdentity storage connections; AAD stays keyless.
    authType: 'AAD'
    isSharedToAll: true
    metadata: {
      ApiType: 'Azure'
      ResourceId: storage.id
    }
  }
}

// The portal stages File Search and toolbox uploads in this account as the project identity, and lab5 skills write
// blobs through it, so every project needs write access (ResourceMsiTokenDoesntHavePermissionsOnStorage otherwise).
resource projectBlobContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (lab, i) in labProjects: if (lab.enabled) {
  name: guid(storage.id, projects[i].id, storageBlobDataContributorRoleId)
  scope: storage
  properties: {
    roleDefinitionId: storageBlobDataContributorRoleId
    principalId: projects[i]!.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: logsName
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    features: {
      disableLocalAuth: true
    }
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: insightsName
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logs.id
    DisableLocalAuth: false
  }
}

// The resource provider requires this routing metadata even with project-managed identity.
// The RP/SDK accept ProjectManagedIdentity, but the published 2025-06-01 Bicep types predate it.
resource tracingConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = [for (lab, i) in labProjects: if (lab.enabled) {
  parent: projects[i]
  name: lab.tracingConnectionName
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
}]

resource projectTraceIngestion 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (lab, i) in labProjects: if (lab.enabled) {
  name: guid(insights.id, projects[i].id, monitoringMetricsPublisherRoleId)
  scope: insights
  properties: {
    roleDefinitionId: monitoringMetricsPublisherRoleId
    principalId: projects[i]!.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource projectTraceReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (lab, i) in labProjects: if (lab.enabled) {
  name: guid(insights.id, projects[i].id, monitoringReaderRoleId)
  scope: insights
  properties: {
    roleDefinitionId: monitoringReaderRoleId
    principalId: projects[i]!.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

// Allow participants to publish telemetry for portal trace annotations (#81).
resource participantTraceIngestion 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participantId in union(participantObjectIds, []): {
  name: guid(insights.id, participantId, monitoringMetricsPublisherRoleId)
  scope: insights
  properties: {
    roleDefinitionId: monitoringMetricsPublisherRoleId
    principalId: participantId
    principalType: 'User'
  }
}]

// Participants build and query indexes and upload lab data with their own Entra identity.
resource participantSearchService 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participantId in union(participantObjectIds, []): {
  name: guid(search.id, participantId, searchServiceContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchServiceContributorRoleId
    principalId: participantId
    principalType: 'User'
  }
}]

resource participantSearchData 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participantId in union(participantObjectIds, []): {
  name: guid(search.id, participantId, searchIndexDataContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchIndexDataContributorRoleId
    principalId: participantId
    principalType: 'User'
  }
}]

resource participantBlobData 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participantId in union(participantObjectIds, []): {
  name: guid(storage.id, participantId, storageBlobDataContributorRoleId)
  scope: storage
  properties: {
    roleDefinitionId: storageBlobDataContributorRoleId
    principalId: participantId
    principalType: 'User'
  }
}]

resource provisionerSearchService 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!provisionerIsParticipant) {
  name: guid(search.id, provisionerObjectId, searchServiceContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchServiceContributorRoleId
    principalId: provisionerObjectId
  }
}

resource provisionerSearchData 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!provisionerIsParticipant) {
  name: guid(search.id, provisionerObjectId, searchIndexDataReaderRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchIndexDataReaderRoleId
    principalId: provisionerObjectId
  }
}

resource provisionerBlobData 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!provisionerIsParticipant) {
  name: guid(storage.id, provisionerObjectId, storageBlobDataContributorRoleId)
  scope: storage
  properties: {
    roleDefinitionId: storageBlobDataContributorRoleId
    principalId: provisionerObjectId
  }
}

// The Foundry AI Search tool authenticates keylessly with the account identity; project-scoped
// connections use the project identity. Both get the documented Search roles.
resource accountSearchService 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(search.id, account.id, searchServiceContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchServiceContributorRoleId
    principalId: account.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource accountSearchData 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(search.id, account.id, searchIndexDataContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchIndexDataContributorRoleId
    principalId: account.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Labs 1, 2 and 5 query and build Search indexes and knowledge bases through the project identity.
resource projectSearchService 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for i in [lab1, lab2, lab5]: if (labProjects[i].enabled) {
  name: guid(search.id, projects[i].id, searchServiceContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchServiceContributorRoleId
    principalId: projects[i]!.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource projectSearchData 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for i in [lab1, lab2, lab5]: if (labProjects[i].enabled) {
  name: guid(search.id, projects[i].id, searchIndexDataContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchIndexDataContributorRoleId
    principalId: projects[i]!.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

// Search indexers (#17) read the baseline container as the Search identity.
resource searchBlobReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, search.id, storageBlobDataReaderRoleId)
  scope: storage
  properties: {
    roleDefinitionId: storageBlobDataReaderRoleId
    principalId: search.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource searchConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-06-01' = [for i in [lab1, lab2]: {
  parent: projects[i]
  name: '${labProjects[i].name}-search'
  properties: {
    category: 'CognitiveSearch'
    target: 'https://${search.name}.search.windows.net'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    isSharedToAll: true
    metadata: {
      ApiType: 'Azure'
      ResourceId: search.id
    }
  }
}]

resource mcpEnvironment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: mcpEnvironmentName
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

resource mcpDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'bootcamp-mcp-logs'
  scope: mcpEnvironment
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

resource mcpApp 'Microsoft.App/containerApps@2025-01-01' = {
  name: mcpAppName
  location: location
  properties: {
    managedEnvironmentId: mcpEnvironment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8000
        transport: 'http'
        allowInsecure: false
      }
    }
    template: {
      containers: [
        {
          name: 'date-time'
          image: 'python:3.12.12-slim'
          command: [
            '/bin/sh'
            '-c'
          ]
          // Embed the packaged server so MicroHack needs no separate image build or registry.
          args: [
            'set -e\npip install --no-cache-dir --disable-pip-version-check -r /dev/stdin <<\'REQUIREMENTS\'\n${loadTextContent('mcp-time/requirements.txt')}\nREQUIREMENTS\nexec python -u -c "$MCP_SERVER_SOURCE"'
          ]
          env: [
            {
              name: 'MCP_SERVER_SOURCE'
              value: loadTextContent('mcp-time/server.py')
            }
          ]
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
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
      scale: {
        minReplicas: 0
        maxReplicas: 1
        rules: [
          {
            name: 'http'
            http: {
              metadata: {
                concurrentRequests: '10'
              }
            }
          }
        ]
      }
    }
  }
}

// Lab 1 adds this date-time tool to its agent.
resource mcpConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = {
  parent: projects[lab1]
  name: 'bootcamp-date-time'
  properties: {
    category: 'RemoteTool'
    authType: 'None'
    target: 'https://${mcpApp.properties.configuration.ingress.fqdn}/mcp'
    isSharedToAll: true
    metadata: {
      type: 'generic_mcp'
    }
  }
}

resource lab5Guardrail 'Microsoft.CognitiveServices/accounts/raiPolicies@2026-09-01' = if (enableLab5) {
  parent: account
  name: 'customer-support-guardrail'
  dependsOn: [lab5CopilotChat, lab5DateTimeConnection]
  tags: { 'bootcamp-component': 'lab5-guardrail' }
  properties: {
    basePolicyName: 'Microsoft.DefaultV2'
    mode: 'Blocking'
    contentFilters: [for name in loadJsonContent('lab5/pii-filter-names.json'): {
      name: name
      source: 'Completion'
      enabled: true
      blocking: true
      action: 'BLOCKING'
    }]
  }
}

resource lab5DateTimeConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-10-01-preview' = if (enableLab5) {
  parent: projects[lab5]
  name: 'lab5-bootcamp-date-time'
  properties: {
    category: 'RemoteTool'
    authType: 'None'
    target: mcpConnection.properties.target
    isSharedToAll: true
    metadata: { type: 'generic_mcp', bootcamp: 'foundry-bootcamp-lab5' }
  }
}

resource lab5Containers 'Microsoft.Storage/storageAccounts/blobServices/containers@2024-01-01' = [for name in [
  'lab5-knowledge-kb'
  'lab5-knowledge-policies'
  'lab5-call-records'
  'lab5-function-deployments'
  'lab5-evaluations'
]: if (enableLab5) {
  parent: blobService
  name: name
  properties: { publicAccess: 'None' }
}]

resource lab5TableService 'Microsoft.Storage/storageAccounts/tableServices@2024-01-01' = if (enableLab5) {
  parent: storage
  name: 'default'
}

resource lab5CallsTable 'Microsoft.Storage/storageAccounts/tableServices/tables@2024-01-01' = if (enableLab5) {
  parent: lab5TableService
  name: 'SupportCalls'
}

resource lab5Plan 'Microsoft.Web/serverfarms@2024-11-01' = if (enableLab5) {
  name: 'plan-lab5-support-calls-${suffix}'
  location: location
  kind: 'functionapp'
  sku: { name: 'FC1', tier: 'FlexConsumption' }
  properties: { reserved: true }
}

resource lab5Function 'Microsoft.Web/sites@2024-11-01' = if (enableLab5) {
  name: lab5FunctionName
  location: location
  kind: 'functionapp,linux'
  tags: union(contains(existingFunctionAppTags, lab5FunctionName) ? existingFunctionAppTags[lab5FunctionName] : {}, {
    'bootcamp-component': 'lab5-support-calls'
  })
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: lab5Plan.id
    httpsOnly: true
    publicNetworkAccess: 'Enabled'
    functionAppConfig: {
      runtime: { name: 'python', version: '3.13' }
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${storage.properties.primaryEndpoints.blob}lab5-function-deployments'
          authentication: { type: 'SystemAssignedIdentity' }
        }
      }
      scaleAndConcurrency: {
        maximumInstanceCount: 40
        instanceMemoryMB: 2048
        triggers: { http: { perInstanceConcurrency: 8 } }
      }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      appSettings: [
        { name: 'AzureWebJobsStorage__accountName', value: storage.name }
        { name: 'AzureWebJobsStorage__credential', value: 'managedidentity' }
        { name: 'SUPPORT_CALLS_TABLE_ENDPOINT', value: storage.properties.primaryEndpoints.table }
        { name: 'SUPPORT_CALLS_TABLE_NAME', value: 'SupportCalls' }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: insights.properties.ConnectionString }
        { name: 'APPLICATIONINSIGHTS_AUTHENTICATION_STRING', value: 'Authorization=AAD' }
      ]
    }
  }
  dependsOn: [lab5Containers, lab5CallsTable]
}

resource lab5FunctionHostAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for role in [
  'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
  '974c5e8b-45b9-4653-ba55-5f855dd0fb88'
]: if (enableLab5) {
  name: guid(storage.id, lab5Function.id, role)
  scope: storage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', role)
    principalId: lab5Function.identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource lab5FunctionTableAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableLab5) {
  name: guid(lab5CallsTable.id, lab5Function.id, '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
  scope: lab5CallsTable
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
    principalId: lab5Function.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource lab5ParticipantTableAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participantId in union(participantObjectIds, []): if (enableLab5) {
  name: guid(lab5CallsTable.id, participantId, '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
  scope: lab5CallsTable
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
    principalId: participantId
    principalType: 'User'
  }
}]

resource lab5FunctionTelemetryAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableLab5) {
  name: guid(insights.id, lab5Function.id, monitoringMetricsPublisherRoleId)
  scope: insights
  properties: {
    roleDefinitionId: monitoringMetricsPublisherRoleId
    principalId: lab5Function.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource lab5SearchModelAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableLab5) {
  name: guid(account.id, search.id, '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
  scope: account
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
    principalId: search.identity.principalId
    principalType: 'ServicePrincipal'
  }

}

resource lab5ProvisionerSearchData 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableLab5 && !provisionerIsParticipant) {
  name: guid(search.id, provisionerObjectId, searchIndexDataContributorRoleId)
  scope: search
  properties: {
    roleDefinitionId: searchIndexDataContributorRoleId
    principalId: provisionerObjectId
  }
}

resource lab5EvalsStorageConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-09-01' = if (enableLab5) {
  parent: projects[lab5]
  name: 'lab5-evals-storage'
  properties: {
    category: 'AzureStorageAccount'
    target: 'https://${storage.name}.blob.${environment().suffixes.storage}'
    authType: 'AAD'
    isSharedToAll: true
    metadata: {
      ApiType: 'Azure'
      ResourceId: storage.id
    }
  }
}

resource lab5KnowledgeConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2025-10-01-preview' = if (enableLab5) {
  parent: projects[lab5]
  name: 'lab5-support-knowledge'
  properties: {
    category: 'RemoteTool'
    #disable-next-line BCP036
    authType: 'ProjectManagedIdentity'
    audience: 'https://search.azure.com/'
    target: 'https://${search.name}.search.windows.net/knowledgebases/lab5-support-knowledge/mcp?api-version=2026-11-01-preview'
    isSharedToAll: true
    metadata: { ApiType: 'Azure', bootcamp: 'foundry-bootcamp-lab5' }
  }
}

var foundryApi = account.properties.endpoints['AI Foundry API']

output Lab1ProjectEndpoint string = uri(foundryApi, 'api/projects/${projects[lab1].name}')
output Lab1ProjectResourceId string = projects[lab1].id
output Lab2ProjectEndpoint string = uri(foundryApi, 'api/projects/${projects[lab2].name}')
output Lab2ProjectResourceId string = projects[lab2].id
output Lab3ProjectEndpoint string = uri(foundryApi, 'api/projects/${projects[lab3].name}')
output Lab3ProjectResourceId string = projects[lab3].id
output Lab4DevProjectEndpoint string = enableLab4 ? uri(foundryApi, 'api/projects/${labProjects[lab4Dev].name}') : ''
output Lab4DevProjectResourceId string = enableLab4 ? projects[lab4Dev].id : ''
output Lab4ProdProjectEndpoint string = enableLab4 ? uri(foundryApi, 'api/projects/${labProjects[lab4Prod].name}') : ''
output Lab4ProdProjectResourceId string = enableLab4 ? projects[lab4Prod].id : ''
output Lab5ProjectEndpoint string = enableLab5 ? uri(foundryApi, 'api/projects/${labProjects[lab5].name}') : ''
output Lab5ProjectResourceId string = enableLab5 ? projects[lab5].id : ''
output Lab5CopilotChatDeploymentName string = enableLab5 ? lab5CopilotChat!.name : ''
output Lab5FunctionAppName string = enableLab5 ? lab5Function!.name : ''
output Lab5FunctionAppResourceId string = enableLab5 ? lab5Function!.id : ''
output Lab5CallsMcpEndpoint string = enableLab5 ? 'https://${lab5Function!.properties.defaultHostName}/runtime/webhooks/mcp' : ''
output Lab5KnowledgeMcpEndpoint string = enableLab5 ? lab5KnowledgeConnection!.properties.target : ''
output Lab5GuardrailResourceId string = enableLab5 ? lab5Guardrail!.id : ''
output Lab6ProjectEndpoint string = uri(foundryApi, 'api/projects/${projects[lab6].name}')
output Lab6ProjectResourceId string = projects[lab6].id
output FoundryAccountName string = account.name
output StorageAccountResourceId string = storage.id
output ChatDeploymentName string = chat.name
output JudgeDeploymentName string = judge.name
output EmbeddingDeploymentName string = embedding.name
output McpServerUrl string = mcpConnection.properties.target
output McpConnectionName string = mcpConnection.name
output SearchEndpoint string = 'https://${search.name}.search.windows.net'
output StorageAccountName string = storage.name
output StorageBaselineContainerName string = baselineContainer.name
output StorageArticlesContainerName string = articlesContainer.name
output StorageEvalsContainerName string = evalsContainer.name
