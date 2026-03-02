# AKS Deployment - Implementation Summary

## Overview

Successfully updated the AKS deployment infrastructure to include:
- ✅ Azure Kubernetes Service (AKS) cluster
- ✅ Azure Container Registry (ACR) with AKS integration
- ✅ Azure Monitor Managed Prometheus for metrics
- ✅ Azure Managed Grafana for monitoring dashboards

## Files Created/Updated

### 1. `/scripts/deploy/deploy-aks.sh` (Updated)
**Purpose**: Main deployment orchestration script

**Key Features**:
- Bicep-based infrastructure deployment
- ACR integration with automated image building and pushing
- Prometheus and Grafana setup
- Comprehensive error handling and dry-run mode
- Configuration persistence to `artifacts/aks-config.env`

**Usage**:
```bash
# Deploy with defaults
./scripts/deploy/deploy-aks.sh

# Custom deployment
./scripts/deploy/deploy-aks.sh \
  --resource-group my-rg \
  --cluster my-aks \
  --location westus2 \
  --node-count 5

# Preview without deploying
./scripts/deploy/deploy-aks.sh --dry-run
```

### 2. `/scripts/deploy/aks-infrastructure.bicep` (New)
**Purpose**: Infrastructure as Code definition

**Resources Deployed**:
1. **Azure Container Registry (ACR)**
   - SKU: Standard
   - Admin user disabled (uses managed identity)
   - Integrated with AKS via role assignment

2. **Log Analytics Workspace**
   - 30-day retention
   - Container insights enabled

3. **Azure Monitor Workspace**
   - Prometheus metrics storage
   - Data collection endpoints and rules

4. **AKS Cluster**
   - Kubernetes 1.28.5
   - Azure CNI networking
   - Auto-scaling enabled (1 to 2x node count)
   - System-assigned managed identity
   - RBAC enabled

5. **Azure Managed Grafana**
   - SKU: Standard
   - Integrated with Prometheus
   - Automatic Kubernetes dashboards
   - Monitoring reader roles for AKS and Prometheus

**Parameters**:
- `clusterName`: AKS cluster name (default: aks-udptool)
- `acrName`: ACR name (default: acrudptool + unique suffix)
- `location`: Azure region (default: resource group location)
- `nodeCount`: Number of nodes (default: 3)
- `nodeVmSize`: VM size (default: Standard_D4s_v3)
- `kubernetesVersion`: K8s version (default: 1.28.5)
- `enablePrometheus`: Enable Prometheus (default: true)
- `enableGrafana`: Enable Grafana (default: true)

**Outputs**:
- `aksClusterName`: AKS cluster name
- `aksClusterId`: AKS resource ID
- `aksFqdn`: AKS FQDN
- `acrName`: ACR name
- `acrLoginServer`: ACR login server URL
- `logAnalyticsWorkspaceId`: Log Analytics workspace ID
- `monitorWorkspaceId`: Prometheus workspace ID
- `grafanaId`: Grafana resource ID
- `grafanaEndpoint`: Grafana dashboard URL
- `grafanaName`: Grafana instance name

### 3. `/scripts/deploy/README.md` (New)
**Purpose**: Comprehensive deployment documentation

**Sections**:
- Quick start guide
- Detailed option reference
- Architecture overview
- Grafana access instructions
- Monitoring configuration
- Troubleshooting guide
- Cost estimates
- CI/CD integration examples

## Architecture

```
┌─────────────────────────────────────────────────────┐
│                  Azure Subscription                  │
│                                                       │
│  ┌────────────────────────────────────────────────┐ │
│  │         Resource Group (rg-udptool-benchmark)   │ │
│  │                                                  │ │
│  │  ┌──────────────────────┐                       │ │
│  │  │ Azure Container      │                       │ │
│  │  │ Registry (ACR)       │                       │ │
│  │  │ - udptool-c:latest   │                       │ │
│  │  │ - udptool-go:latest  │                       │ │
│  │  │ - udptool-rust:latest│                       │ │
│  │  │ - udptool-dotnet:... │                       │ │
│  │  │ - udptool-python:... │                       │ │
│  │  │ - udptool-java:...   │                       │ │
│  │  └──────────┬───────────┘                       │ │
│  │             │ Pull Images                        │ │
│  │             ▼                                    │ │
│  │  ┌──────────────────────┐                       │ │
│  │  │ AKS Cluster          │                       │ │
│  │  │ ┌──────────────────┐ │                       │ │
│  │  │ │ Node Pool        │ │                       │ │
│  │  │ │ - 3 nodes        │ │                       │ │
│  │  │ │ - D4s_v3 VMs     │ │                       │ │
│  │  │ │ - Auto-scaling   │ │                       │ │
│  │  │ └──────────────────┘ │                       │ │
│  │  │ ┌──────────────────┐ │                       │ │
│  │  │ │ Namespace:       │ │                       │ │
│  │  │ │ udptool-benchmark│ │                       │ │
│  │  │ │ - Jobs           │ │                       │ │
│  │  │ │ - ConfigMaps     │ │                       │ │
│  │  │ └──────────────────┘ │                       │ │
│  │  └──────────┬───────────┘                       │ │
│  │             │ Metrics                            │ │
│  │             ▼                                    │ │
│  │  ┌──────────────────────┐                       │ │
│  │  │ Azure Monitor        │                       │ │
│  │  │ Workspace (Prometheus│                       │ │
│  │  │ - Metrics collection │                       │ │
│  │  │ - Time series DB     │                       │ │
│  │  └──────────┬───────────┘                       │ │
│  │             │ Query                              │ │
│  │             ▼                                    │ │
│  │  ┌──────────────────────┐                       │ │
│  │  │ Azure Managed Grafana│                       │ │
│  │  │ - Dashboards         │                       │ │
│  │  │ - Visualizations     │                       │ │
│  │  │ - Alerts (optional)  │                       │ │
│  │  └──────────────────────┘                       │ │
│  │                                                  │ │
│  │  ┌──────────────────────┐                       │ │
│  │  │ Log Analytics        │                       │ │
│  │  │ Workspace            │                       │ │
│  │  │ - Container logs     │                       │ │
│  │  │ - Audit logs         │                       │ │
│  │  └──────────────────────┘                       │ │
│  └──────────────────────────────────────────────────┘ │
└───────────────────────────────────────────────────────┘
```

