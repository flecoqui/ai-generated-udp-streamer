# AKS Deployment Guide

This directory contains scripts and infrastructure definitions for deploying the UDP Tool benchmark environment to Azure Kubernetes Service (AKS).

## Overview

The deployment includes:

- **Azure Kubernetes Service (AKS)** - Managed Kubernetes cluster for running benchmark workloads
- **Azure Container Registry (ACR)** - Private container registry for storing Docker images
- **Azure Monitor Managed Prometheus** - Metrics collection and storage
- **Azure Managed Grafana** - Pre-configured monitoring dashboards

## Files

- `deploy-aks.sh` - Main deployment script
- `destroy-aks.sh` - Cleanup script for removing all resources
- `aks-infrastructure.bicep` - Infrastructure as Code (Bicep template)

## Prerequisites

1. **Azure CLI** - Install from https://docs.microsoft.com/cli/azure/install-azure-cli
2. **kubectl** - Install from https://kubernetes.io/docs/tasks/tools/
3. **Docker** - Install from https://docs.docker.com/get-docker/
4. **Azure Subscription** - Active Azure subscription with permissions to create resources

### Login to Azure

```bash
az login
az account set --subscription <your-subscription-id>
```

## Quick Start

### Deploy with Defaults

```bash
./scripts/deploy/deploy-aks.sh
```

This will deploy:
- Resource Group: `rg-udptool-benchmark`
- Location: `eastus`
- AKS Cluster: `aks-udptool` with 3 nodes (Standard_D4s_v3)
- ACR: `acrudptool<random>` (unique name generated)

### Deploy to Specific Region

```bash
./scripts/deploy/deploy-aks.sh \
  --location westus2 \
  --resource-group my-rg \
  --cluster my-aks-cluster
```

### Preview Deployment (Dry Run)

```bash
./scripts/deploy/deploy-aks.sh --dry-run
```

## Deployment Options

| Option | Description | Default |
|--------|-------------|---------|
| `--resource-group <name>` | Azure resource group name | `rg-udptool-benchmark` |
| `--cluster <name>` | AKS cluster name | `aks-udptool` |
| `--acr <name>` | ACR name (must be globally unique) | `acrudptool<random>` |
| `--location <region>` | Azure region | `eastus` |
| `--node-count <n>` | Number of AKS nodes | `3` |
| `--node-vm-size <size>` | VM size for nodes | `Standard_D4s_v3` |
| `--namespace <name>` | Kubernetes namespace | `udptool-benchmark` |
| `--skip-cluster` | Skip AKS creation (only setup namespace) | `false` |
| `--skip-build` | Skip building/pushing Docker images | `false` |
| `--dry-run` | Preview without deploying | `false` |
| `--help` | Show help message | - |

## Environment Variables

You can also set these via environment variables:

```bash
export RESOURCE_GROUP="my-rg"
export LOCATION="westus2"
export CLUSTER_NAME="my-aks"
export ACR_NAME="myacr12345"
export NODE_COUNT="5"
export NODE_VM_SIZE="Standard_D8s_v3"

./scripts/deploy/deploy-aks.sh
```

## What Gets Deployed

### Azure Resources

1. **Resource Group** - Container for all resources
2. **Azure Container Registry (ACR)**
   - SKU: Standard
   - Integrated with AKS via managed identity
   - Stores Docker images for all language implementations

3. **Log Analytics Workspace**
   - 30-day retention
   - Used by AKS for container logs

4. **Azure Monitor Workspace**
   - Stores Prometheus metrics
   - Integrated with Grafana

5. **AKS Cluster**
   - Kubernetes version: 1.28.5
   - Network plugin: Azure CNI
   - Auto-scaling enabled (min: 1, max: 2x node count)
   - RBAC enabled
   - Managed identity

6. **Data Collection Endpoint & Rules**
   - Prometheus metrics forwarding
   - Automatic metric collection from AKS

7. **Azure Managed Grafana**
   - SKU: Standard
   - Pre-integrated with Prometheus
   - Automatic Kubernetes dashboards

### Kubernetes Resources

1. **Namespace** - `udptool-benchmark` (default)
2. **ConfigMap** - Benchmark configuration (if exists)

## Deployment Artifacts

After deployment, configuration is saved to:

- `artifacts/deploy-aksment.json` - Full deployment output
- `artifacts/aks-config.env` - Environment variables for scripts

Example `aks-config.env`:
```bash
RESOURCE_GROUP=rg-udptool-benchmark
LOCATION=eastus
CLUSTER_NAME=aks-udptool
ACR_NAME=acrudptool12345678
ACR_LOGIN_SERVER=acrudptool12345678.azurecr.io
GRAFANA_ENDPOINT=https://grafana-aks-udptool-xyz.wus2.grafana.azure.com
GRAFANA_NAME=grafana-aks-udptool
NAMESPACE=udptool-benchmark
```

## Accessing Grafana

After deployment, the script displays the Grafana URL:

```bash
Grafana Dashboard:
  URL: https://grafana-aks-udptool-xyz.wus2.grafana.azure.com
```

### Steps to Access:

1. Navigate to the Grafana URL
2. Sign in with your Azure credentials
3. Navigate to Dashboards
4. Pre-configured Kubernetes monitoring dashboards are available

