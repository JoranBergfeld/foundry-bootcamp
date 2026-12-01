// Lab 06 (Govern it): connects a participant's existing dev and prod projects to the event's governance hub, which is
// usually in another subscription. provision-govern.ps1 deploys it into the participant's resource group from
// deploy-lab.ps1 after the Foundry core. It creates gateway connections in the participant's projects, and, in the hub's
// subscription, role assignments that let each project's managed identity call only its environment's aliases and MCP
// servers. It never creates or changes hub resources.
targetScope = 'resourceGroup'

param hubSubscriptionId string
param hubResourceGroupName string
param gatewayName string
param gatewayId string
param gatewayUrl string
param gatewayLocation string

@description('Projects to connect: { environmentId (dev or prod), accountName, projectName, principalId }.')
param projects array

var catalog = loadJsonContent('govern-catalog.json')
var settings = toObject(catalog.environments, item => item.id)

module connections 'govern-project-connections.bicep' = [for project in projects: {
  name: 'govern-connections-${project.environmentId}'
  params: {
    accountName: project.accountName
    projectName: project.projectName
    environmentId: project.environmentId
    gatewayName: gatewayName
    gatewayId: gatewayId
    gatewayUrl: gatewayUrl
    gatewayLocation: gatewayLocation
  }
}]

// Every participant's deployment writes into the event's hub resource group, so the nested deployment names carry the
// hash of the participant's resource group, which includes its subscription.
module access 'govern-gateway-roles.bicep' = [for project in projects: {
  name: 'govern-access-${project.environmentId}-${uniqueString(resourceGroup().id)}'
  scope: resourceGroup(hubSubscriptionId, hubResourceGroupName)
  params: {
    gatewayName: gatewayName
    principalId: project.principalId
    aliasNames: settings[project.environmentId].aliases
    toolServerNames: settings[project.environmentId].toolServers
  }
}]
