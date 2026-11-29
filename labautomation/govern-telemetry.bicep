// The gateway's OpenTelemetry exporter to the hub's Application Insights, as the AI Gateway portal's
// Configure telemetry wizard creates it. global-event-deploy.ps1 deploys it once the component reports its OTLP
// endpoints and the gateway can publish to the managed Data Collection Rule; Bicep can do neither itself.
targetScope = 'resourceGroup'

param gatewayName string
param metricsEndpoint string
param logsEndpoint string
param tracesEndpoint string

#disable-next-line BCP081
resource gateway 'Microsoft.ApiManagement/aigateways@2026-11-01' existing = {
  name: gatewayName
}

#disable-next-line BCP081
resource workspace 'Microsoft.ApiManagement/aigateways/workspaces@2026-11-01' existing = {
  parent: gateway
  name: 'default'
}

#disable-next-line BCP081
resource exporter 'Microsoft.ApiManagement/aigateways/workspaces/telemetryExporters@2026-11-01' = {
  parent: workspace
  name: 'appinsights'
  properties: {
    telemetryExporterType: 'OpenTelemetry'
    // Prompts and tool payloads stay out of telemetry: they can contain the personal data this lab protects.
    payloadCapture: false
    openTelemetry: {
      metricsEndpoint: {
        url: metricsEndpoint
      }
      logsEndpoint: {
        url: logsEndpoint
      }
      tracesEndpoint: {
        url: tracesEndpoint
      }
    }
    authentication: {
      managedIdentity: {
        resource: 'https://monitor.azure.com'
      }
    }
    // The portal's recommended token claims, so usage and estimated cost show per caller identity.
    telemetry: {
      attributes: [
        {
          source: {
            kind: 'claims'
            value: 'tid'
          }
          signals: [
            'logs'
            'traces'
            'metrics'
          ]
        }
        {
          source: {
            kind: 'claims'
            value: 'oid'
          }
          signals: [
            'logs'
            'traces'
            'metrics'
          ]
        }
        {
          source: {
            kind: 'claims'
            value: 'appid'
          }
          signals: [
            'logs'
            'traces'
          ]
        }
        {
          source: {
            kind: 'claims'
            value: 'azp'
          }
          signals: [
            'logs'
            'traces'
          ]
        }
      ]
    }
  }
}