## Monitoring Features

### Prometheus Metrics
Automatically collected metrics include:
- Node CPU, memory, disk, network
- Pod CPU, memory, network
- Container resource usage
- Kubernetes API metrics
- kube-state-metrics (deployments, pods, nodes, etc.)

### Grafana Dashboards
Pre-configured dashboards for:
- Kubernetes cluster overview
- Node performance
- Pod resource usage
- Namespace metrics
- Workload performance
- Storage metrics

### Access Grafana
1. Deploy the infrastructure
2. Get Grafana URL from deployment output or `artifacts/aks-config.env`
3. Navigate to URL (e.g., `https://grafana-aks-udptool-xyz.eastus.grafana.azure.com`)
4. Sign in with Azure credentials
5. Browse pre-configured dashboards

## Deployment Workflow

```
┌─────────────────────┐
│ Start Deployment    │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Check Prerequisites │
│ - Azure CLI         │
│ - kubectl           │
│ - Docker            │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Create Resource     │
│ Group               │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Deploy Bicep        │
│ Template            │
│ - ACR               │
│ - AKS               │
│ - Log Analytics     │
│ - Prometheus        │
│ - Grafana           │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Get AKS Credentials │
│ (kubeconfig)        │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Build & Push Images │
│ - C                 │
│ - Go                │
│ - Rust              │
│ - .NET              │
│ - Python            │
│ - Java              │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Setup Kubernetes    │
│ - Create namespace  │
│ - Apply ConfigMaps  │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Display Grafana     │
│ Access Info         │
└──────────┬──────────┘
           ▼
┌─────────────────────┐
│ Show Next Steps     │
└─────────────────────┘
```

## Configuration Persistence

After deployment, configuration is saved to `artifacts/aks-config.env`:

```bash
RESOURCE_GROUP=rg-udptool-benchmark
LOCATION=eastus
CLUSTER_NAME=aks-udptool
ACR_NAME=acrudptool12345678
ACR_LOGIN_SERVER=acrudptool12345678.azurecr.io
GRAFANA_ENDPOINT=https://grafana-aks-udptool-xyz.eastus.grafana.azure.com
GRAFANA_NAME=grafana-aks-udptool
NAMESPACE=udptool-benchmark
```

This configuration can be sourced by other scripts:
```bash
source artifacts/aks-config.env
kubectl get pods -n $NAMESPACE
```

## Cost Estimates

Monthly costs (East US region, default configuration):

| Resource | Details | Est. Cost/Month |
|----------|---------|-----------------|
| AKS Cluster | 3 x Standard_D4s_v3 nodes | ~$500 |
| Azure Container Registry | Standard tier | ~$5 |
| Log Analytics Workspace | ~10 GB/month | ~$30 |
| Azure Monitor (Prometheus) | Metrics ingestion | ~$30 |
| Azure Managed Grafana | Standard tier | ~$100 |
| **Total** | | **~$665** |

To reduce costs:
- Use `--node-count 1` for testing
- Use `--node-vm-size Standard_D2s_v3` for smaller VMs
- Delete resources when not in use with `destroy-aks.sh`

## Verification Commands

```bash
# Check cluster
kubectl get nodes

# Check namespace
kubectl get all -n udptool-benchmark

# List ACR images
az acr repository list --name <acr-name> --output table

# View Grafana
echo "Grafana: $(grep GRAFANA_ENDPOINT artifacts/aks-config.env | cut -d= -f2)"

# Check deployment
az deployment group list \
  --resource-group rg-udptool-benchmark \
  --output table
```

## Integration with Benchmarks

After deployment, run benchmarks with:

```bash
# All languages
scripts/run/k8s-benchmark.sh --language all

# Specific language
scripts/run/k8s-benchmark.sh --language python

# Monitor in Grafana while running
```

## Next Steps

1. ✅ Review deployment configuration
2. ✅ Access Grafana dashboard
3. ✅ Run initial benchmarks
4. ✅ Configure custom dashboards (optional)
5. ✅ Set up alerts (optional)
6. ✅ Integrate with CI/CD (optional)

## Cleanup

When finished, destroy all resources:

```bash
./scripts/deploy/destroy-aks.sh --resource-group rg-udptool-benchmark
```

This will delete:
- AKS cluster
- ACR and all images
- Grafana instance
- Prometheus workspace
- Log Analytics workspace
- Resource group (if no other resources)

## References

- [Bicep Template](./aks-infrastructure.bicep)
- [Deployment Script](./deploy-aks.sh)
- [Detailed Documentation](./README.md)
- [Azure AKS Docs](https://docs.microsoft.com/azure/aks/)
- [Azure Managed Prometheus](https://docs.microsoft.com/azure/azure-monitor/essentials/prometheus-metrics-overview)
- [Azure Managed Grafana](https://docs.microsoft.com/azure/managed-grafana/)
