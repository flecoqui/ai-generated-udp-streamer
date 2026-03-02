#!/usr/bin/env bash
# AKS Destroy Script - Removes AKS infrastructure
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: destroy-aks.sh [OPTIONS]

Destroys Azure Kubernetes Service (AKS) infrastructure including:
  - AKS cluster
  - Azure Container Registry (ACR) and all images
  - Managed Prometheus workspace
  - Managed Grafana instance
  - Log Analytics workspace
  - Resource group (optional)

Options:
  --config <file>           Config file with AKS/ACR details (default: artifacts/aks-config.env)
  --resource-group <name>   Azure resource group (overrides config file)
  --keep-resource-group     Keep the resource group after deleting resources
  --force                   Skip confirmation prompt
  --dry-run                 Show what would be deleted without deleting
  --help                    Show this message and exit

Environment Variables:
  RESOURCE_GROUP            Override resource group

Examples:
  # Destroy using config file
  ./destroy-aks.sh

  # Destroy specific resource group
  ./destroy-aks.sh --resource-group my-rg

  # Keep resource group
  ./destroy-aks.sh --keep-resource-group

  # Skip confirmation
  ./destroy-aks.sh --force

  # Preview what would be deleted
  ./destroy-aks.sh --dry-run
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
config_file="${repo_root}/artifacts/aks-config.env"
resource_group="${RESOURCE_GROUP:-}"
keep_resource_group=false
force=false
dry_run=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)
      shift || die "--config requires a value"
      config_file="$1"
      ;;
    --resource-group)
      shift || die "--resource-group requires a value"
      resource_group="$1"
      ;;
    --keep-resource-group)
      keep_resource_group=true
      ;;
    --force)
      force=true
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

# Load configuration from file if it exists
if [[ -f "$config_file" ]]; then
    log "Loading configuration from: ${config_file}"
    source "$config_file"
    
    # Use value from config file if not overridden
    resource_group="${resource_group:-${RESOURCE_GROUP:-}}"
else
    warn "Config file not found: ${config_file}"
    if [[ -z "$resource_group" ]]; then
        die "Config file not found and --resource-group not provided"
    fi
fi

# Validate required values
if [[ -z "$resource_group" ]]; then
    die "Resource group not specified. Use --resource-group or set RESOURCE_GROUP in config file"
fi

# Display configuration
show_configuration() {
    step "Destroy Configuration"
    echo "================================"
    echo "Config File:       ${config_file}"
    echo "Resource Group:    ${resource_group}"
    echo "Keep RG:           ${keep_resource_group}"
    echo "Force:             ${force}"
    echo "Dry Run:           ${dry_run}"
    echo "================================"
    echo ""
}

# Check prerequisites
check_prerequisites() {
    step "Checking prerequisites..."
    
    if ! command -v az >/dev/null 2>&1; then
        die "Azure CLI (az) not found"
    fi
    
    # Check Azure CLI login
    if ! az account show >/dev/null 2>&1; then
        die "Not logged in to Azure. Please run: az login"
    fi
    
    log "All prerequisites satisfied"
}

# List resources to be deleted
list_resources() {
    step "Resources in '${resource_group}'..."
    
    if ! az group show --name "${resource_group}" >/dev/null 2>&1; then
        warn "Resource group '${resource_group}' does not exist"
        return 1
    fi
    
    echo ""
    echo "Resources to be deleted:"
    echo "================================"
    
    if az resource list --resource-group "${resource_group}" --output table; then
        echo ""
        
        # Count resources
        local resource_count=$(az resource list --resource-group "${resource_group}" --query "length(@)" --output tsv)
        echo "Total resources: ${resource_count}"
    else
        warn "Could not list resources in resource group"
    fi
    
    echo ""
}

# Confirm deletion
confirm_deletion() {
    if [[ "$force" == true ]]; then
        log "Force flag set, skipping confirmation"
        return 0
    fi
    
    if [[ "$dry_run" == true ]]; then
        log "Dry run mode, skipping confirmation"
        return 0
    fi
    
    echo ""
    warn "This will permanently delete all resources in '${resource_group}'"
    if [[ "$keep_resource_group" == false ]]; then
        warn "The resource group itself will also be deleted"
    fi
    echo ""
    
    read -p "Are you sure you want to continue? (yes/no): " -r
    echo ""
    
    if [[ ! $REPLY =~ ^[Yy][Ee][Ss]$ ]]; then
        log "Deletion cancelled"
        exit 0
    fi
}

# Delete AKS cluster
delete_aks_cluster() {
    local cluster_name="${CLUSTER_NAME:-}"
    
    if [[ -z "$cluster_name" ]]; then
        warn "AKS cluster name not found in config, will be deleted with resource group"
        return 0
    fi
    
    step "Deleting AKS cluster '${cluster_name}'..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would delete AKS cluster: ${cluster_name}"
        return 0
    fi
    
    if az aks show --resource-group "${resource_group}" --name "${cluster_name}" >/dev/null 2>&1; then
        log "Deleting AKS cluster..."
        if az aks delete \
            --resource-group "${resource_group}" \
            --name "${cluster_name}" \
            --yes \
            --no-wait; then
            log "AKS cluster deletion initiated"
        else
            warn "Failed to delete AKS cluster, continuing..."
        fi
    else
        log "AKS cluster not found, skipping"
    fi
}

