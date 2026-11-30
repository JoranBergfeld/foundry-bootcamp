// Lab 06 (Govern it): connects a participant's existing dev and prod projects to the governance hub of their
// subscription. provision-govern.ps1 deploys it from deploy-lab.ps1 after the Foundry core. It creates gateway
// connections in the participant's projects, and role assignments that let each project's managed identity call only
// its environment's aliases and MCP servers in the hub. It never creates or changes hub resources.
targetScope = 'resourceGroup'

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

// Every participant's deployment writes into the shared hub resource group, so the nested deployment names carry the
// participant resource group's hash.
module access 'govern-gateway-roles.bicep' = [for project in projects: {
  name: 'govern-access-${project.environmentId}-${uniqueString(resourceGroup().id)}'
  scope: resourceGroup(hubResourceGroupName)
  params: {
    gatewayName: gatewayName
    principalId: project.principalId
    aliasNames: settings[project.environmentId].aliases
    toolServerNames: settings[project.environmentId].toolServers
  }
}]
