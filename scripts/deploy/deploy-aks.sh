#!/usr/bin/env bash
# AKS Deployment Script - Deploys AKS with ACR, Prometheus, and Grafana
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: deploy-aks.sh [OPTIONS]

Deploys Azure Kubernetes Service (AKS) cluster with:
  - Azure Container Registry (ACR) with AKS integration
  - Managed Prometheus for metrics collection
  - Managed Grafana for monitoring dashboards

Options:
  --resource-group <name>   Azure resource group (default: rg-udptool-benchmark)
  --cluster <name>          AKS cluster name (default: aks-udptool)
  --acr <name>              ACR name (default: acrudptool<random>)
  --location <name>         Azure region (default: eastus)
  --node-count <n>          Number of nodes (default: 3)
  --node-vm-size <size>     VM size for nodes (default: Standard_D4s_v3)
  --namespace <name>        Kubernetes namespace for workloads (default: udptool-benchmark)
  --skip-cluster            Skip AKS provisioning; only ensure namespace and config map
  --dry-run                 Show what would be deployed without deploying
  --help                    Show this message and exit

Environment Variables:
  RESOURCE_GROUP            Override default resource group
  CLUSTER_NAME              Override default cluster name
  ACR_NAME                  Override default ACR name
  LOCATION                  Override default location
  NODE_COUNT                Override default node count
  NODE_VM_SIZE              Override default VM size

Examples:
  # Deploy with defaults
  ./deploy-aks.sh

  # Deploy to specific region with custom names
  ./deploy-aks.sh --location westus2 --cluster my-aks --resource-group my-rg

  # Preview deployment
  ./deploy-aks.sh --dry-run
EOF
}

log() {
  printf '\033[0;32m[INFO]\033[0m %s\n' "$*" >&2
}

warn() {
  printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2
}

die() {
  printf '\033[0;31m[ERROR]\033[0m %s\n' "$*" >&2
  exit 1
}

step() {
  printf '\033[0;34m[STEP]\033[0m %s\n' "$*" >&2
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
artifacts_dir="${repo_root}/artifacts"
mkdir -p "$artifacts_dir"

if [ -f "${artifacts_dir}/aks-config.env" ]; then
    source "${artifacts_dir}/aks-config.env"
fi

resource_group="${RESOURCE_GROUP:-rg-udptool-benchmark}"
cluster_name="${CLUSTER_NAME:-aks-udptool}"
acr_name="${ACR_NAME:-acrudptool$(openssl rand -hex 4 2>/dev/null || echo $(date +%s))}"
location="${LOCATION:-eastus}"
node_count="${NODE_COUNT:-3}"
node_vm_size="${NODE_VM_SIZE:-Standard_D4s_v3}"
namespace="udptool-benchmark"
skip_cluster=false
dry_run=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --resource-group)
      shift || die "--resource-group requires a value"
      resource_group="$1"
      ;;
    --cluster)
      shift || die "--cluster requires a value"
      cluster_name="$1"
      ;;
    --acr)
      shift || die "--acr requires a value"
      acr_name="$1"
      ;;
    --location)
      shift || die "--location requires a value"
      location="$1"
      ;;
    --node-count)
      shift || die "--node-count requires a value"
      node_count="$1"
      ;;
    --node-vm-size)
      shift || die "--node-vm-size requires a value"
      node_vm_size="$1"
      ;;
    --namespace)
      shift || die "--namespace requires a value"
      namespace="$1"
      ;;
    --skip-cluster)
      skip_cluster=true
      ;;
    --dry-run)
      dry_run=true
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1"
      ;;
  esac
  shift || true
done



# Display deployment configuration
show_configuration() {
    step "Deployment Configuration"
    echo "================================"
    echo "Resource Group:    ${resource_group}"
    echo "Location:          ${location}"
    echo "AKS Cluster:       ${cluster_name}"
    echo "ACR Name:          ${acr_name}"
    echo "Node Count:        ${node_count}"
    echo "Node VM Size:      ${node_vm_size}"
    echo "Namespace:         ${namespace}"
    echo "Skip Cluster:      ${skip_cluster}"
    echo "Dry Run:           ${dry_run}"
    echo "================================"
    echo ""
}

