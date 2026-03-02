# Grafana Dashboard Setup for Chain Benchmark

This directory contains Grafana dashboard configurations for monitoring the UDP chain benchmark in AKS.

## Prerequisites

The AKS cluster deployed via `scripts/deploy/aks-infrastructure.bicep` includes:
- ✅ **Azure Managed Grafana** - Automatically provisioned
- ✅ **Azure Monitor managed Prometheus** - Integrated with Grafana
- ✅ **Data Collection Rules** - Configured for AKS metrics

### Get Grafana URL and Access

```bash
# Get Grafana endpoint from deployment outputs
GRAFANA_ENDPOINT=$(az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --query properties.endpoint -o tsv)

echo "Grafana URL: ${GRAFANA_ENDPOINT}"

# Open in browser (Azure AD authentication required)
"$BROWSER" "${GRAFANA_ENDPOINT}"
```

### Grant Yourself Grafana Admin Access

```bash
# Get your Azure AD user object ID
USER_ID=$(az ad signed-in-user show --query id -o tsv)

# Get Grafana resource ID
GRAFANA_ID=$(az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --query id -o tsv)

# Assign Grafana Admin role
az role assignment create \
  --assignee "${USER_ID}" \
  --role "Grafana Admin" \
  --scope "${GRAFANA_ID}"
```

### Verify Prometheus Integration

The Bicep deployment automatically creates:
- Azure Monitor Workspace for Prometheus metrics
- Data Collection Endpoint (DCE)
- Data Collection Rule (DCR) associated with AKS
- Grafana integration with Prometheus workspace

Verify the integration:
```bash
# List all monitoring resources
az resource list \
  --resource-group <your-resource-group> \
  --query "[?contains(type, 'Microsoft.Insights')].{Name:name,Type:type,Location:location}" \
  -o table

# Check data collection rule (using generic resource command)
az resource show \
  --resource-group <your-resource-group> \
  --name dcr-aks-udptool \
  --resource-type "Microsoft.Insights/dataCollectionRules" \
  --query "{Name:name,Location:location,Streams:properties.dataFlows[0].streams}" \
  -o json

# Verify Grafana can access Prometheus
az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --query properties.grafanaIntegrations
```

## Installation

### Import Dashboard to Azure Managed Grafana

**Method 1: Via Grafana UI (Recommended)**

1. Open your Grafana instance:
   ```bash
   GRAFANA_ENDPOINT=$(az grafana show \
     --resource-group <your-resource-group> \
     --name grafana-aks-udptool \
     --query properties.endpoint -o tsv)
   
   "$BROWSER" "${GRAFANA_ENDPOINT}"
   ```

2. Navigate to **Dashboards → Import** (+ icon → Import)

3. Click **Upload JSON file** and select `dashboards/chain-benchmark.json`

4. Select the Prometheus datasource:
   - The Azure Monitor managed Prometheus datasource is automatically configured
   - Name: `Managed_Prometheus_<workspace-id>`
   - Select this as the datasource for the dashboard

5. Click **Import**

**Method 2: Via Azure CLI (Automated)**

```bash
# Set variables
RESOURCE_GROUP="<your-resource-group>"
GRAFANA_NAME="grafana-aks-udptool"
DASHBOARD_FILE="dashboards/chain-benchmark.json"

# Create dashboard via API
GRAFANA_ENDPOINT=$(az grafana show \
  --resource-group "${RESOURCE_GROUP}" \
  --name "${GRAFANA_NAME}" \
  --query properties.endpoint -o tsv)

# Get API key (requires Grafana Admin role)
API_KEY=$(az grafana api-key create \
  --resource-group "${RESOURCE_GROUP}" \
  --name "${GRAFANA_NAME}" \
  --key "chain-benchmark-import" \
  --role Admin \
  --time-to-live 1h \
  --query key -o tsv)

# Import dashboard
curl -X POST "${GRAFANA_ENDPOINT}/api/dashboards/db" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d @"${DASHBOARD_FILE}"

# Clean up API key
az grafana api-key delete \
  --resource-group "${RESOURCE_GROUP}" \
  --name "${GRAFANA_NAME}" \
  --key "chain-benchmark-import"
```

**Method 3: Terraform/Bicep Provisioning**

Add to your Bicep deployment (future enhancement):

```bicep
// Grafana Dashboard deployment (requires Grafana provider)
resource chainBenchmarkDashboard 'Microsoft.Dashboard/grafana/dashboards@2023-09-01' = {
  parent: grafana
  name: 'udp-chain-benchmark'
  properties: {
    dashboard: loadJsonContent('../../grafana/dashboards/chain-benchmark.json')
  }
}
```

**Note**: Azure Managed Grafana uses Azure Monitor managed Prometheus as the datasource, which is automatically configured during infrastructure deployment. No manual datasource configuration is needed.

## Dashboard Panels

The chain benchmark dashboard includes 7 panels:

1. **Chain Router Memory Usage** (Time Series)
   - Tracks memory consumption (MB) for all 8 pods
   - Shows min/max/avg in legend
   - 1-second refresh interval