### Available Dashboards

Grafana includes pre-configured dashboards for:
- Kubernetes cluster overview
- Node metrics (CPU, memory, disk, network)
- Pod metrics and resource usage
- Workload performance
- Container insights

## Monitoring with Prometheus

Prometheus is automatically configured to collect metrics from:
- Kubernetes API server
- Node exporters
- kube-state-metrics
- Container metrics (cAdvisor)

Metrics are stored in Azure Monitor Workspace and queryable via Grafana.

## Building and Pushing Docker Images

By default, the script builds and pushes Docker images for all language implementations:

- `c` - C implementation
- `go` - Go implementation
- `rust` - Rust implementation
- `dotnet` - .NET implementation
- `python` - Python implementation
- `java` - Java implementation

Images are tagged as: `<acr-name>.azurecr.io/udptool-<lang>:latest`

To skip image building:
```bash
./scripts/deploy/deploy-aks.sh --skip-build
```

## Verifying Deployment

### Check Cluster Connection

```bash
kubectl get nodes
```

Expected output:
```
NAME                                STATUS   ROLES   AGE   VERSION
aks-agentpool-12345678-vmss000000   Ready    agent   5m    v1.28.5
aks-agentpool-12345678-vmss000001   Ready    agent   5m    v1.28.5
aks-agentpool-12345678-vmss000002   Ready    agent   5m    v1.28.5
```

### List Namespace

```bash
kubectl get namespaces
```

### View ACR Images

```bash
az acr repository list --name <acr-name> --output table
```

### Check Prometheus

```bash
az monitor account show \
  --resource-group <resource-group> \
  --name mon-<cluster-name>
```

## Running Benchmarks

After deployment, run benchmarks using:

```bash
scripts/run/k8s-benchmark.sh --language all
```

Or for specific language:

```bash
scripts/run/k8s-benchmark.sh --language python
```

## Troubleshooting

### Deployment Fails

Check deployment status:
```bash
az deployment group list \
  --resource-group <resource-group> \
  --output table
```

View deployment errors:
```bash
az deployment group show \
  --resource-group <resource-group> \
  --name <deployment-name>
```

### Cannot Connect to Cluster

Re-fetch credentials:
```bash
az aks get-credentials \
  --resource-group <resource-group> \
  --name <cluster-name> \
  --overwrite-existing
```

### ACR Login Issues

Login manually:
```bash
az acr login --name <acr-name>
```

### Missing jq Command

Install jq for JSON parsing:
```bash
# Ubuntu/Debian
sudo apt-get install jq

# macOS
brew install jq
```

## Cost Considerations

Estimated monthly costs (eastus, Standard_D4s_v3):

- AKS: ~$500/month (3 nodes)
- ACR: ~$5/month (Standard tier)
- Log Analytics: ~$10-50/month (depends on data)
- Managed Grafana: ~$100/month (Standard)
- Managed Prometheus: ~$20-50/month (depends on metrics)

**Total: ~$635-705/month**

To minimize costs:
- Reduce node count: `--node-count 1`
- Use smaller VMs: `--node-vm-size Standard_D2s_v3`
- Delete resources when not in use: `./destroy-aks.sh`

## Cleanup

To delete all deployed resources:

```bash
./scripts/deploy/destroy-aks.sh --resource-group <resource-group>
```

This will delete:
- AKS cluster
- ACR and all images
- Grafana instance
- Prometheus workspace
- Log Analytics workspace
- Resource group (if empty)

## Advanced Configuration

### Custom Kubernetes Version

Edit `aks-infrastructure.bicep`:
```bicep
param kubernetesVersion string = '1.29.0'
```

### Enable Zone Redundancy

Edit `aks-infrastructure.bicep`:
```bicep
availabilityZones: ['1', '2', '3']
```

### Custom Grafana Admin Access

Edit `aks-infrastructure.bicep`:
```bicep
param grafanaAdminGroupObjectIds array = ['<object-id-1>', '<object-id-2>']
```

## Integration with CI/CD

The deployment script can be used in CI/CD pipelines:

```yaml
# GitHub Actions example
- name: Deploy AKS
  run: |
    ./scripts/deploy/deploy-aks.sh \
      --resource-group "${{ secrets.AZURE_RG }}" \
      --cluster "aks-ci-${{ github.run_number }}" \
      --skip-build
  env:
    ARM_CLIENT_ID: ${{ secrets.AZURE_CLIENT_ID }}
    ARM_CLIENT_SECRET: ${{ secrets.AZURE_CLIENT_SECRET }}
    ARM_TENANT_ID: ${{ secrets.AZURE_TENANT_ID }}
    ARM_SUBSCRIPTION_ID: ${{ secrets.AZURE_SUBSCRIPTION_ID }}
```

## References

- [AKS Documentation](https://docs.microsoft.com/azure/aks/)
- [Azure Monitor Managed Prometheus](https://docs.microsoft.com/azure/azure-monitor/essentials/prometheus-metrics-overview)
- [Azure Managed Grafana](https://docs.microsoft.com/azure/managed-grafana/)
- [Azure Container Registry](https://docs.microsoft.com/azure/container-registry/)
- [Bicep Documentation](https://docs.microsoft.com/azure/azure-resource-manager/bicep/)
