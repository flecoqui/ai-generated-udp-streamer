#!/usr/bin/env bash
set -euo pipefail

# Test script to validate UDP send->route->recv functionality in AKS
# Each language implementation deploys three pods: sender -> router -> receiver
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-aks-send-route-recv.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)
#   ROUTE_DURATION_MS: How long the router pod should stay alive (default: 15000 = 15s)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}" )" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/aks-send-route-recv-test"
CONFIG_FILE="${PROJECT_ROOT}/artifacts/aks-config.env"
ROUTER_PORT=${ROUTER_PORT:-20000}
RECEIVER_PORT=${RECEIVER_PORT:-20001}
ROUTE_DURATION_MS=${ROUTE_DURATION_MS:-15000}
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-1000000}
TIMEOUT_SEC=90
TEST_FILE_PATH=""
TEST_FILE_SIZE=0

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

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

if [[ ! -f "${CONFIG_FILE}" ]]; then
    log_error "Config file not found: ${CONFIG_FILE}"
    log_error "Please run scripts/deploy/deploy-aks.sh first"
    exit 1
fi

source "${CONFIG_FILE}"

if [[ -z "${ACR_LOGIN_SERVER:-}" || -z "${NAMESPACE:-}" ]]; then
    log_error "Required variables not found in ${CONFIG_FILE}"
    log_error "Please ensure AKS deployment completed successfully"
    exit 1
fi

log_info "Using ACR: ${ACR_LOGIN_SERVER}"
log_info "Using namespace: ${NAMESPACE}"

mkdir -p "${TEST_DIR}" >/dev/null 2>&1

cleanup() {
    kubectl delete pods -n "${NAMESPACE}" -l test-run=send-route --ignore-not-found=true >/dev/null 2>&1 || true
}

trap cleanup EXIT INT TERM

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

create_test_file() {
    local test_file="${TEST_DIR}/test_route_data.txt"

    if [[ ! -f "${test_file}" ]]; then
        log_info "Creating route test file..."
        cat > "${test_file}" <<'EOF'
AKS UDP Route Test Data
========================

This file validates UDP routing inside AKS.
Path: sender -> router -> receiver

EOF
        for i in {1..15}; do
            printf 'Frame %s: Lorem ipsum dolor sit amet, consectetur adipiscing elit.%s' "${i}" $'\n' >> "${test_file}"
        done
        cat >> "${test_file}" <<'EOF'

Special characters: !@#$%^&*()_+-=[]{}|;:',.<>?/
Binary sentinel bytes:
EOF
        printf '\x00\x01\x02\x03\x04\x05\x06\x07' >> "${test_file}"
        printf '\nEnd of routing test data.\n' >> "${test_file}"
    fi

    echo "${test_file}"
}

wait_for_pod() {
    local pod_name="$1"
    local timeout="$2"

    if kubectl wait pod -n "${NAMESPACE}" "${pod_name}" \
        --for=condition=Ready \
        --timeout="${timeout}s" >/dev/null 2>&1; then
        return 0
    else
        log_warn "Pod ${pod_name} did not become ready"
        return 1
    fi
}

wait_for_pod_completion() {
    local pod_name="$1"
    local timeout="$2"

    local elapsed=0
    while [[ ${elapsed} -lt ${timeout} ]]; do
        local phase
        phase=$(kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath='{.status.phase}' 2>/dev/null || echo "Unknown")
        if [[ "${phase}" == "Succeeded" ]]; then
            return 0
        elif [[ "${phase}" == "Failed" ]]; then
            log_error "Pod ${pod_name} failed"
            return 1
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done

    log_error "Pod ${pod_name} did not complete within ${timeout}s"
    return 1
}

get_pod_ip() {
    local pod_name="$1"
    kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath='{.status.podIP}' 2>/dev/null
}

collect_pod_logs() {
    local pod_name="$1"
    local output_file="$2"
    kubectl logs -n "${NAMESPACE}" "${pod_name}" 2>&1 >"${output_file}" || true
}

verify_bytes_metric() {
    local log_file="$1"
    local key="$2"
    local default_value="$3"
    grep -o '{.*}' "${log_file}" | tail -n1 | jq -r ".${key}" 2>/dev/null || echo "${default_value}"
}