# Check prerequisites
check_prerequisites() {
    step "Checking prerequisites..."
    
    local missing=()
    
    if ! command -v az >/dev/null 2>&1; then
        missing+=("azure-cli")
    fi
    
    if ! command -v kubectl >/dev/null 2>&1; then
        missing+=("kubectl")
    fi
    
    if [[ ${#missing[@]} -gt 0 ]]; then
        die "Missing required tools: ${missing[*]}"
    fi
    
    # Check Azure CLI login
    if ! az account show >/dev/null 2>&1; then
        die "Not logged in to Azure. Please run: az login"
    fi
    
    log "All prerequisites satisfied"
}

# Create or update resource group
create_resource_group() {
    step "Creating resource group '${resource_group}' in '${location}'..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would create resource group"
        return 0
    fi
    
    if az group create \
        --name "${resource_group}" \
        --location "${location}" \
        --output none; then
        log "Resource group created/updated successfully"
    else
        die "Failed to create resource group"
    fi
}

# Deploy infrastructure using Bicep
deploy_infrastructure() {
    step "Deploying AKS and ACR infrastructure using Bicep..."
    log "Registering Microsoft.OperationsManagement"
    az provider register --namespace Microsoft.OperationsManagement
    local bicep_file="${repo_root}/scripts/deploy/aks-infrastructure.bicep"
    local deployment_name="udptool-deployment-$(date +%Y%m%d-%H%M%S)"
    
    if [[ ! -f "$bicep_file" ]]; then
        die "Bicep file not found: $bicep_file"
    fi
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would deploy infrastructure using Bicep"
        log "[DRY RUN] Deployment: ${deployment_name}"
        return 0
    fi
    
    log "Starting deployment '${deployment_name}'..."
    
    local output_file="${artifacts_dir}/deploy-aksment.json"
    
    if az deployment group create \
        --name "${deployment_name}" \
        --resource-group "${resource_group}" \
        --template-file "${bicep_file}" \
        --parameters \
            clusterName="${cluster_name}" \
            acrName="${acr_name}" \
            location="${location}" \
            nodeCount="${node_count}" \
            nodeVmSize="${node_vm_size}" \
        --output json > "$output_file"; then
        
        log "Infrastructure deployed successfully"
        
        # Extract and display outputs
        local acr_login_server=$(jq -r '.properties.outputs.acrLoginServer.value' "$output_file" 2>/dev/null || echo "")
        local grafana_endpoint=$(jq -r '.properties.outputs.grafanaEndpoint.value' "$output_file" 2>/dev/null || echo "")
        local grafana_name=$(jq -r '.properties.outputs.grafanaName.value' "$output_file" 2>/dev/null || echo "")
        
        log "ACR Login Server: ${acr_login_server}"
        if [[ -n "$grafana_endpoint" && "$grafana_endpoint" != "null" ]]; then
            log "Grafana Endpoint: ${grafana_endpoint}"
        fi
        
        # Save configuration
        cat > "${artifacts_dir}/aks-config.env" <<EOF
RESOURCE_GROUP=${resource_group}
LOCATION=${location}
CLUSTER_NAME=${cluster_name}
ACR_NAME=${acr_name}
ACR_LOGIN_SERVER=${acr_login_server}
GRAFANA_ENDPOINT=${grafana_endpoint}
GRAFANA_NAME=${grafana_name}
NAMESPACE=${namespace}
EOF
        
        log "Configuration saved to artifacts/aks-config.env"
    else
        die "Infrastructure deployment failed"
    fi
}

# Get AKS credentials
get_aks_credentials() {
    step "Getting AKS cluster credentials..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would get AKS credentials"
        return 0
    fi
    
    if az aks get-credentials \
        --resource-group "${resource_group}" \
        --name "${cluster_name}" \
        --overwrite-existing \
        --output none; then
        log "AKS credentials configured successfully"
        
        # Test connection
        if kubectl cluster-info >/dev/null 2>&1; then
            log "Successfully connected to AKS cluster"
            kubectl get nodes
        else
            warn "Could not connect to cluster, but credentials are configured"
        fi
    else
        die "Failed to get AKS credentials"
    fi
}

# Setup Kubernetes namespace and config
setup_kubernetes() {
    step "Setting up Kubernetes namespace and configuration..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would setup Kubernetes namespace"
        return 0
    fi
    
    if ! kubectl get namespace "$namespace" >/dev/null 2>&1; then
        log "Creating namespace ${namespace}"
        kubectl create namespace "$namespace"
    else
        log "Namespace ${namespace} already exists"
    fi
    
    # Apply benchmark config map if it exists
    local configmap_file="${repo_root}/k8s/config/benchmark-configmap.yaml"
    if [[ -f "$configmap_file" ]]; then
        log "Applying benchmark config map"
        
        # Simple template replacement for namespace
        sed "s/__NAMESPACE__/${namespace}/g" "$configmap_file" | kubectl apply -f -
    else
        warn "Config map file not found: ${configmap_file}"
    fi
    
    log "Kubernetes setup complete"
}

# Display Grafana access information
show_grafana_info() {
    step "Grafana Dashboard Information"
    
    if [[ -f "${artifacts_dir}/deploy-aksment.json" ]]; then
        local grafana_endpoint=$(jq -r '.properties.outputs.grafanaEndpoint.value' "${artifacts_dir}/deploy-aksment.json" 2>/dev/null || echo "")
        local grafana_name=$(jq -r '.properties.outputs.grafanaName.value' "${artifacts_dir}/deploy-aksment.json" 2>/dev/null || echo "")
        
        if [[ -n "$grafana_endpoint" && "$grafana_endpoint" != "null" ]]; then
            echo ""
            echo "Grafana Dashboard:"
            echo "  URL: ${grafana_endpoint}"
            echo "  Name: ${grafana_name}"
            echo ""
            echo "To access Grafana:"
            echo "  1. Navigate to: ${grafana_endpoint}"
            echo "  2. Sign in with your Azure credentials"
            echo "  3. Pre-configured dashboards for Kubernetes are available"
            echo ""
            echo "Note: Prometheus metrics are automatically collected from AKS"
            echo "      and integrated with Grafana for monitoring."
            echo ""
        else
            warn "Grafana endpoint not found in deployment outputs"
        fi
    fi
}

# Display next steps
show_next_steps() {
    step "Deployment Complete!"
    echo ""
    echo "Next Steps:"
    echo "==========="
    echo ""
    echo "1. Verify cluster connection:"
    echo "   kubectl get nodes"
    echo ""
    echo "2. View deployment configuration:"
    echo "   cat artifacts/aks-config.env"
    echo ""
    echo "3. List pods in namespace:"
    echo "   kubectl get pods -n ${namespace}"
    echo ""
    echo "4. Build and push Docker images:"
    echo "   scripts/build/build-aks.sh"
    echo ""
    echo "5. Run benchmarks:"
    echo "   scripts/test/test-aks-send-recv.sh --language all"
    echo ""
    echo "6. List deployed resources:"
    echo "   az resource list --resource-group ${resource_group} --output table"
    echo ""
    echo "7. To destroy the deployment:"
    echo "   scripts/deploy/destroy-aks.sh --resource-group ${resource_group}"
    echo ""
}

# Main deployment workflow
main() {
    log "AKS Deployment Script"
    log "===================="
    echo ""
    
    show_configuration
    
    check_prerequisites
    
    if [[ "$skip_cluster" == false ]]; then
        create_resource_group
        deploy_infrastructure
        get_aks_credentials
    else
        log "Skipping cluster deployment (--skip-cluster flag set)"
        
        # Still need credentials if cluster exists
        if az aks show --resource-group "${resource_group}" --name "${cluster_name}" >/dev/null 2>&1; then
            get_aks_credentials
        else
            warn "Cluster does not exist and --skip-cluster is set"
        fi
    fi
    
    setup_kubernetes
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Deployment preview complete"
        exit 0
    fi
    
    show_grafana_info
    show_next_steps
    
    log "Deployment completed successfully!"
}

main "$@"

