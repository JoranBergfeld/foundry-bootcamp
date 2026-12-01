// Deployed into a participant's resource group by connect-ai-platform.ps1. Its only resources are role assignments
// in the AI platform's resource group, usually in another subscription, that let the participant project's managed
// identity call the gateway's aliases and tool servers. It never creates or changes platform resources.
targetScope = 'resourceGroup'

param platformSubscriptionId string
param platformResourceGroupName string
param gatewayName string
param principalId string

module access 'ai-platform-access.bicep' = {
  // Every participant writes into the same platform resource group, so the name carries this resource group's hash.
  name: 'ai-platform-access-${uniqueString(resourceGroup().id)}'
  scope: resourceGroup(platformSubscriptionId, platformResourceGroupName)
  params: {
    gatewayName: gatewayName
    principalId: principalId
  }
}
