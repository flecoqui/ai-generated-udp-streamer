// AKS Infrastructure with ACR, Prometheus, and Grafana
// This Bicep template deploys:
// - Azure Container Registry (ACR)
// - Azure Kubernetes Service (AKS) with ACR integration
// - Azure Monitor managed Prometheus
// - Azure Managed Grafana for monitoring

@description('Name of the AKS cluster')
param clusterName string = 'aks-udptool'

@description('Name of the Azure Container Registry')
param acrName string = 'acrudptool${uniqueString(resourceGroup().id)}'

@description('Azure region for all resources')
param location string = resourceGroup().location

@description('Number of nodes in the AKS cluster')
@minValue(1)
@maxValue(10)
param nodeCount int = 3

@description('VM size for AKS nodes')
param nodeVmSize string = 'Standard_D4s_v3'

@description('Kubernetes version')
param kubernetesVersion string = '1.33.5'

@description('Enable Azure Monitor managed Prometheus')
param enablePrometheus bool = true

@description('Enable Azure Managed Grafana')
param enableGrafana bool = true

// Azure Container Registry
resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: acrName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    adminUserEnabled: false
    publicNetworkAccess: 'Enabled'
    zoneRedundancy: 'Disabled'
  }
}

// Log Analytics Workspace for AKS
resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: 'log-${clusterName}'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
  }
}

// Azure Monitor Workspace for Prometheus
resource monitorWorkspace 'Microsoft.Monitor/accounts@2023-04-03' = if (enablePrometheus) {
  name: 'mon-${clusterName}'
  location: location
  properties: {}
}

// AKS Cluster
resource aksCluster 'Microsoft.ContainerService/managedClusters@2024-01-01' = {
  name: clusterName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    kubernetesVersion: kubernetesVersion
    dnsPrefix: '${clusterName}-dns'
    enableRBAC: true
    
    agentPoolProfiles: [
      {
        name: 'agentpool'
        count: nodeCount
        vmSize: nodeVmSize
        osType: 'Linux'
        mode: 'System'
        enableAutoScaling: true
        minCount: 1
        maxCount: nodeCount * 2
        type: 'VirtualMachineScaleSets'
        availabilityZones: []
      }
    ]
    
    networkProfile: {
      networkPlugin: 'azure'
      networkPolicy: 'azure'
      serviceCidr: '10.0.0.0/16'
      dnsServiceIP: '10.0.0.10'
      loadBalancerSku: 'standard'
    }
    
    addonProfiles: {
      omsagent: {
        enabled: true
        config: {
          logAnalyticsWorkspaceResourceID: logAnalyticsWorkspace.id
        }
      }
      azurepolicy: {
        enabled: false
      }
    }
    
    azureMonitorProfile: enablePrometheus ? {
      metrics: {
        enabled: true
        kubeStateMetrics: {
          metricLabelsAllowlist: ''
          metricAnnotationsAllowList: ''
        }
      }
    } : null
  }
}

// Role assignment for AKS to pull from ACR
resource acrPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(acr.id, aksCluster.id, 'acrpull')
  scope: acr
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d') // AcrPull role
    principalId: aksCluster.properties.identityProfile.kubeletidentity.objectId
    principalType: 'ServicePrincipal'
  }
}

// Data Collection Endpoint for Prometheus
resource dataCollectionEndpoint 'Microsoft.Insights/dataCollectionEndpoints@2022-06-01' = if (enablePrometheus) {
  name: 'dce-${clusterName}'
  location: location
  kind: 'Linux'
  properties: {
    networkAcls: {
      publicNetworkAccess: 'Enabled'
    }
  }
}

// Data Collection Rule for Prometheus metrics
resource dataCollectionRule 'Microsoft.Insights/dataCollectionRules@2022-06-01' = if (enablePrometheus) {
  name: 'dcr-${clusterName}'
  location: location
  kind: 'Linux'
  properties: {
    dataCollectionEndpointId: enablePrometheus ? dataCollectionEndpoint.id : null
    dataSources: {
      prometheusForwarder: [
        {
          name: 'PrometheusDataSource'
          streams: [
            'Microsoft-PrometheusMetrics'
          ]
          labelIncludeFilter: {}
        }
      ]
    }
    destinations: {
      monitoringAccounts: [
        {
          accountResourceId: enablePrometheus ? monitorWorkspace.id : null
          name: 'MonitoringAccount'
        }
      ]
    }
    dataFlows: [
      {
        streams: [
          'Microsoft-PrometheusMetrics'
        ]
        destinations: [
          'MonitoringAccount'
        ]
      }
    ]
  }
}

// Data Collection Rule Association for AKS
resource dataCollectionRuleAssociation 'Microsoft.Insights/dataCollectionRuleAssociations@2022-06-01' = if (enablePrometheus) {
  name: 'dcra-${clusterName}'
  scope: aksCluster
  properties: {
    dataCollectionRuleId: enablePrometheus ? dataCollectionRule.id : null
    description: 'Association of data collection rule for AKS cluster'
  }
}

// Azure Managed Grafana
resource grafana 'Microsoft.Dashboard/grafana@2023-09-01' = if (enableGrafana) {
  name: 'grafana-${clusterName}'
  location: location
  sku: {
    name: 'Standard'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    zoneRedundancy: 'Disabled'
    publicNetworkAccess: 'Enabled'
    apiKey: 'Enabled'
    deterministicOutboundIP: 'Disabled'
    grafanaIntegrations: {
      azureMonitorWorkspaceIntegrations: enablePrometheus ? [
        {
          azureMonitorWorkspaceResourceId: monitorWorkspace.id
        }
      ] : []
    }
  }
}

// Grant Grafana monitoring reader role on Monitor Workspace
#disable-next-line BCP318
resource grafanaMonitoringRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableGrafana && enablePrometheus) {
  name: guid(monitorWorkspace.id, grafana.id, 'monitoring')
  scope: monitorWorkspace
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b0d8363b-8ddd-447d-831f-62ca05bff136') // Monitoring Reader
    principalId: grafana.?identity.principalId!
    principalType: 'ServicePrincipal'
  }
}

// Grant Grafana monitoring reader role on AKS
#disable-next-line BCP318
resource grafanaAksRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableGrafana) {
  name: guid(aksCluster.id, grafana.id, 'monitoring')
  scope: aksCluster
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b0d8363b-8ddd-447d-831f-62ca05bff136') // Monitoring Reader
    principalId: grafana.?identity.principalId!
    principalType: 'ServicePrincipal'
  }
}

// Outputs
output aksClusterName string = aksCluster.name
output aksClusterId string = aksCluster.id
output aksFqdn string = aksCluster.properties.fqdn
output acrName string = acr.name
output acrLoginServer string = acr.properties.loginServer
output logAnalyticsWorkspaceId string = logAnalyticsWorkspace.id
output monitorWorkspaceId string = enablePrometheus ? monitorWorkspace.id : ''
output grafanaId string = enableGrafana ? grafana.id : ''
output grafanaEndpoint string = enableGrafana ? 'https://${grafana.name}.${location}.grafana.azure.com' : ''
output grafanaName string = enableGrafana ? grafana.name : ''