# Delete ACR
delete_acr() {
    local acr_name="${ACR_NAME:-}"
    
    if [[ -z "$acr_name" ]]; then
        warn "ACR name not found in config, will be deleted with resource group"
        return 0
    fi
    
    step "Deleting ACR '${acr_name}'..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would delete ACR: ${acr_name}"
        return 0
    fi
    
    if az acr show --name "${acr_name}" --resource-group "${resource_group}" >/dev/null 2>&1; then
        log "Deleting ACR and all images..."
        if az acr delete \
            --name "${acr_name}" \
            --resource-group "${resource_group}" \
            --yes; then
            log "ACR deleted successfully"
        else
            warn "Failed to delete ACR, continuing..."
        fi
    else
        log "ACR not found, skipping"
    fi
}

# Delete Grafana
delete_grafana() {
    local grafana_name="${GRAFANA_NAME:-}"
    
    if [[ -z "$grafana_name" ]]; then
        warn "Grafana name not found in config, will be deleted with resource group"
        return 0
    fi
    
    step "Deleting Grafana '${grafana_name}'..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would delete Grafana: ${grafana_name}"
        return 0
    fi
    
    if az grafana show --name "${grafana_name}" --resource-group "${resource_group}" >/dev/null 2>&1; then
        log "Deleting Grafana instance..."
        if az grafana delete \
            --name "${grafana_name}" \
            --resource-group "${resource_group}" \
            --yes; then
            log "Grafana deleted successfully"
        else
            warn "Failed to delete Grafana, continuing..."
        fi
    else
        log "Grafana not found, skipping"
    fi
}

# Delete entire resource group
delete_resource_group() {
    if [[ "$keep_resource_group" == true ]]; then
        log "Keeping resource group as requested"
        return 0
    fi
    
    step "Deleting resource group '${resource_group}'..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would delete resource group: ${resource_group}"
        return 0
    fi
    
    if az group show --name "${resource_group}" >/dev/null 2>&1; then
        log "Deleting resource group and all remaining resources..."
        if az group delete \
            --name "${resource_group}" \
            --yes \
            --no-wait; then
            log "Resource group deletion initiated"
        else
            die "Failed to delete resource group"
        fi
    else
        warn "Resource group not found"
    fi
}

# Wait for deletion to complete
wait_for_deletion() {
    if [[ "$dry_run" == true ]]; then
        return 0
    fi
    
    if [[ "$keep_resource_group" == true ]]; then
        log "Resource group kept, skipping wait"
        return 0
    fi
    
    step "Waiting for resource group deletion to complete..."
    
    local max_wait=600  # 10 minutes
    local elapsed=0
    local interval=10
    
    while az group show --name "${resource_group}" >/dev/null 2>&1; do
        if [[ $elapsed -ge $max_wait ]]; then
            warn "Deletion still in progress after ${max_wait} seconds"
            log "Check status with: az group show --name ${resource_group}"
            return 0
        fi
        
        echo -n "."
        sleep $interval
        elapsed=$((elapsed + interval))
    done
    
    echo ""
    log "Resource group deleted successfully"
}

# Clean up local artifacts
cleanup_artifacts() {
    step "Cleaning up local artifacts..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would remove: ${config_file}"
        log "[DRY RUN] Would remove: ${repo_root}/artifacts/deploy-aksment.json"
        return 0
    fi
    
    if [[ -f "${config_file}" ]]; then
        log "Removing config file: ${config_file}"
        rm -f "${config_file}"
    fi
    
    if [[ -f "${repo_root}/artifacts/deploy-aksment.json" ]]; then
        log "Removing deployment output: ${repo_root}/artifacts/deploy-aksment.json"
        rm -f "${repo_root}/artifacts/deploy-aksment.json"
    fi
    
    log "Local artifacts cleaned up"
}

# Display summary
show_summary() {
    step "Destruction Summary"
    echo ""
    
    if [[ "$dry_run" == true ]]; then
        echo "Dry run completed - no resources were deleted"
        echo ""
        echo "To actually delete resources, run:"
        echo "  ./destroy-aks.sh --resource-group ${resource_group}"
        echo ""
    else
        echo "Resources deleted from: ${resource_group}"
        echo ""
        
        if [[ "$keep_resource_group" == true ]]; then
            echo "Resource group was kept"
            echo ""
            echo "To check remaining resources:"
            echo "  az resource list --resource-group ${resource_group} --output table"
            echo ""
            echo "To delete the resource group:"
            echo "  az group delete --name ${resource_group} --yes"
        else
            echo "Resource group deletion initiated"
            echo ""
            echo "To check deletion status:"
            echo "  az group show --name ${resource_group}"
        fi
        echo ""
    fi
}

# Main workflow
main() {
    log "AKS Destroy Script"
    log "=================="
    echo ""
    
    show_configuration
    
    check_prerequisites
    
    list_resources
    
    confirm_deletion
    
    if [[ "$keep_resource_group" == true ]]; then
        delete_aks_cluster
        delete_acr
        delete_grafana
        
        step "Deleting remaining resources individually..."
        if [[ "$dry_run" == false ]]; then
            # Delete all resources in the resource group
            local resources=$(az resource list --resource-group "${resource_group}" --query "[].id" --output tsv)
            if [[ -n "$resources" ]]; then
                while IFS= read -r resource_id; do
                    log "Deleting resource: ${resource_id}"
                    az resource delete --ids "$resource_id" --verbose || warn "Failed to delete resource"
                done <<< "$resources"
            fi
        fi
    else
        # Delete entire resource group (fastest method)
        delete_resource_group
        wait_for_deletion
    fi
    
    cleanup_artifacts
    
    show_summary
    
    if [[ "$dry_run" == false ]]; then
        log "Destruction completed!"
    fi
}

main "$@"
