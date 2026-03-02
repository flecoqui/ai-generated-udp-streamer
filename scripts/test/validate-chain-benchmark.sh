#!/usr/bin/env bash
# Validation script for chain benchmark implementation
# Verifies all required files, functions, and configurations are present

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

TOTAL_CHECKS=0
PASSED_CHECKS=0
FAILED_CHECKS=0

check_pass() {
    echo -e "${GREEN}✓${NC} $1"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
}

check_fail() {
    echo -e "${RED}✗${NC} $1"
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
}

check_warn() {
    echo -e "${YELLOW}⚠${NC} $1"
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
}

echo "Chain Benchmark Implementation Validation"
echo "=========================================="
echo ""

# File existence checks
echo "File Structure Checks:"
echo "----------------------"

if [[ -f "${PROJECT_ROOT}/scripts/test/test-aks-chain-load.sh" ]]; then
    check_pass "Main script exists: scripts/test/test-aks-chain-load.sh"
else
    check_fail "Main script missing: scripts/test/test-aks-chain-load.sh"
fi

if [[ -x "${PROJECT_ROOT}/scripts/test/test-aks-chain-load.sh" ]]; then
    check_pass "Main script is executable"
else
    check_fail "Main script is not executable (run: chmod +x scripts/test/test-aks-chain-load.sh)"
fi

if [[ -f "${PROJECT_ROOT}/grafana/dashboards/chain-benchmark.json" ]]; then
    check_pass "Grafana dashboard exists"
else
    check_fail "Grafana dashboard missing: grafana/dashboards/chain-benchmark.json"
fi

if [[ -f "${PROJECT_ROOT}/grafana/datasources/prometheus-aks.yaml" ]]; then
    check_pass "Grafana datasource config exists"
else
    check_fail "Grafana datasource config missing: grafana/datasources/prometheus-aks.yaml"
fi

if [[ -f "${PROJECT_ROOT}/grafana/README.md" ]]; then
    check_pass "Grafana documentation exists"
else
    check_fail "Grafana documentation missing: grafana/README.md"
fi

if [[ -f "${PROJECT_ROOT}/specs/001-chain-benchmark/spec.md" ]]; then
    check_pass "Feature specification exists"
else
    check_fail "Feature specification missing"
fi

if [[ -f "${PROJECT_ROOT}/specs/001-chain-benchmark/quickstart.md" ]]; then
    check_pass "Quickstart guide exists"
else
    check_fail "Quickstart guide missing"
fi

if [[ -f "${PROJECT_ROOT}/specs/001-chain-benchmark/contracts/chain-result-schema.json" ]]; then
    check_pass "JSON schema contract exists"
else
    check_fail "JSON schema contract missing"
fi

echo ""

# Script content validation
echo "Script Content Validation:"
echo "--------------------------"

MAIN_SCRIPT="${PROJECT_ROOT}/scripts/test/test-aks-chain-load.sh"

if grep -q "CHAIN_DURATION_MS=\${CHAIN_DURATION_MS:-1800000}" "${MAIN_SCRIPT}"; then
    check_pass "Default duration configured (30 minutes)"
else
    check_fail "Default duration not found or incorrect"
fi

if grep -q "C_ROUTER_PORT=\${C_ROUTER_PORT:-20100}" "${MAIN_SCRIPT}"; then
    check_pass "Port allocation starts at 20100"
else
    check_fail "Port allocation configuration missing or incorrect"
fi

if grep -q "BITRATE_BPS=\${BITRATE_BPS:-1000000}" "${MAIN_SCRIPT}"; then
    check_pass "Default bitrate configured (1 Mbps)"
else
    check_fail "Default bitrate configuration missing"
fi

# Check for required functions
REQUIRED_FUNCTIONS=(
    "wait_for_pod"
    "wait_for_pod_completion"
    "get_pod_ip"
    "delete_pod_if_exists"
    "get_container_metrics"
    "monitor_pod_stats"
    "calculate_stats"
    "collect_pod_logs"
    "extract_metric"
    "create_test_payload"
)

for func in "${REQUIRED_FUNCTIONS[@]}"; do
    if grep -q "^${func}()" "${MAIN_SCRIPT}"; then
        check_pass "Function defined: ${func}"
    else
        check_fail "Function missing: ${func}"
    fi
done

# Check for router language support
REQUIRED_LANGUAGES=("c" "go" "rust" "java" "dotnet" "python")

if grep -q "get_image_for_language()" "${MAIN_SCRIPT}"; then
    check_pass "Language image resolver function exists"
    
    for lang in "${REQUIRED_LANGUAGES[@]}"; do
        # Check for language support (handle dotnet special case with |.net pattern)
        if grep -qE "${lang}[)|]" "${MAIN_SCRIPT}"; then
            check_pass "Language supported: ${lang}"
        else
            check_fail "Language not supported: ${lang}"
        fi
    done
else
    check_fail "Language image resolver function missing"