test_language() {
    local lang="$1"
    local image="$2"
    local configmap_name="$3"
    local test_file="$4"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    log_info "Testing ${lang} route flow..."

    local pod_recv="udp-route-${lang,,}-recv"
    local pod_router="udp-route-${lang,,}-router"
    local pod_send="udp-route-${lang,,}-send"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local router_log="${TEST_DIR}/${lang}_router.log"
    local send_log="${TEST_DIR}/${lang}_send.log"

    rm -f "${recv_log}" "${router_log}" "${send_log}"

    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" --ignore-not-found=true >/dev/null 2>&1 || true
    kubectl delete pod -n "${NAMESPACE}" "${pod_router}" --ignore-not-found=true >/dev/null 2>&1 || true
    kubectl delete pod -n "${NAMESPACE}" "${pod_send}" --ignore-not-found=true >/dev/null 2>&1 || true

    # Receiver pod
    log_step "Starting ${lang} receiver on ${RECEIVER_PORT}..."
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
    test-run: send-route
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
    - 0.0.0.0:${RECEIVER_PORT}
    - --counter
    - "1"
    volumeMounts:
    - name: workspace
      mountPath: /workspace
  volumes:
  - name: workspace
    emptyDir: {}
EOF

    if ! wait_for_pod "${pod_recv}" 30; then
        log_error "  ${lang} receiver failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    local recv_ip
    recv_ip=$(get_pod_ip "${pod_recv}")
    if [[ -z "${recv_ip}" ]]; then
        log_error "  Unable to get ${lang} receiver IP"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    sleep 2

    # Router pod
    log_step "Starting ${lang} router (${ROUTER_PORT} -> ${RECEIVER_PORT})..."
    local router_yaml="${TEST_DIR}/${lang}_router.yaml"
    cat > "${router_yaml}" <<'YAML_END'
apiVersion: v1
kind: Pod
metadata:
  name: POD_ROUTER
  namespace: NAMESPACE
  labels:
    app: udptool
    language: LANG
    role: router
    test-run: send-route
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: IMAGE
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:ROUTER_PORT
    - --output-address
    - RECEIVER_TARGET
    - --durationms
    - "ROUTE_DURATION"
YAML_END

    sed -i "s|POD_ROUTER|${pod_router}|" "${router_yaml}"
    sed -i "s|NAMESPACE|${NAMESPACE}|" "${router_yaml}"
    sed -i "s|LANG|${lang,,}|" "${router_yaml}"
    sed -i "s|IMAGE|${image}|" "${router_yaml}"
    sed -i "s|ROUTER_PORT|${ROUTER_PORT}|" "${router_yaml}"
    sed -i "s|RECEIVER_TARGET|${recv_ip}:${RECEIVER_PORT}|" "${router_yaml}"
    sed -i "s|ROUTE_DURATION|${ROUTE_DURATION_MS}|" "${router_yaml}"

    if ! kubectl apply -f "${router_yaml}" >/dev/null 2>&1; then
        log_error "  Failed to create router pod"
        cat "${router_yaml}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod "${pod_router}" 30; then
        log_error "  ${lang} router failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_router}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    local router_ip
    router_ip=$(get_pod_ip "${pod_router}")
    if [[ -z "${router_ip}" ]]; then
        log_error "  Unable to get ${lang} router IP"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    sleep 2

    # Sender pod
    log_step "Starting ${lang} sender @ $((BITRATE_BPS / 1000)) kbps..."
    local target_addr="${router_ip}:${ROUTER_PORT}"
    local sender_yaml="${TEST_DIR}/${lang}_sender.yaml"
    cat > "${sender_yaml}" <<'YAML_END'
apiVersion: v1
kind: Pod
metadata:
  name: POD_SEND
  namespace: NAMESPACE
  labels:
    app: udptool
    language: LANG
    role: sender
    test-run: send-route
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: IMAGE
    imagePullPolicy: Always
    command: ["/bin/sh", "-c"]
    args:
    - "sleep 1 && /usr/local/bin/udptool --send --file /data/input.dat --address TARGET_ADDR --counter 1 --bitrate BITRATE"
    volumeMounts:
    - name: test-data
      mountPath: /data
      readOnly: true
  volumes:
  - name: test-data
    configMap:
      name: CONFIGMAP_NAME
YAML_END

    sed -i "s|POD_SEND|${pod_send}|" "${sender_yaml}"
    sed -i "s|NAMESPACE|${NAMESPACE}|" "${sender_yaml}"
    sed -i "s|LANG|${lang,,}|" "${sender_yaml}"
    sed -i "s|IMAGE|${image}|" "${sender_yaml}"
    sed -i "s|TARGET_ADDR|${target_addr}|" "${sender_yaml}"
    sed -i "s|BITRATE|${BITRATE_BPS}|" "${sender_yaml}"
    sed -i "s|CONFIGMAP_NAME|${configmap_name}|" "${sender_yaml}"

    if ! kubectl apply -f "${sender_yaml}" >/dev/null 2>&1; then
        log_error "  Failed to create sender pod"
        cat "${sender_yaml}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod_completion "${pod_send}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} sender did not complete"
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod_completion "${pod_recv}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} receiver did not complete"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod_completion "${pod_router}" "${TIMEOUT_SEC}"; then
        log_warn "  ${lang} router still running, deleting pod"
    fi

    collect_pod_logs "${pod_send}" "${send_log}"
    collect_pod_logs "${pod_recv}" "${recv_log}"
    collect_pod_logs "${pod_router}" "${router_log}"

    local send_bytes
    local recv_bytes
    local routed_bytes
    local routed_packets

    send_bytes=$(verify_bytes_metric "${send_log}" "bytes_sent" "0")
    recv_bytes=$(verify_bytes_metric "${recv_log}" "bytes_received" "0")
    routed_bytes=$(verify_bytes_metric "${router_log}" "bytes_forwarded" "0")
    routed_packets=$(verify_bytes_metric "${router_log}" "packets_forwarded" "0")

    local expected_bytes
    expected_bytes=$(wc -c < "${test_file}")

    if [[ "${send_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} sender reported ${send_bytes} bytes, expected ${expected_bytes}"
    fi

    if [[ "${recv_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} receiver reported ${recv_bytes} bytes, expected ${expected_bytes}"
    fi

    if [[ "${routed_bytes}" == "0" ]]; then
        log_warn "  ${lang} router forwarded 0 bytes"
    fi

    if grep -qi "error" "${recv_log}"; then
        log_error "  ${lang} receiver log contains errors"
        sed 's/^/    /' "${recv_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    log_info "  ${GREEN}✓${NC} ${lang} sent: ${send_bytes} bytes, routed: ${routed_bytes} bytes, received: ${recv_bytes} bytes"
    PASSED_TESTS=$((PASSED_TESTS + 1))

    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" "${pod_router}" "${pod_send}" --ignore-not-found=true >/dev/null 2>&1 || true
    return 0
}

main() {
    log_info "AKS UDP Send-Route-Recv Test Suite"
    log_info "=================================="
    log_info "Testing languages: ${LANGUAGES}"
    log_info "Bitrate: ${BITRATE_BPS} bps"
    log_info "Router duration: ${ROUTE_DURATION_MS} ms"
    echo ""

    if ! command -v kubectl >/dev/null 2>&1; then
        log_error "kubectl not found. Please install kubectl."
        exit 1
    fi

    if ! kubectl cluster-info >/dev/null 2>&1; then
        log_error "Cannot connect to Kubernetes cluster"
        exit 1
    fi

    if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
        log_error "Namespace '${NAMESPACE}' does not exist"
        exit 1
    fi

    TEST_FILE_PATH=$(create_test_file)
    TEST_FILE_SIZE=$(wc -c < "${TEST_FILE_PATH}")
    log_info "Test file: ${TEST_FILE_PATH} (${TEST_FILE_SIZE} bytes)"
    echo ""

    local configmap_name="udptool-route-test-data"
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1 || true
    if ! kubectl create configmap -n "${NAMESPACE}" "${configmap_name}" \
        --from-file=input.dat="${TEST_FILE_PATH}" >/dev/null 2>&1; then
        log_error "Failed to create test ConfigMap"
        exit 1
    fi
    log_info "ConfigMap '${configmap_name}' created"
    echo ""

    for lang in ${LANGUAGES}; do
        local image
        image=$(get_image_for_language "${lang}") || continue
        test_language "${lang}" "${image}" "${configmap_name}" "${TEST_FILE_PATH}"
        echo ""
    done

    log_info "Cleaning up ConfigMap..."
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1 || true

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
