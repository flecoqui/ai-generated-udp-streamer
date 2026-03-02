#!/usr/bin/env bash
# Build and Push Docker Images to Azure Container Registry
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: build-aks.sh [OPTIONS]

Builds Docker images for all language implementations and pushes them to ACR.

Options:
  --config <file>           Config file with AKS/ACR details (default: artifacts/aks-config.env)
  --resource-group <name>   Azure resource group (overrides config file)
  --acr <name>              ACR name (overrides config file)
  --languages <list>        Space-separated list of languages (default: all)
  --tag <tag>               Image tag (default: latest)
  --dry-run                 Show what would be built without building
  --help                    Show this message and exit

Environment Variables:
  RESOURCE_GROUP            Override resource group
  ACR_NAME                  Override ACR name
  LANGUAGES                 Override languages to build

Supported Languages:
  c, go, rust, dotnet, python, java

Examples:
  # Build and push all languages (uses artifacts/aks-config.env)
  ./build-aks.sh

  # Build specific languages
  ./build-aks.sh --languages "c go python"

  # Build with custom tag
  ./build-aks.sh --tag v1.0.0

  # Build using custom config
  ./build-aks.sh --config my-config.env

  # Build with explicit ACR
  ./build-aks.sh --acr myacr12345 --resource-group my-rg

  # Preview what would be built
  ./build-aks.sh --dry-run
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
acr_name="${ACR_NAME:-}"
languages="${LANGUAGES:-c go rust dotnet python java}"
tag="latest"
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
    --acr)
      shift || die "--acr requires a value"
      acr_name="$1"
      ;;
    --languages)
      shift || die "--languages requires a value"
      languages="$1"
      ;;
    --tag)
      shift || die "--tag requires a value"
      tag="$1"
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

# Load configuration from file if it exists and values not provided
if [[ -f "$config_file" ]]; then
    log "Loading configuration from: ${config_file}"
    source "$config_file"
    
    # Use values from config file if not overridden
    resource_group="${resource_group:-${RESOURCE_GROUP:-}}"
    acr_name="${acr_name:-${ACR_NAME:-}}"
else
    warn "Config file not found: ${config_file}"
    if [[ -z "$resource_group" || -z "$acr_name" ]]; then
        die "Config file not found and --resource-group/--acr not provided"
    fi
fi

# Validate required values
if [[ -z "$resource_group" ]]; then
    die "Resource group not specified. Use --resource-group or set RESOURCE_GROUP in config file"
fi

if [[ -z "$acr_name" ]]; then
    die "ACR name not specified. Use --acr or set ACR_NAME in config file"
fi