2. **Chain Router CPU Usage** (Time Series)
   - CPU utilization (%) for all pods
   - Rate calculation over 1-minute window
   - Yellow threshold at 50%, red at 80%

3. **Packet Loss %** (Gauge)
   - Calculated as `(1 - receiver_bytes / sender_bytes) * 100`
   - Green: <1%, Yellow: 1-5%, Red: >5%

4. **Chain Efficiency %** (Gauge)
   - Percentage of bytes successfully delivered end-to-end
   - Green: >95%, Yellow: 90-95%, Red: <90%

5. **Receiver Throughput** (Gauge)
   - Current bitrate at receiver (bps)
   - Target: ~1 Mbps (1,000,000 bps)

6. **Active Pods** (Stat)
   - Count of running chain benchmark pods
   - Should show 8 during active test

7. **Network Throughput (RX/TX)** (Time Series)
   - Network bytes/sec for all pods
   - TX shown as negative (mirrored) for clarity
   - Helps identify bottlenecks in specific routers

## Troubleshooting

### Dashboard shows "No Data"

```bash
# List all data collection resources
az resource list \
  --resource-group <your-resource-group> \
  --resource-type "Microsoft.Insights/dataCollectionRules" \
  --query "[].{Name:name,Location:location}" -o table

# Check data collection rule details
az resource show \
  --resource-group <your-resource-group> \
  --name dcr-aks-udptool \
  --resource-type "Microsoft.Insights/dataCollectionRules" \
  --query "properties.dataFlows[0].streams" -o tsv

# Check if AKS metrics are being collected
az monitor metrics list \
  --resource $(az aks show -g <your-resource-group> -n aks-udptool --query id -o tsv) \
  --metric "node_cpu_usage_percentage"

# Verify chain benchmark pods are running
kubectl get pods -n udptool-benchmark -l test-run=chain-load --show-labels

# Check if pods have required labels for Prometheus scraping
kubectl get pods -n udptool-benchmark -o jsonpath='{.items[*].metadata.labels}' | jq .
```

### Metrics delayed or missing

```bash
# Check data collection endpoint status
az monitor data-collection-endpoint show \
  --resource-group <your-resource-group> \
  --name dce-aks-udptool

# Verify Prometheus workspace is receiving data
az monitor account show \
  --resource-group <your-resource-group> \
  --name mon-aks-udptool

# Check AKS addon profile for Azure Monitor
az aks show \
  --resource-group <your-resource-group> \
  --name aks-udptool \
  --query "azureMonitorProfile.metrics.enabled" -o tsv
```

### Cannot access Grafana UI

```bash
# Verify Grafana is provisioned
az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool

# Check your role assignments
az role assignment list \
  --scope $(az grafana show -g <your-resource-group> -n grafana-aks-udptool --query id -o tsv) \
  --assignee $(az ad signed-in-user show --query id -o tsv)

# Verify public network access is enabled
az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --query properties.publicNetworkAccess -o tsv
```

### Prometheus datasource connection failed

Azure Managed Grafana automatically connects to Azure Monitor managed Prometheus. If connection fails:

```bash
# Verify Grafana integration with Prometheus workspace
az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --query "properties.grafanaIntegrations.azureMonitorWorkspaceIntegrations" -o json

# Check Monitoring Reader role assignment
az role assignment list \
  --scope $(az monitor account show -g <your-resource-group> -n mon-aks-udptool --query id -o tsv) \
  --query "[?principalType=='ServicePrincipal'].{Role:roleDefinitionName,Principal:principalId}" -o table

# Test Prometheus query directly
MON_WORKSPACE_ID=$(az monitor account show -g <your-resource-group> -n mon-aks-udptool --query id -o tsv)
az rest --method POST \
  --url "${MON_WORKSPACE_ID}/query" \
  --body '{"query":"up","start":"2025-01-01T00:00:00Z","end":"2025-01-01T01:00:00Z"}' \
  --api-version 2023-04-03
```

## Usage During Benchmark

1. Start the chain benchmark:
   ```bash
   cd /workspaces/ai-generated-udp-streamer
   scripts/test/test-aks-chain-load.sh
   ```

2. Open Azure Managed Grafana dashboard:
   ```bash
   GRAFANA_ENDPOINT=$(az grafana show \
     --resource-group <your-resource-group> \
     --name grafana-aks-udptool \
     --query properties.endpoint -o tsv)
   
   "$BROWSER" "${GRAFANA_ENDPOINT}"
   ```

3. Navigate to **Dashboards → UDP Chain Benchmark - AKS**

4. Monitor real-time metrics:
   - Memory spikes (should stay <20 MB per router)
   - CPU usage (expect <10% for most routers)
   - Packet loss (target: <1%)
   - Chain efficiency (target: >95%)
   - Network throughput consistency

5. Use time range selector to focus on specific periods:
   - Last 5 minutes (initial warm-up)
   - Last 15 minutes (steady state)
   - Full 32 minutes (complete benchmark with buffers)

6. Export panel data:
   - Click panel title → Inspect → Data
   - Download as CSV for offline analysis

**Note**: Azure Monitor managed Prometheus collects metrics at 60-second intervals by default. For higher resolution (1-second intervals), the benchmark script also creates local CSV files in `artifacts/aks-chain-load-test/`.

