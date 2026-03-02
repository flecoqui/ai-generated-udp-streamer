#!/usr/bin/env bash
set -euo pipefail

# Performance test script to capture UDP sender->router->receiver metrics in AKS
# Each language implementation routes a single payload via three pods while we log
# throughput measurements and router forwarding statistics.
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=500000] test-aks-send-route-recv-perf.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 500000)
#   PERF_FILE_SIZE_KB: Size of the random payload (default: 1024 KB)
#   ROUTE_DURATION_MS: Optional override for router lifetime (default: 10000 ms)
#   ROUTE_COMPLETION_GRACE_SEC: Extra seconds receiver stays up after router (default: 45)
#   ROUTE_WARMUP_BUFFER_MS: Router padding (ms) before sender starts (default: 5000)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}" )" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/aks-send-route-recv-perf-test"
CONFIG_FILE="${PROJECT_ROOT}/artifacts/aks-config.env"
ROUTER_PORT=${ROUTER_PORT:-20000}
RECEIVER_PORT=${RECEIVER_PORT:-20001}
DEFAULT_TIMEOUT_SEC=90
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-500000}
PERF_FILE_SIZE_KB=${PERF_FILE_SIZE_KB:-1024}
ROUTE_DURATION_MS=${ROUTE_DURATION_MS:-10000}
ROUTE_DURATION_BUFFER_MS=${ROUTE_DURATION_BUFFER_MS:-5000}
ROUTE_COMPLETION_GRACE_SEC=${ROUTE_COMPLETION_GRACE_SEC:-45}
ROUTE_WARMUP_BUFFER_MS=${ROUTE_WARMUP_BUFFER_MS:-5000}
RECEIVER_DURATION_MS=0
TIMEOUT_SEC=${TIMEOUT_SEC:-0}
TEST_FILE_PATH=""
TEST_FILE_SIZE=0

mkdir -p "${TEST_DIR}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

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

if [[ ! -f "${CONFIG_FILE}" ]]; then
    log_error "Config file not found: ${CONFIG_FILE}"
    exit 1
fi

source "${CONFIG_FILE}"

if [[ -z "${ACR_LOGIN_SERVER:-}" || -z "${NAMESPACE:-}" ]]; then
    log_error "Required values missing in ${CONFIG_FILE}"
    exit 1
fi

log_info "Using ACR: ${ACR_LOGIN_SERVER}"
log_info "Using namespace: ${NAMESPACE}"

cleanup() {
    kubectl delete pods -n "${NAMESPACE}" -l test-run=send-route --ignore-not-found=true >/dev/null 2>&1 || true
}

trap cleanup EXIT INT TERM

delete_pod_if_exists() {
    local pod_name="$1"
    kubectl delete pod -n "${NAMESPACE}" "${pod_name}" --ignore-not-found=true >/dev/null 2>&1 || true
    for _ in {1..30}; do
        if ! kubectl get pod -n "${NAMESPACE}" "${pod_name}" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 0
}

get_image_for_language() {
    local lang="$1"
    case "${lang,,}" in
        c) echo "${ACR_LOGIN_SERVER}/udptool-c:latest" ;;
        go) echo "${ACR_LOGIN_SERVER}/udptool-go:latest" ;;
        rust) echo "${ACR_LOGIN_SERVER}/udptool-rust:latest" ;;
        dotnet|.net) echo "${ACR_LOGIN_SERVER}/udptool-dotnet:latest" ;;
        python) echo "${ACR_LOGIN_SERVER}/udptool-python:latest" ;;
        java) echo "${ACR_LOGIN_SERVER}/udptool-java:latest" ;;
        *)
            log_warn "Unknown language: ${lang}"
            return 1
            ;;
    esac
}

create_test_file() {
    local test_file="${TEST_DIR}/perf_payload.bin"
    mkdir -p "${TEST_DIR}" >/dev/null 2>&1
    if [[ ! -f "${test_file}" ]]; then
        log_info "Creating ${PERF_FILE_SIZE_KB}KB performance payload..."
        dd if=/dev/urandom of="${test_file}" bs=1024 count=${PERF_FILE_SIZE_KB} status=none
    fi
    echo "${test_file}"
}