# Display configuration
show_configuration() {
    step "Build Configuration"
    echo "================================"
    echo "Config File:       ${config_file}"
    echo "Resource Group:    ${resource_group}"
    echo "ACR Name:          ${acr_name}"
    echo "Languages:         ${languages}"
    echo "Tag:               ${tag}"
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
    
    if ! command -v docker >/dev/null 2>&1; then
        missing+=("docker")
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

# Get ACR login server
get_acr_login_server() {
    step "Getting ACR login server..."
    
    local acr_login_server=$(az acr show \
        --name "${acr_name}" \
        --resource-group "${resource_group}" \
        --query "loginServer" \
        --output tsv 2>/dev/null || echo "")
    
    if [[ -z "$acr_login_server" ]]; then
        die "Could not determine ACR login server for: ${acr_name}"
    fi
    
    log "ACR Login Server: ${acr_login_server}"
    echo "$acr_login_server"
}

# Login to ACR
login_to_acr() {
    step "Logging in to ACR..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would login to ACR: ${acr_name}"
        return 0
    fi
    
    if ! az acr login --name "${acr_name}"; then
        die "Failed to login to ACR: ${acr_name}"
    fi
    
    log "Successfully logged in to ACR"
}

# Build and push a single image
build_and_push_image() {
    local lang="$1"
    local acr_login_server="$2"
    local image_tag="$3"
    
    local dockerfile="${repo_root}/docker/${lang}/Dockerfile"
    
    if [[ ! -f "$dockerfile" ]]; then
        warn "Dockerfile not found for ${lang}: ${dockerfile}, skipping"
        return 1
    fi
    
    local image="${acr_login_server}/udptool-${lang}:${image_tag}"
    local build_context="${repo_root}"
    
    log "Building ${lang} image: ${image}"
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would build: docker build -t ${image} -f ${dockerfile} ${build_context}"
        log "[DRY RUN] Would push: docker push ${image}"
        return 0
    fi
    
    if docker build -t "${image}" -f "${dockerfile}" "${build_context}"; then
        log "Successfully built ${image}"
        
        log "Pushing ${image}..."
        if docker push "${image}"; then
            log "Successfully pushed ${image}"
            return 0
        else
            warn "Failed to push ${image}"
            return 1
        fi
    else
        warn "Failed to build ${image}"
        return 1
    fi
}

# Build and push all images
build_and_push_all() {
    local acr_login_server="$1"
    
    step "Building and pushing Docker images..."
    
    local success_count=0
    local fail_count=0
    local skip_count=0
    
    for lang in $languages; do
        if build_and_push_image "$lang" "$acr_login_server" "$tag"; then
            ((success_count++))
        else
            if [[ ! -f "${repo_root}/docker/${lang}/Dockerfile" ]]; then
                ((skip_count++))
            else
                ((fail_count++))
            fi
        fi
    done
    
    echo ""
    step "Build Summary"
    echo "================================"
    echo "Successful:  ${success_count}"
    echo "Failed:      ${fail_count}"
    echo "Skipped:     ${skip_count}"
    echo "================================"
    echo ""
    
    if [[ $fail_count -gt 0 ]]; then
        warn "Some images failed to build or push"
        return 1
    fi
    
    return 0
}

# List pushed images
list_images() {
    step "Listing images in ACR..."
    
    if [[ "$dry_run" == true ]]; then
        log "[DRY RUN] Would list ACR repositories"
        return 0
    fi
    
    echo ""
    echo "Images in ${acr_name}:"
    echo "================================"
    
    if az acr repository list --name "${acr_name}" --output table; then
        echo ""
        echo "Image tags for udptool-*:"
        for lang in $languages; do
            local repo="udptool-${lang}"
            if az acr repository show --name "${acr_name}" --repository "$repo" >/dev/null 2>&1; then
                echo ""
                echo "${repo}:"
                az acr repository show-tags --name "${acr_name}" --repository "$repo" --output table 2>/dev/null || true
            fi
        done
    fi
}

# Display next steps
show_next_steps() {
    step "Build Complete!"
    echo ""
    echo "Next Steps:"
    echo "==========="
    echo ""
    echo "1. Verify images in ACR:"
    echo "   az acr repository list --name ${acr_name} --output table"
    echo ""
    echo "2. View image tags:"
    echo "   az acr repository show-tags --name ${acr_name} --repository udptool-python --output table"
    echo ""
    echo "3. Update Kubernetes manifests to use these images:"
    echo "   ${acr_name}.azurecr.io/udptool-<lang>:${tag}"
    echo ""
    echo "4. Run benchmarks:"
    echo "   scripts/run/k8s-benchmark.sh --language all"
    echo ""
}

# Main workflow
main() {
    log "AKS Image Build Script"
    log "======================"
    echo ""
    
    show_configuration
    
    check_prerequisites
    
    local acr_login_server=$(get_acr_login_server)
    
    login_to_acr
    
    if build_and_push_all "$acr_login_server"; then
        list_images
        
        if [[ "$dry_run" == true ]]; then
            log "[DRY RUN] Build preview complete"
            exit 0
        fi
        
        show_next_steps
        log "All images built and pushed successfully!"
    else
        die "Build failed for some images"
    fi
}

main "$@"
