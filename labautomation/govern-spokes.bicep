// Lab 06 (Govern it): the team spokes, deployed once per event by global-event-deploy.ps1 after the hub.
// Each spoke Foundry account hosts the Support and Engineering projects of up to twelve or so participants. Accounts
// deploy in parallel; the projects inside one account deploy one at a time.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

@description('Resource group of the governance hub.')
param hubResourceGroupName string

param gatewayName string
param gatewayId string
param gatewayUrl string
param gatewayLocation string

@description('Spoke Foundry account names. Bucket i of buckets lands in accountNames[i].')
param accountNames array

@description('Participants per account: arrays of { objectId, labUserName, projects: { <team>: <project name> } }.')
param buckets array

module accounts 'govern-spoke-account.bicep' = [for (accountName, i) in accountNames: {
  name: 'govern-spoke-account-${i}'
  params: {
    location: location
    accountName: accountName
    participants: buckets[i]
    hubResourceGroupName: hubResourceGroupName
    gatewayName: gatewayName
    gatewayId: gatewayId
    gatewayUrl: gatewayUrl
    gatewayLocation: gatewayLocation
  }
}]