wait_for_pod() {
    local pod_name="$1"
    local timeout="$2"
    if kubectl wait pod -n "${NAMESPACE}" "${pod_name}" --for=condition=Ready --timeout="${timeout}s" >/dev/null 2>&1; then
        return 0
    fi
    log_warn "Pod ${pod_name} did not become ready"
    return 1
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
    log_error "Pod ${pod_name} timed out after ${timeout}s"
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

extract_metric() {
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
    log_info "Testing ${lang} route perf run..."

    local pod_recv="udp-route-perf-${lang,,}-recv"
    local pod_router="udp-route-perf-${lang,,}-router"
    local pod_send="udp-route-perf-${lang,,}-send"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local router_log="${TEST_DIR}/${lang}_router.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local perf_report="${TEST_DIR}/${lang}_perf.json"

    rm -f "${recv_log}" "${router_log}" "${send_log}" "${perf_report}"
    delete_pod_if_exists "${pod_recv}"
    delete_pod_if_exists "${pod_router}"
    delete_pod_if_exists "${pod_send}"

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
    - --durationms
    - "${RECEIVER_DURATION_MS}"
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
        log_error "  Unable to resolve receiver IP"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    sleep 2

    log_info "  Starting ${lang} router pod..."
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

    if ! kubectl apply -f "${router_yaml}" >/dev/null; then
        log_error "  Failed to create router pod"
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
        log_error "  Unable to resolve router IP"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    sleep 2

    log_info "  Starting ${lang} sender pod..."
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
    sed -i "s|TARGET_ADDR|${router_ip}:${ROUTER_PORT}|" "${sender_yaml}"
    sed -i "s|BITRATE|${BITRATE_BPS}|" "${sender_yaml}"
    sed -i "s|CONFIGMAP_NAME|${configmap_name}|" "${sender_yaml}"

    if ! kubectl apply -f "${sender_yaml}" >/dev/null; then
        log_error "  Failed to create sender pod"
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
        log_warn "  ${lang} router did not exit, deleting"
    fi

    collect_pod_logs "${pod_send}" "${send_log}"
    collect_pod_logs "${pod_recv}" "${recv_log}"
    collect_pod_logs "${pod_router}" "${router_log}"

    local expected_bytes
    expected_bytes=$(wc -c < "${test_file}")

    local send_bytes send_elapsed send_files recv_bytes recv_elapsed recv_files recv_bitrate router_bytes router_packets
    send_bytes=$(extract_metric "${send_log}" "bytes_sent" "0")
    send_elapsed=$(extract_metric "${send_log}" "elapsed_ms" "0")
    send_files=$(extract_metric "${send_log}" "files_processed" "0")
    recv_bytes=$(extract_metric "${recv_log}" "bytes_received" "0")
    recv_elapsed=$(extract_metric "${recv_log}" "elapsed_ms" "0")
    recv_files=$(extract_metric "${recv_log}" "files_processed" "0")
    recv_bitrate=$(extract_metric "${recv_log}" "recv_bitrate_bps" "0")
    router_bytes=$(extract_metric "${router_log}" "bytes_forwarded" "0")
    router_packets=$(extract_metric "${router_log}" "packets_forwarded" "0")

    if grep -qi "error" "${recv_log}"; then
        log_error "  ${lang} receiver log contains errors"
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
    if [[ -z "${recv_bitrate}" || "${recv_bitrate}" == "null" || "${recv_bitrate}" == "0" ]]; then
        recv_bitrate="${recv_calc_bitrate}"
    fi

    cat > "${perf_report}" <<EOF
{
  "language": "${lang}",
  "test_type": "aks-send-route-recv-perf",
  "file_size_bytes": ${expected_bytes},
  "target_bitrate_bps": ${BITRATE_BPS},
  "sender": {
    "bytes_sent": ${send_bytes},
    "files_sent": ${send_files},
    "elapsed_ms": ${send_elapsed},
    "bitrate_bps": ${send_bitrate}
  },
  "router": {
    "bytes_forwarded": ${router_bytes},
    "packets_forwarded": ${router_packets},
    "duration_ms": ${ROUTE_DURATION_MS}
  },
  "receiver": {
    "bytes_received": ${recv_bytes},
    "files_received": ${recv_files},
    "elapsed_ms": ${recv_elapsed},
        "bitrate_bps": ${recv_bitrate},
        "duration_ms": ${RECEIVER_DURATION_MS}
  }
}
EOF

    log_info "  ${GREEN}✓${NC} ${lang} passed (${expected_bytes} bytes, ${router_packets} packets routed)"
    log_info "    Sender: ${send_files} files, ${send_bytes} bytes, ${send_bitrate} bps"
    log_info "    Router: ${router_bytes} bytes forwarded, ${router_packets} packets"
    log_info "    Receiver: ${recv_files} files, ${recv_bytes} bytes, ${recv_bitrate} bps"
    PASSED_TESTS=$((PASSED_TESTS + 1))

    if [[ "${VERBOSE:-false}" == "true" ]]; then
        log_info "  Sender logs saved to ${send_log}"
        log_info "  Router logs saved to ${router_log}"
        log_info "  Receiver logs saved to ${recv_log}"
    fi

    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" "${pod_router}" "${pod_send}" --ignore-not-found=true >/dev/null 2>&1 || true
    return 0
}

main() {
    log_info "AKS UDP Send-Route-Recv Perf Suite"
    log_info "=================================="
    log_info "Testing languages: ${LANGUAGES}"
    log_info "Target bitrate: ${BITRATE_BPS} bps"
    log_info "Payload size: ${PERF_FILE_SIZE_KB} KB"
    echo ""

    if ! command -v kubectl >/dev/null 2>&1; then
        log_error "kubectl not found"
        exit 1
    fi

    if ! kubectl cluster-info >/dev/null 2>&1; then
        log_error "Cannot connect to Kubernetes cluster"
        exit 1
    fi

    if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
        log_error "Namespace '${NAMESPACE}' is missing"
        exit 1
    fi

    TEST_FILE_PATH=$(create_test_file)
    TEST_FILE_SIZE=$(wc -c < "${TEST_FILE_PATH}")
    log_info "Test file: ${TEST_FILE_PATH} (${TEST_FILE_SIZE} bytes)"
    if [[ ${BITRATE_BPS} -gt 0 ]]; then
        local estimated_router_duration
        estimated_router_duration=$(python3 - <<PY
import math
file_size=${TEST_FILE_SIZE}
bitrate=${BITRATE_BPS}
buffer_ms=${ROUTE_DURATION_BUFFER_MS}
warmup_ms=${ROUTE_WARMUP_BUFFER_MS}
if bitrate <= 0:
    print(60000)
else:
    duration_ms = math.ceil((file_size * 8 * 1000) / bitrate) + buffer_ms + warmup_ms
    print(int(duration_ms))
PY
)
        if [[ ${ROUTE_DURATION_MS} -lt ${estimated_router_duration} ]]; then
            log_info "Adjusting router duration from ${ROUTE_DURATION_MS} to ${estimated_router_duration} ms to cover payload transmission"
            ROUTE_DURATION_MS=${estimated_router_duration}
        fi
    fi
    RECEIVER_DURATION_MS=$((ROUTE_DURATION_MS + ROUTE_COMPLETION_GRACE_SEC * 1000))

    local recommended_timeout_sec=$(((RECEIVER_DURATION_MS + 999) / 1000 + ROUTE_COMPLETION_GRACE_SEC))
    if (( recommended_timeout_sec < DEFAULT_TIMEOUT_SEC )); then
        recommended_timeout_sec=${DEFAULT_TIMEOUT_SEC}
    fi
    if [[ ${TIMEOUT_SEC} -le 0 ]]; then
        TIMEOUT_SEC=${recommended_timeout_sec}
    elif (( TIMEOUT_SEC < recommended_timeout_sec )); then
        log_info "Increasing TIMEOUT_SEC from ${TIMEOUT_SEC} to ${recommended_timeout_sec} sec to match receiver duration"
        TIMEOUT_SEC=${recommended_timeout_sec}
    fi

    log_info "Router duration: ${ROUTE_DURATION_MS} ms (buffer=${ROUTE_DURATION_BUFFER_MS} ms, warmup=${ROUTE_WARMUP_BUFFER_MS} ms)"
    log_info "Receiver duration: ${RECEIVER_DURATION_MS} ms (includes ${ROUTE_COMPLETION_GRACE_SEC}s grace)"
    log_info "Pod timeout: ${TIMEOUT_SEC} sec"
    echo ""

    local configmap_name="udptool-route-test-data"
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1 || true
    if ! kubectl create configmap -n "${NAMESPACE}" "${configmap_name}" --from-file=input.dat="${TEST_FILE_PATH}" >/dev/null 2>&1; then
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

    log_info "Aggregating perf test results..."
    local summary_file="${TEST_DIR}/perf_summary.json"
    {
        echo "{"
        echo "  \"test_suite\": \"aks-send-route-recv-perf\"," 
        echo "  \"file_size_bytes\": ${TEST_FILE_SIZE},"
        echo "  \"router_duration_ms\": ${ROUTE_DURATION_MS},"
        echo "  \"receiver_duration_ms\": ${RECEIVER_DURATION_MS},"
        echo "  \"target_bitrate_bps\": ${BITRATE_BPS},"
        echo "  \"timestamp\": \"$(date -Iseconds)\"," 
        echo "  \"results\": ["
        local first=true
        for perf_file in "${TEST_DIR}"/*_perf.json; do
            [[ -f "${perf_file}" ]] || continue
            if [[ "${first}" != "true" ]]; then
                echo ","
            fi
            sed 's/^/    /' "${perf_file}"
            first=false
        done
        echo ""
        echo "  ]"
        echo "}"
    } > "${summary_file}"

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
