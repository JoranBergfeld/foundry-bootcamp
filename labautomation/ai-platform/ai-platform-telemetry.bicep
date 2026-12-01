// The gateway's OpenTelemetry exporter to the platform's Application Insights: metrics, logs and traces, which fill
// the AI Gateway portal's Monitoring pages. deploy-ai-platform.ps1 deploys it once the component reports its OTLP
// endpoints and the gateway may publish to the component's managed data collection rule.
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

var claims = [
  {
    value: 'tid'
    signals: ['logs', 'traces', 'metrics']
  }
  {
    value: 'oid'
    signals: ['logs', 'traces', 'metrics']
  }
  {
    value: 'appid'
    signals: ['logs', 'traces']
  }
  {
    value: 'azp'
    signals: ['logs', 'traces']
  }
]

#disable-next-line BCP081
resource exporter 'Microsoft.ApiManagement/aigateways/workspaces/telemetryExporters@2026-11-01' = {
  parent: workspace
  name: 'appinsights'
  properties: {
    telemetryExporterType: 'OpenTelemetry'
    // Prompts and tool payloads stay out of telemetry.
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
    // Caller claims, so usage and cost show per team identity.
    telemetry: {
      attributes: map(claims, claim => {
        source: {
          kind: 'claims'
          value: claim.value
        }
        signals: claim.signals
      })
    }
  }
}
