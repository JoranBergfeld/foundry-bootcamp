// One spoke Foundry account with no model deployments, and the team projects of its participants.
targetScope = 'resourceGroup'

param location string
param accountName string
param participants array
param hubResourceGroupName string
param gatewayName string
param gatewayId string
param gatewayUrl string
param gatewayLocation string

var catalog = loadJsonContent('govern-catalog.json')
var readerRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'acdd72a7-3385-48ef-bd42-f606fba81ae7')
var projects = flatten(map(participants, participant => map(catalog.teams, team => {
  objectId: participant.objectId
  labUserName: participant.labUserName
  teamId: team.id
  name: participant.projects[team.id]
})))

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

// Microsoft's documented developer mapping: Reader on the Foundry resource, Foundry User on the project.
// Reader shows the account's project list, never another project's agents or data.
resource participantReaders 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for participant in participants: {
  name: guid(account.id, participant.objectId, readerRoleId)
  scope: account
  properties: {
    roleDefinitionId: readerRoleId
    principalId: participant.objectId
    principalType: 'User'
  }
}]

// Concurrent child operations on one account can conflict, so its projects deploy one at a time.
@batchSize(1)
module teamProjects 'govern-spoke-project.bicep' = [for project in projects: {
  name: 'govern-${project.name}'
  params: {
    location: location
    accountName: account.name
    projectName: project.name
    teamId: project.teamId
    participantObjectId: project.objectId
    labUserName: project.labUserName
    hubResourceGroupName: hubResourceGroupName
    gatewayName: gatewayName
    gatewayId: gatewayId
    gatewayUrl: gatewayUrl
    gatewayLocation: gatewayLocation
  }
}]
