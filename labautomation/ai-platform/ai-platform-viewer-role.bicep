// A read-only Foundry data-plane role for the AI platform. Built-in Foundry roles all include inference or write data
// actions, and ARM Reader shows no project contents, so participants get this role to browse models, connections,
// agents and evaluations without being able to call models or change anything.
targetScope = 'subscription'

param resourceGroupName string

var scope = '${subscription().id}/resourceGroups/${resourceGroupName}'

resource viewer 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(scope, 'ai-platform-foundry-viewer')
  properties: {
    // Role names are unique per tenant, so the name carries the subscription.
    roleName: 'AI Platform Foundry Viewer (${subscription().subscriptionId})'
    description: 'Read-only view of the AI platform Foundry: models, connections, agents and evaluations. No inference, no writes, no secrets.'
    type: 'CustomRole'
    assignableScopes: [
      scope
    ]
    permissions: [
      {
        actions: [
          'Microsoft.CognitiveServices/*/read'
          'Microsoft.Authorization/*/read'
          'Microsoft.Insights/metrics/read'
          'Microsoft.Insights/metricdefinitions/read'
          'Microsoft.Insights/diagnosticSettings/read'
          'Microsoft.Resources/subscriptions/resourceGroups/read'
        ]
        notActions: []
        dataActions: [
          'Microsoft.CognitiveServices/accounts/AIServices/*/read'
        ]
        // Stored responses can contain other callers' content.
        notDataActions: [
          'Microsoft.CognitiveServices/accounts/AIServices/responses/read'
        ]
      }
    ]
  }
}

output roleDefinitionId string = viewer.id