## Advanced Queries

Access **Explore** view in Azure Managed Grafana for custom PromQL queries:

**Note**: Azure Monitor managed Prometheus uses slightly different metric names. Common prefixes:
- `container_*` → Standard container metrics from cAdvisor
- `kube_*` → Kubernetes state metrics
- `node_*` → Node-level metrics

```promql
# Average memory per router language (Azure Monitor format)
avg by (pod) (container_memory_working_set_bytes{namespace="udptool-benchmark",pod=~"udp-chain-.*"}) / 1024 / 1024

# CPU usage ranking
topk(3, rate(container_cpu_usage_seconds_total{namespace="udptool-benchmark"}[5m]) * 100)

# Network throughput per pod
rate(container_network_receive_bytes_total{namespace="udptool-benchmark",pod=~"udp-chain-.*"}[1m])

# Pod status
kube_pod_status_phase{namespace="udptool-benchmark",pod=~"udp-chain-.*"}

# Container restarts (should be 0)
rate(kube_pod_container_status_restarts_total{namespace="udptool-benchmark"}[5m])
```

### Query from Azure CLI

```bash
# Get Monitor Workspace ID
MON_WORKSPACE=$(az monitor account show \
  --resource-group <your-resource-group> \
  --name mon-aks-udptool \
  --query id -o tsv)

# Query Prometheus metrics
az rest --method POST \
  --url "${MON_WORKSPACE}/query" \
  --body '{
    "query": "container_memory_working_set_bytes{namespace=\"udptool-benchmark\"}",
    "start": "2025-11-21T00:00:00Z",
    "end": "2025-11-21T01:00:00Z",
    "step": "60s"
  }' \
  --api-version 2023-04-03 \
  | jq .
```

## Integration with CI/CD

### Export Dashboard Snapshots

```bash
# Get Grafana API endpoint
GRAFANA_ENDPOINT=$(az grafana show \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --query properties.endpoint -o tsv)

# Create temporary API key
API_KEY=$(az grafana api-key create \
  --resource-group <your-resource-group> \
  --name grafana-aks-udptool \
  --key "snapshot-export-$(date +%s)" \
  --role Viewer \
  --time-to-live 1h \
  --query key -o tsv)

# Create snapshot
SNAPSHOT_URL=$(curl -X POST "${GRAFANA_ENDPOINT}/api/snapshots" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Chain Benchmark Run '$(date +%Y-%m-%d)'",
    "expires": 86400,
    "dashboard": {
      "id": null,
      "uid": "udp-chain-benchmark"
    }
  }' | jq -r .url)

echo "Snapshot URL: ${SNAPSHOT_URL}"
```

### Automated Alerting

Create alert rules in Azure Monitor for chain benchmark metrics:

```bash
# Create action group for notifications
az monitor action-group create \
  --resource-group <your-resource-group> \
  --name "chain-benchmark-alerts" \
  --short-name "ChainAlert" \
  --email-receiver name=admin email=admin@example.com

# Create alert for high packet loss
az monitor metrics alert create \
  --resource-group <your-resource-group> \
  --name "chain-high-packet-loss" \
  --scopes $(az aks show -g <your-resource-group> -n aks-udptool --query id -o tsv) \
  --condition "avg container_network_transmit_packets_dropped_total > 100" \
  --window-size 5m \
  --evaluation-frequency 1m \
  --action "chain-benchmark-alerts"
```

## References

- [Azure Managed Grafana Documentation](https://learn.microsoft.com/en-us/azure/managed-grafana/)
- [Azure Monitor managed Prometheus](https://learn.microsoft.com/en-us/azure/azure-monitor/essentials/prometheus-metrics-overview)
- [Data Collection Rules for AKS](https://learn.microsoft.com/en-us/azure/azure-monitor/containers/kubernetes-monitoring-enable)
- [Grafana Dashboard JSON Model](https://grafana.com/docs/grafana/latest/dashboards/json-model/)
- [PromQL Query Language](https://prometheus.io/docs/prometheus/latest/querying/basics/)
- [AKS Monitoring Best Practices](https://learn.microsoft.com/en-us/azure/aks/monitor-aks)

## Infrastructure Deployment

The Grafana instance is deployed via Bicep template. To redeploy or update:

```bash
# Deploy AKS infrastructure with Grafana
az deployment group create \
  --resource-group <your-resource-group> \
  --template-file scripts/deploy/aks-infrastructure.bicep \
  --parameters \
    clusterName=aks-udptool \
    nodeCount=3 \
    enablePrometheus=true \
    enableGrafana=true

# Get deployment outputs
az deployment group show \
  --resource-group <your-resource-group> \
  --name aks-infrastructure \
  --query properties.outputs
```

Key infrastructure components:
- **Azure Managed Grafana**: Fully managed Grafana service
- **Azure Monitor Workspace**: Prometheus-compatible metric storage
- **Data Collection Endpoint**: Ingests metrics from AKS
- **Data Collection Rule**: Defines which metrics to collect
- **Role Assignments**: Grafana has Monitoring Reader access to Prometheus and AKS