fi

# Check for data integrity validation
if grep -q "sha256sum" "${MAIN_SCRIPT}"; then
    check_pass "SHA256 checksum validation implemented"
else
    check_fail "SHA256 checksum validation missing"
fi

# Check for JSON output generation
if grep -q "chain_summary.json" "${MAIN_SCRIPT}"; then
    check_pass "JSON summary export implemented"
else
    check_fail "JSON summary export missing"
fi

echo ""

# Grafana dashboard validation
echo "Grafana Dashboard Validation:"
echo "------------------------------"

DASHBOARD_FILE="${PROJECT_ROOT}/grafana/dashboards/chain-benchmark.json"

if command -v jq >/dev/null 2>&1; then
    PANEL_COUNT=$(jq '.panels | length' "${DASHBOARD_FILE}" 2>/dev/null || echo "0")
    if [[ "${PANEL_COUNT}" -ge 7 ]]; then
        check_pass "Dashboard has ${PANEL_COUNT} panels (minimum 7 required)"
    else
        check_fail "Dashboard has only ${PANEL_COUNT} panels (minimum 7 required)"
    fi
    
    if jq -e '.panels[] | select(.title == "Chain Router Memory Usage")' "${DASHBOARD_FILE}" >/dev/null 2>&1; then
        check_pass "Memory usage panel exists"
    else
        check_fail "Memory usage panel missing"
    fi
    
    if jq -e '.panels[] | select(.title == "Chain Router CPU Usage")' "${DASHBOARD_FILE}" >/dev/null 2>&1; then
        check_pass "CPU usage panel exists"
    else
        check_fail "CPU usage panel missing"
    fi
    
    if jq -e '.refresh' "${DASHBOARD_FILE}" >/dev/null 2>&1; then
        REFRESH_INTERVAL=$(jq -r '.refresh' "${DASHBOARD_FILE}")
        check_pass "Auto-refresh configured: ${REFRESH_INTERVAL}"
    else
        check_warn "Auto-refresh not configured"
    fi
else
    check_warn "jq not installed, skipping dashboard JSON validation"
fi

echo ""

# Environment prerequisites
echo "Environment Prerequisites:"
echo "--------------------------"

if command -v kubectl >/dev/null 2>&1; then
    check_pass "kubectl is installed"
    
    if kubectl cluster-info >/dev/null 2>&1; then
        check_pass "kubectl can connect to cluster"
    else
        check_warn "kubectl cannot connect to cluster (may require configuration)"
    fi
else
    check_fail "kubectl not installed"
fi

if command -v jq >/dev/null 2>&1; then
    check_pass "jq is installed"
else
    check_warn "jq not installed (required for JSON analysis)"
fi

if command -v awk >/dev/null 2>&1; then
    check_pass "awk is installed"
else
    check_fail "awk not installed (required for metric calculations)"
fi

# Configuration file checks
if [[ -f "${PROJECT_ROOT}/artifacts/aks-config.env" ]]; then
    check_pass "AKS config file exists"
    
    source "${PROJECT_ROOT}/artifacts/aks-config.env" 2>/dev/null || true
    
    if [[ -n "${ACR_LOGIN_SERVER:-}" ]]; then
        check_pass "ACR_LOGIN_SERVER is configured"
    else
        check_warn "ACR_LOGIN_SERVER not set in artifacts/aks-config.env"
    fi
    
    if [[ -n "${NAMESPACE:-}" ]]; then
        check_pass "NAMESPACE is configured"
    else
        check_warn "NAMESPACE not set in artifacts/aks-config.env"
    fi
else
    check_warn "AKS config file not found (artifacts/aks-config.env) - will be needed for execution"
fi

echo ""

# Summary
echo "Validation Summary:"
echo "-------------------"
echo "Total checks: ${TOTAL_CHECKS}"
echo -e "${GREEN}Passed: ${PASSED_CHECKS}${NC}"
echo -e "${RED}Failed: ${FAILED_CHECKS}${NC}"
echo -e "${YELLOW}Warnings: $((TOTAL_CHECKS - PASSED_CHECKS - FAILED_CHECKS))${NC}"

echo ""

if [[ ${FAILED_CHECKS} -eq 0 ]]; then
    echo -e "${GREEN}✓ All critical validations passed!${NC}"
    echo ""
    echo "Next steps:"
    echo "1. Ensure AKS cluster is accessible (kubectl cluster-info)"
    echo "2. Verify artifacts/aks-config.env has ACR_LOGIN_SERVER and NAMESPACE"
    echo "3. Deploy udptool images to ACR for all 6 languages"
    echo "4. Run: ./scripts/test/test-aks-chain-load.sh"
    exit 0
else
    echo -e "${RED}✗ Validation failed with ${FAILED_CHECKS} critical error(s)${NC}"
    echo ""
    echo "Please fix the failed checks before running the benchmark."
    exit 1
fi
