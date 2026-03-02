#!/usr/bin/env bash
set -euo pipefail

# Performance test script to capture UDP send/recv metrics in AKS
# Each language implementation sends a file once while we record throughput statistics
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=500000] test-aks-send-recv-perf.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 500000 = 0.5 Mbps)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/aks-send-recv-perf-test"
CONFIG_FILE="${PROJECT_ROOT}/artifacts/aks-config.env"
TEST_PORT=19999
TIMEOUT_SEC=60
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-500000}
PERF_FILE_SIZE_KB=${PERF_FILE_SIZE_KB:-1024}
TEST_FILE_PATH=""
TEST_FILE_SIZE=0

# Ensure artifacts directory exists before any work happens
if ! mkdir -p "${TEST_DIR}"; then
    echo "[ERROR] Failed to create test artifact directory: ${TEST_DIR}" >&2
    exit 1
fi

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Track results
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

log_info() {
    echo -e "${GREEN}[INFO]${NC} $*"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*"
}

log_step() {
    echo -e "${BLUE}[STEP]${NC} $*"
}

# Load AKS configuration
if [[ ! -f "$CONFIG_FILE" ]]; then
    log_error "Config file not found: ${CONFIG_FILE}"
    log_error "Please run scripts/deploy/deploy-aks.sh first"
    exit 1
fi

source "$CONFIG_FILE"

# Verify required variables
if [[ -z "${ACR_LOGIN_SERVER:-}" || -z "${NAMESPACE:-}" ]]; then
    log_error "Required variables not found in ${CONFIG_FILE}"
    log_error "Please ensure AKS deployment completed successfully"
    exit 1
fi

log_info "Using ACR: ${ACR_LOGIN_SERVER}"
log_info "Using namespace: ${NAMESPACE}"

cleanup() {
    # Delete any test pods
    kubectl delete pods -n "${NAMESPACE}" -l test-run=send-recv --ignore-not-found=true >/dev/null 2>/dev/null || true
}

trap cleanup EXIT INT TERM

# Map language to image name
get_image_for_language() {
    local lang="$1"
    case "${lang,,}" in
        c)
            echo "${ACR_LOGIN_SERVER}/udptool-c:latest"
            ;;
        go)
            echo "${ACR_LOGIN_SERVER}/udptool-go:latest"
            ;;
        rust)
            echo "${ACR_LOGIN_SERVER}/udptool-rust:latest"
            ;;
        dotnet|.net)
            echo "${ACR_LOGIN_SERVER}/udptool-dotnet:latest"
            ;;
        python)
            echo "${ACR_LOGIN_SERVER}/udptool-python:latest"
            ;;
        java)
            echo "${ACR_LOGIN_SERVER}/udptool-java:latest"
            ;;
        *)
            log_error "Unknown language: ${lang}"
            return 1
            ;;
    esac
}

# Create test file
create_test_file() {
    local test_file="${TEST_DIR}/perf_test_data.bin"
    mkdir -p "${TEST_DIR}"
    
    if [[ ! -f "${test_file}" ]]; then
        log_info "Creating ${PERF_FILE_SIZE_KB}KB performance test file..."
        dd if=/dev/urandom of="${test_file}" bs=1024 count=${PERF_FILE_SIZE_KB} status=none
    fi
    
    echo "${test_file}"
}

# Create ConfigMap with test file
create_test_configmap() {
    local test_file="$1"
    local configmap_name="udptool-test-data"
    
    log_info "Creating ConfigMap with test file..."
    
    # Delete existing configmap if it exists
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1
    
    # Create new configmap
    if kubectl create configmap -n "${NAMESPACE}" "${configmap_name}" \
        --from-file=input.dat="${test_file}" >/dev/null 2>&1; then
        log_info "ConfigMap created successfully"
        echo "${configmap_name}"
    else
        log_error "Failed to create ConfigMap"
        return 1
    fi
}

# Wait for pod to be ready
wait_for_pod() {
    local pod_name="$1"
    local timeout="$2"
    
    # log_info "Waiting for pod ${pod_name} to be ready..."
    
    if kubectl wait pod -n "${NAMESPACE}" "${pod_name}" \
        --for=condition=Ready \
        --timeout="${timeout}s" >/dev/null 2>/dev/null; then
        return 0
    else
        log_warn "Pod ${pod_name} did not become ready"
        return 1
    fi
}

# Wait for pod to complete
wait_for_pod_completion() {
    local pod_name="$1"
    local timeout="$2"
    
    # log_info "Waiting for pod ${pod_name} to complete..."
    
    local elapsed=0
    while [[ $elapsed -lt $timeout ]]; do
        local phase=$(kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath='{.status.phase}' 2>/dev/null || echo "Unknown")
        
        if [[ "$phase" == "Succeeded" ]]; then
            # log_info "Pod ${pod_name} completed successfully"
            return 0
        elif [[ "$phase" == "Failed" ]]; then
            log_error "Pod ${pod_name} failed"
            return 1
        fi
        
        sleep 2
        elapsed=$((elapsed + 2))
    done
    
    log_error "Pod ${pod_name} did not complete within ${timeout}s"
    return 1
}

# Get pod IP address
get_pod_ip() {
    local pod_name="$1"
    
    kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath='{.status.podIP}' 2>/dev/null
}

# Test a single language
test_language() {
    local lang="$1"
    local image="$2"
    local configmap_name="$3"
    local test_file="$4"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    log_info "Testing ${lang} performance run..."
    
    local pod_recv="udp-perf-${lang,,}-recv"
    local pod_send="udp-perf-${lang,,}-send"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local perf_report="${TEST_DIR}/${lang}_perf.json"
    rm -f "${recv_log}" "${send_log}" "${perf_report}"
    
    # Clean up any existing test pods
    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" --ignore-not-found=true >/dev/null 2>/dev/null || true
    kubectl delete pod -n "${NAMESPACE}" "${pod_send}" --ignore-not-found=true >/dev/null 2>/dev/null || true
    
    # Create receiver pod
    log_info "  Starting ${lang} receiver pod..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_recv}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: ${lang,,}
    role: receiver
    test-run: send-recv
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: ${image}
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --recv
    - --file
    - /workspace/output.dat
    - --address
    - 0.0.0.0:${TEST_PORT}
    - --counter
    - "1"
    volumeMounts:
    - name: workspace
      mountPath: /workspace
  volumes:
  - name: workspace
    emptyDir: {}
EOF
    
    # Wait for receiver to be ready
    if ! wait_for_pod "${pod_recv}" 30; then
        log_error "  ${lang} receiver pod failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Get receiver IP
    local recv_ip=$(get_pod_ip "${pod_recv}")
    if [[ -z "$recv_ip" ]]; then
        log_error "  Could not get receiver IP for ${lang}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # log_info "  Receiver IP: ${recv_ip}"
    
    # Give receiver time to bind to port
    sleep 2
    
    # Create sender pod
    log_info "  Starting ${lang} sender pod @ $((BITRATE_BPS / 1000)) kbps..."
    local target_addr="${recv_ip}:${TEST_PORT}"
    local yaml_file="${TEST_DIR}/${lang}_sender.yaml"
    
    cat > "${yaml_file}" <<'YAML_END'
apiVersion: v1
kind: Pod
metadata:
  name: POD_SEND
  namespace: NAMESPACE
  labels:
    app: udptool
    language: LANG
    role: sender
    test-run: send-recv
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: IMAGE
    imagePullPolicy: Always
    command: ["/bin/sh", "-c"]
    args:
    - "sleep 1 && /usr/local/bin/udptool --send --file /data/input.dat --address TARGET_ADDR --bitrate BITRATE"
    volumeMounts:
    - name: test-data
      mountPath: /data
      readOnly: true
  volumes:
  - name: test-data
    configMap:
      name: CONFIGMAP_NAME
YAML_END
    
    # Replace placeholders
    sed -i "s|POD_SEND|${pod_send}|g" "${yaml_file}"
    sed -i "s|NAMESPACE|${NAMESPACE}|g" "${yaml_file}"
    sed -i "s|LANG|${lang,,}|g" "${yaml_file}"
    sed -i "s|IMAGE|${image}|g" "${yaml_file}"
    sed -i "s|TARGET_ADDR|${target_addr}|g" "${yaml_file}"
    sed -i "s|BITRATE|${BITRATE_BPS}|g" "${yaml_file}"
    sed -i "s|CONFIGMAP_NAME|${configmap_name}|g" "${yaml_file}"
    
    if ! kubectl apply -f "${yaml_file}" >/dev/null 2>&1; then
        log_error "  Failed to create sender pod"
        log_error "  YAML file: ${yaml_file}"
        cat "${yaml_file}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Wait for sender to complete
    if ! wait_for_pod_completion "${pod_send}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} sender pod did not complete"
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Wait for receiver to complete
    if ! wait_for_pod_completion "${pod_recv}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} receiver pod did not complete"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Check sender exit code
    local send_exit_code=$(kubectl get pod -n "${NAMESPACE}" "${pod_send}" -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}' 2>/dev/null || echo "unknown")
    if [[ "$send_exit_code" != "0" ]]; then
        log_error "  ${lang} sender failed with exit code: ${send_exit_code}"
        log_error "  Sender logs:"
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 | sed 's/^/    /'
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Check receiver exit code
    local recv_exit_code=$(kubectl get pod -n "${NAMESPACE}" "${pod_recv}" -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}' 2>/dev/null || echo "unknown")
    if [[ "$recv_exit_code" != "0" ]]; then
        log_error "  ${lang} receiver failed with exit code: ${recv_exit_code}"
        log_error "  Receiver logs:"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 | sed 's/^/    /'
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 >"${send_log}" || true
    kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 >"${recv_log}" || true
    
    local expected_bytes=$(wc -c < "${test_file}")
    local send_json
    send_json=$(grep -o '{.*}' "${send_log}" | tail -n1 || true)
    local recv_json
    recv_json=$(grep -o '{.*}' "${recv_log}" | tail -n1 || true)
    local send_bytes=$(echo "${send_json}" | jq -r '.bytes_sent' 2>/dev/null || echo "0")
    local send_elapsed=$(echo "${send_json}" | jq -r '.elapsed_ms' 2>/dev/null || echo "0")
    local send_files=$(echo "${send_json}" | jq -r '.files_processed' 2>/dev/null || echo "0")
    local recv_bytes=$(echo "${recv_json}" | jq -r '.bytes_received' 2>/dev/null || echo "0")
    local recv_elapsed=$(echo "${recv_json}" | jq -r '.elapsed_ms' 2>/dev/null || echo "0")
    local recv_files=$(echo "${recv_json}" | jq -r '.files_processed' 2>/dev/null || echo "0")
    local recv_bitrate=$(echo "${recv_json}" | jq -r '.recv_bitrate_bps' 2>/dev/null || echo "0")
    
    if grep -qi "error" "${recv_log}"; then
        log_error "  ${lang} receiver reported errors"
        sed 's/^/    /' "${recv_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    if [[ "${send_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} sender reported ${send_bytes} bytes, expected ${expected_bytes}"
    fi
    
    if [[ "${recv_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} receiver reported ${recv_bytes} bytes, expected ${expected_bytes}"
    fi
    
    local send_bitrate="0"
    if [[ "${send_elapsed}" != "0" ]]; then
        send_bitrate=$(awk "BEGIN {printf \"%.2f\", (${send_bytes} * 8 * 1000) / ${send_elapsed}}")
    fi
    local recv_calc_bitrate="0"
    if [[ "${recv_elapsed}" != "0" ]]; then
        recv_calc_bitrate=$(awk "BEGIN {printf \"%.2f\", (${recv_bytes} * 8 * 1000) / ${recv_elapsed}}")
    fi
    local recv_bitrate_effective=${recv_bitrate}
    if [[ -z "${recv_bitrate_effective}" || "${recv_bitrate_effective}" == "null" ]]; then
        recv_bitrate_effective=${recv_calc_bitrate}
    fi
    
    cat > "${perf_report}" <<EOF
{
  "language": "${lang}",
  "test_type": "aks-send-recv-perf",
  "file_size_bytes": ${expected_bytes},
  "target_bitrate_bps": ${BITRATE_BPS},
  "sender": {
    "bytes_sent": ${send_bytes},
    "files_sent": ${send_files},
    "elapsed_ms": ${send_elapsed},
    "bitrate_bps": ${send_bitrate}
  },
  "receiver": {
    "bytes_received": ${recv_bytes},
    "files_received": ${recv_files},
    "elapsed_ms": ${recv_elapsed},
    "bitrate_bps": ${recv_bitrate_effective}
  }
}
EOF
    
    log_info "  ${GREEN}✓${NC} ${lang} passed (${expected_bytes} bytes)"
    log_info "    Sender: ${send_files} files, ${send_bytes} bytes, ${send_bitrate} bps"
    log_info "    Receiver: ${recv_files} files, ${recv_bytes} bytes, ${recv_bitrate_effective} bps"
    PASSED_TESTS=$((PASSED_TESTS + 1))
    
    if [[ "${VERBOSE:-false}" == "true" ]]; then
        log_info "  Sender logs saved to ${send_log}"
        log_info "  Receiver logs saved to ${recv_log}"
    fi
    
    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" "${pod_send}" --ignore-not-found=true >/dev/null 2>/dev/null &
    return 0
}

# Main test execution
main() {
    log_info "AKS UDP Send/Recv Perf Suite"
    log_info "================================"
    log_info "Testing languages: ${LANGUAGES}"
    log_info "Target bitrate: ${BITRATE_BPS} bps"
    log_info "Payload size: ${PERF_FILE_SIZE_KB} KB"
    echo ""
    
    # Check if kubectl is available
    if ! command -v kubectl >/dev/null 2>&1; then
        log_error "kubectl not found. Please install kubectl."
        exit 1
    fi
    
    # Check if we can connect to the cluster
    if ! kubectl cluster-info >/dev/null 2>&1; then
        log_error "Cannot connect to Kubernetes cluster"
        log_error "Please run: az aks get-credentials --resource-group ${RESOURCE_GROUP} --name ${CLUSTER_NAME}"
        exit 1
    fi
    
    # Check if namespace exists
    if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
        log_error "Namespace '${NAMESPACE}' does not exist"
        log_error "Please run scripts/deploy/deploy-aks.sh first"
        exit 1
    fi
    
    # Create test file
    TEST_FILE_PATH=$(create_test_file)
    TEST_FILE_SIZE=$(wc -c < "${TEST_FILE_PATH}")
    log_info "Test file: ${TEST_FILE_PATH} (${TEST_FILE_SIZE} bytes)"
    echo ""
    
    # Create ConfigMap with test data
    log_info "Creating ConfigMap with test file..."
    local configmap_name="udptool-test-data"
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1
    if ! kubectl create configmap -n "${NAMESPACE}" "${configmap_name}" \
        --from-file=input.dat="${TEST_FILE_PATH}" >/dev/null 2>&1; then
        log_error "Failed to create test ConfigMap"
        exit 1
    fi
    log_info "ConfigMap '${configmap_name}' created successfully"
    echo ""
    
    # Test each language
    for lang in ${LANGUAGES}; do
        local image=$(get_image_for_language "$lang")
        if [[ -z "$image" ]]; then
            log_warn "Skipping ${lang} (unknown language)"
            continue
        fi
        
        test_language "$lang" "$image" "$configmap_name" "$TEST_FILE_PATH"
        echo ""
    done
    
    # Clean up ConfigMap
    log_info "Cleaning up ConfigMap..."
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>/dev/null || true

    log_info "Aggregating perf test results..."
    local summary_file="${TEST_DIR}/perf_summary.json"
    {
        echo "{"
        echo "  \"test_suite\": \"aks-send-recv-perf\"," 
        echo "  \"file_size_bytes\": ${TEST_FILE_SIZE},"
        echo "  \"target_bitrate_bps\": ${BITRATE_BPS},"
        echo "  \"timestamp\": \"$(date -Iseconds)\"," 
        echo "  \"results\": ["
        local first=true
        for perf_file in "${TEST_DIR}"/*_perf.json; do
            [[ -f "$perf_file" ]] || continue
            if [[ "$first" != "true" ]]; then
                echo ","
            fi
            sed 's/^/    /' "$perf_file"
            first=false
        done
        echo ""
        echo "  ]"
        echo "}"
    } > "$summary_file"
    
    # Print summary
    echo "========================================"
    log_info "Test Summary"
    echo "========================================"
    log_info "Total tests: ${TOTAL_TESTS}"
    log_info "Passed: ${GREEN}${PASSED_TESTS}${NC}"
    if [[ ${FAILED_TESTS} -gt 0 ]]; then
        log_info "Failed: ${RED}${FAILED_TESTS}${NC}"
    else
        log_info "Failed: ${FAILED_TESTS}"
    fi
    log_info "Perf summary: ${summary_file}"
    echo "========================================"
    
    if [[ ${FAILED_TESTS} -eq 0 && ${TOTAL_TESTS} -gt 0 ]]; then
        log_info "${GREEN}All tests passed!${NC}"
        exit 0
    elif [[ ${TOTAL_TESTS} -eq 0 ]]; then
        log_warn "No tests were run"
        exit 1
    else
        log_error "${RED}Some tests failed${NC}"
        exit 1
    fi
}

main "$@"
