#!/usr/bin/env bash
set -euo pipefail

# Multi-language UDP routing chain benchmark for AKS
# Tests performance of 8-pod chain: sender -> C -> Go -> Rust -> Java -> DotNet -> Python -> receiver
#
# Usage: [CHAIN_DURATION_MS=1800000] [BITRATE_BPS=1000000] test-aks-chain-load.sh
#   CHAIN_DURATION_MS: Duration for sender (default: 1800000 = 30 minutes)
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)
#   ROUTER_DURATION_MS: Optional override for router runtime (default: CHAIN_DURATION_MS + 5000)
#   RECEIVER_DURATION_MS: Optional override for receiver runtime (default: ROUTER_DURATION_MS + 5000)
#   POD_READY_TIMEOUT: Seconds to wait for pod readiness (default: 180, allows for autoscaling)
#
# Troubleshooting:
#   - Namespace missing: Ensure 'udptool-benchmark' namespace exists in AKS
#   - ACR auth failed: Check artifacts/aks-config.env has correct ACR_LOGIN_SERVER
#   - Insufficient resources: Verify AKS cluster can schedule 8 pods (check 'kubectl describe nodes')
#   - Metrics unavailable: Ensure metrics-server is running ('kubectl top nodes')

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/aks-chain-load-test"
CONFIG_FILE="${PROJECT_ROOT}/artifacts/aks-config.env"

# Port allocation: 20100-20106
C_ROUTER_PORT=${C_ROUTER_PORT:-20100}
GO_ROUTER_PORT=${GO_ROUTER_PORT:-20101}
RUST_ROUTER_PORT=${RUST_ROUTER_PORT:-20102}
JAVA_ROUTER_PORT=${JAVA_ROUTER_PORT:-20103}
DOTNET_ROUTER_PORT=${DOTNET_ROUTER_PORT:-20104}
PYTHON_ROUTER_PORT=${PYTHON_ROUTER_PORT:-20105}
RECEIVER_PORT=${RECEIVER_PORT:-20106}

# Duration configuration
CHAIN_DURATION_MS=${CHAIN_DURATION_MS:-1800000}      # 30 minutes
DEFAULT_ROUTER_DURATION=$((CHAIN_DURATION_MS + 60000))  # Sender + 60 seconds buffer
ROUTER_DURATION_MS=${ROUTER_DURATION_MS:-$DEFAULT_ROUTER_DURATION}
DEFAULT_RECEIVER_DURATION=$((ROUTER_DURATION_MS + 60000))  # Routers + 60 seconds buffer
RECEIVER_DURATION_MS=${RECEIVER_DURATION_MS:-$DEFAULT_RECEIVER_DURATION}
CHAIN_TIMEOUT_SEC=$(((RECEIVER_DURATION_MS / 1000) + 100))
ROUTER_TIMEOUT_SEC=$(((ROUTER_DURATION_MS / 1000) + 60))
RECEIVER_ARTIFACT_CONTAINER=${RECEIVER_ARTIFACT_CONTAINER:-receiver-artifact-cache}
RECEIVER_ARTIFACT_IMAGE=${RECEIVER_ARTIFACT_IMAGE:-busybox:1.36}

BITRATE_BPS=${BITRATE_BPS:-1000000}
MONITOR_INTERVAL=${MONITOR_INTERVAL:-1}
PAYLOAD_SIZE=${PAYLOAD_SIZE:-1539}
POD_READY_TIMEOUT=${POD_READY_TIMEOUT:-180}

mkdir -p "${TEST_DIR}" >/dev/null 2>&1

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# Test tracking
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

# Logging functions
log_info() {
    echo -e "${GREEN}[INFO]${NC} $*"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*"
}

log_perf() {
    echo -e "${BLUE}[PERF]${NC} $*"
}

log_progress() {
    echo -e "${CYAN}[PROGRESS]${NC} $*"
}

# Metrics collection functions (from existing test scripts)
collect_proc_metrics() {
    local pod_name="$1"
    local rss_cmd="grep VmRSS /proc/1/status | awk '{print \$2}'"
    local rss_kb
    rss_kb=$(kubectl exec -n "${NAMESPACE}" "${pod_name}" -c udptool -- sh -c "${rss_cmd}" 2>/dev/null || true)
    if [[ -z "${rss_kb}" ]]; then
        echo ""
        return 1
    fi
    awk -v kb="${rss_kb}" 'BEGIN { if (kb == "" || kb == 0) { printf "" } else { printf "%.2f", kb / 1024 } }'
}

get_container_metrics() {
    local pod_name="$1"
    local top_output

    top_output=$(kubectl top pod -n "${NAMESPACE}" "${pod_name}" --containers --no-headers 2>/dev/null || true)
    if [[ -n "${top_output}" ]]; then
        local metrics_line
        metrics_line=$(awk '$1 == "udptool" {print $2","$3; exit}' <<<"${top_output}")
        if [[ -n "${metrics_line}" ]]; then
            echo "${metrics_line}"
            return 0
        fi
    fi

    top_output=$(kubectl top pod -n "${NAMESPACE}" "${pod_name}" --no-headers 2>/dev/null || true)
    if [[ -n "${top_output}" ]]; then
        local cpu_raw mem_raw
        cpu_raw=$(awk '{print $2}' <<<"${top_output}")
        mem_raw=$(awk '{print $3}' <<<"${top_output}")
        echo "${cpu_raw},${mem_raw}"
        return 0
    fi

    local rss_mb
    rss_mb=$(collect_proc_metrics "${pod_name}") || true
    if [[ -n "${rss_mb}" ]]; then
        echo ",${rss_mb}Mi"
        return 0
    fi

    echo ""
    return 1
}

convert_cpu_to_percent() {
    local raw="$1"
    if [[ -z "${raw}" || "${raw}" == "--" ]]; then
        echo ""
        return
    fi
    if [[ "${raw}" == *m ]]; then
        local val="${raw%m}"
        awk -v v="${val}" 'BEGIN { if (v == "") { printf "" } else { printf "%.2f", v / 10 } }'
    else
        awk -v v="${raw}" 'BEGIN { if (v == "") { printf "" } else { printf "%.2f", v * 100 } }'
    fi
}

convert_mem_to_mb() {
    local raw="$1"
    if [[ -z "${raw}" || "${raw}" == "--" ]]; then
        echo ""
        return
    fi
    if [[ "${raw}" == *Ki ]]; then
        local val="${raw%Ki}"
        awk -v v="${val}" 'BEGIN { if (v == "") { printf "" } else { printf "%.2f", v / 1024 } }'
    elif [[ "${raw}" == *Mi ]]; then
        local val="${raw%Mi}"
        awk -v v="${val}" 'BEGIN { if (v == "") { printf "" } else { printf "%.2f", v } }'
    elif [[ "${raw}" == *Gi ]]; then
        local val="${raw%Gi}"
        awk -v v="${val}" 'BEGIN { if (v == "") { printf "" } else { printf "%.2f", v * 1024 } }'
    else
        awk -v v="${raw}" 'BEGIN { if (v == "") { printf "" } else { printf "%.2f", v / (1024 * 1024) } }'
    fi
}

append_top_sample() {
    local pod_name="$1"
    local output_file="$2"
    local role_label="$3"

    local metrics
    metrics=$(get_container_metrics "${pod_name}") || return 1

    local cpu_raw mem_raw
    IFS=',' read -r cpu_raw mem_raw <<<"${metrics}"

    local cpu_percent mem_mb
    cpu_percent=$(convert_cpu_to_percent "${cpu_raw}")
    mem_mb=$(convert_mem_to_mb "${mem_raw}")

    if [[ -z "${cpu_percent}" && -z "${mem_mb}" ]]; then
        return 1
    fi

    echo "$(date +%s),${mem_mb},${cpu_percent},${role_label}" >> "${output_file}"
    return 0
}

monitor_pod_stats() {
    local pod_name="$1"
    local output_file="$2"
    local role_label="$3"

    echo "timestamp,mem_mb,cpu_percent,role" > "${output_file}"
    while kubectl get pod -n "${NAMESPACE}" "${pod_name}" >/dev/null 2>&1; do
        append_top_sample "${pod_name}" "${output_file}" "${role_label}" || true
        sleep "${MONITOR_INTERVAL}"
    done
}

calculate_stats() {
    local monitor_file="$1"
    local metric_col="$2"

    if [[ ! -f "${monitor_file}" ]] || [[ $(wc -l < "${monitor_file}") -le 1 ]]; then
        echo "0,0,0,0"
        return
    fi

    awk -F',' -v col="${metric_col}" '
        NR > 1 && $col != "" {
            sum += $col
            if (count == 0 || $col < min) min = $col
            if ($col > max) max = $col
            count++
        }
        END {
            if (count > 0) {
                printf "%d,%.2f,%.2f,%.2f", count, min, max, sum / count
            } else {
                print "0,0,0,0"
            }
        }
    ' "${monitor_file}"
}

stop_monitor() {
    local monitor_pid="$1"
    if [[ -n "${monitor_pid}" ]]; then
        kill "${monitor_pid}" 2>/dev/null || true
        wait "${monitor_pid}" 2>/dev/null || true
    fi
}

ensure_stats_sample() {
    local pod_name="$1"
    local stats_file="$2"
    local role_label="$3"

    if [[ -f "${stats_file}" ]] && [[ $(wc -l < "${stats_file}") -gt 1 ]]; then
        return 0
    fi

    for _ in {1..5}; do
        if append_top_sample "${pod_name}" "${stats_file}" "${role_label}"; then
            return 0
        fi
        sleep 1
    done

    return 1
}

# Kubectl helper functions
wait_for_pod() {
    local pod_name="$1"
    local timeout="${2:-${POD_READY_TIMEOUT}}"
    log_info "Waiting for pod ${pod_name} to be ready (timeout: ${timeout}s)..."
    if kubectl wait pod -n "${NAMESPACE}" "${pod_name}" --for=condition=Ready --timeout="${timeout}s" >/dev/null 2>&1; then
        return 0
    fi
    log_error "Pod ${pod_name} did not become ready within ${timeout}s"
    kubectl describe pod -n "${NAMESPACE}" "${pod_name}" 2>&1 | tail -20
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
            kubectl logs -n "${NAMESPACE}" "${pod_name}" 2>&1 | tail -50
            return 1
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done
    log_error "Pod ${pod_name} timed out after ${timeout}s (current phase: ${phase})"
    return 1
}

wait_for_container_termination() {
    local pod_name="$1"
    local container_name="$2"
    local timeout="$3"
    local elapsed=0
    local jsonpath_exit jsonpath_reason jsonpath_message jsonpath_waiting

    printf -v jsonpath_exit '{.status.containerStatuses[?(@.name=="%s")].state.terminated.exitCode}' "${container_name}"
    printf -v jsonpath_reason '{.status.containerStatuses[?(@.name=="%s")].state.terminated.reason}' "${container_name}"
    printf -v jsonpath_message '{.status.containerStatuses[?(@.name=="%s")].state.terminated.message}' "${container_name}"
    printf -v jsonpath_waiting '{.status.containerStatuses[?(@.name=="%s")].state.waiting.reason}' "${container_name}"

    while [[ ${elapsed} -lt ${timeout} ]]; do
        if ! kubectl get pod -n "${NAMESPACE}" "${pod_name}" >/dev/null 2>&1; then
            log_error "Pod ${pod_name} not found while waiting for container ${container_name} to finish"
            return 1
        fi

        local exit_code
        exit_code=$(kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath="${jsonpath_exit}" 2>/dev/null || echo "")
        if [[ -n "${exit_code}" && "${exit_code}" != "" ]]; then
            local reason message
            reason=$(kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath="${jsonpath_reason}" 2>/dev/null || echo "")
            message=$(kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath="${jsonpath_message}" 2>/dev/null || echo "")
            if [[ "${exit_code}" != "0" ]]; then
                log_error "Container ${container_name} in pod ${pod_name} failed (exit ${exit_code}, reason: ${reason:-unknown})"
                kubectl logs -n "${NAMESPACE}" "${pod_name}" -c "${container_name}" 2>&1 | tail -50
                [[ -n "${message}" ]] && log_warn "Message: ${message}"
                return 1
            fi
            return 0
        fi

        local waiting_reason
        waiting_reason=$(kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath="${jsonpath_waiting}" 2>/dev/null || echo "")
        if [[ "${waiting_reason}" == "CrashLoopBackOff" ]]; then
            log_error "Container ${container_name} in pod ${pod_name} entered CrashLoopBackOff"
            kubectl logs -n "${NAMESPACE}" "${pod_name}" -c "${container_name}" 2>&1 | tail -50
            return 1
        fi

        sleep 2
        elapsed=$((elapsed + 2))
    done

    log_error "Container ${container_name} in pod ${pod_name} did not terminate within ${timeout}s"
    return 1
}

get_pod_ip() {
    local pod_name="$1"
    kubectl get pod -n "${NAMESPACE}" "${pod_name}" -o jsonpath='{.status.podIP}' 2>/dev/null
}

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

collect_pod_logs() {
    local pod_name="$1"
    local output_file="$2"
    local container_name="${3:-udptool}"
    if kubectl get pod -n "${NAMESPACE}" "${pod_name}" >/dev/null 2>&1; then
        kubectl logs -n "${NAMESPACE}" "${pod_name}" -c "${container_name}" 2>&1 >"${output_file}" || true
    else
        echo '{"error": "pod not found or already deleted"}' > "${output_file}"
    fi
}

sanitize_payload_file() {
    local source_file="$1"
    local sanitized_file="$2"

    if [[ ! -f "${source_file}" ]]; then
        return 1
    fi

    local first_line second_line
    first_line=$(sed -n '1p' "${source_file}" 2>/dev/null || true)
    second_line=$(sed -n '2p' "${source_file}" 2>/dev/null || true)

    if [[ "${first_line}" == FILE:* && "${second_line}" == LENGTH:* ]]; then
        tail -n +3 "${source_file}" > "${sanitized_file}"
        return 0
    fi

    return 2
}

extract_metric() {
    local log_file="$1"
    local key="$2"
    local default_value="$3"
    grep -o '{.*}' "${log_file}" | tail -n1 | jq -r ".${key}" 2>/dev/null || echo "${default_value}"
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
            log_error "Unknown language: ${lang}"
            return 1
            ;;
    esac
}

# Test payload creation
create_test_payload() {
    local payload_file="${TEST_DIR}/chain_payload.txt"
    if [[ ! -f "${payload_file}" ]]; then
        echo "Creating chain benchmark test payload (${PAYLOAD_SIZE} bytes target)..." >&2
        cat > "${payload_file}" <<'EOF'
AKS UDP Chain Benchmark
=======================

Sender -> C -> Go -> Rust -> Java -> DotNet -> Python -> Receiver

This payload is transmitted repeatedly for 30 minutes to measure
routing performance across multiple language implementations.

Segment 1: Lorem ipsum dolor sit amet, consectetur adipiscing elit.
Segment 2: Sed do eiusmod tempor incididunt ut labore et dolore magna.
Segment 3: Ut enim ad minim veniam, quis nostrud exercitation ullamco.
Segment 4: Duis aute irure dolor in reprehenderit in voluptate velit.
Segment 5: Excepteur sint occaecat cupidatat non proident sunt in culpa.
Segment 6: Nemo enim ipsam voluptatem quia voluptas sit aspernatur aut.
Segment 7: Neque porro quisquam est qui dolorem ipsum quia dolor sit.
Segment 8: Ut enim ad minima veniam quis nostrum exercitationem ullam.
Segment 9: Quis autem vel eum iure reprehenderit qui in ea voluptate.
Segment 10: At vero eos et accusamus et iusto odio dignissimos ducimus.
Segment 11: Et harum quidem rerum facilis est et expedita distinctio.
Segment 12: Nam libero tempore cum soluta nobis est eligendi optio.
Segment 13: Temporibus autem quibusdam et aut officiis debitis aut.
Segment 14: Itaque earum rerum hic tenetur a sapiente delectus ut aut.
Segment 15: Sed ut perspiciatis unde omnis iste natus error sit.
Segment 16: Accusantium doloremque laudantium totam rem aperiam eaque.
Segment 17: Nemo enim ipsam voluptatem quia voluptas sit aspernatur.
Segment 18: Neque porro quisquam est qui dolorem ipsum quia dolor sit.
Segment 19: Ut enim ad minima veniam quis nostrum exercitationem ullam.
Segment 20: Quis autem vel eum iure reprehenderit qui in ea voluptate.

End of chain benchmark payload.
EOF
    fi
    
    echo "${payload_file}"
}

# Configuration validation
if [[ ! -f "${CONFIG_FILE}" ]]; then
    log_error "Config file not found: ${CONFIG_FILE}"
    log_error "Please ensure artifacts/aks-config.env exists with ACR_LOGIN_SERVER and NAMESPACE"
    exit 1
fi

source "${CONFIG_FILE}"

if [[ -z "${ACR_LOGIN_SERVER:-}" || -z "${NAMESPACE:-}" ]]; then
    log_error "Required values missing in ${CONFIG_FILE}"
    log_error "Expected: ACR_LOGIN_SERVER and NAMESPACE variables"
    exit 1
fi

# Cleanup function
cleanup() {
    log_info "Cleaning up chain benchmark pods..."
    kubectl delete pods -n "${NAMESPACE}" -l test-run=chain-load --ignore-not-found=true >/dev/null 2>&1 || true
}

trap cleanup EXIT INT TERM

# Main execution
main() {
    log_info "AKS UDP Chain Benchmark Suite"
    log_info "======================================="
    log_info "Chain sequence: C -> Go -> Rust -> Java -> DotNet -> Python"
    log_info "Target bitrate: ${BITRATE_BPS} bps ($((BITRATE_BPS / 1000)) kbps)"
    log_info "Chain duration: $((CHAIN_DURATION_MS / 1000)) seconds ($((CHAIN_DURATION_MS / 60000)) minutes)"
    log_info "Router duration: ${ROUTER_DURATION_MS} ms"
    log_info "Receiver duration: ${RECEIVER_DURATION_MS} ms"
    echo ""

    # Prerequisites check
    if ! command -v kubectl >/dev/null 2>&1; then
        log_error "kubectl not found in PATH"
        exit 1
    fi

    if ! kubectl cluster-info >/dev/null 2>&1; then
        log_error "Cannot reach Kubernetes cluster"
        exit 1
    fi

    if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
        log_error "Namespace '${NAMESPACE}' does not exist"
        exit 1
    fi

    # Create test payload and ConfigMap
    local payload_file
    payload_file=$(create_test_payload)
    local actual_size=$(wc -c < "${payload_file}")
    log_info "Payload file: ${payload_file} (${actual_size} bytes)"
    
    local payload_checksum
    payload_checksum=$(sha256sum "${payload_file}" | awk '{print $1}')
    log_info "Expected checksum: ${payload_checksum}"
    echo ""

    local configmap_name="udptool-chain-test-data"
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1 || true
    if ! kubectl create configmap -n "${NAMESPACE}" "${configmap_name}" --from-file=input.dat="${payload_file}" >/dev/null 2>&1; then
        log_error "Failed to create ConfigMap '${configmap_name}'"
        exit 1
    fi
    log_info "ConfigMap '${configmap_name}' created"
    echo ""

    # Pod names
    local pod_receiver="udp-chain-recv-c"
    local pod_python_router="udp-chain-route-python"
    local pod_dotnet_router="udp-chain-route-dotnet"
    local pod_java_router="udp-chain-route-java"
    local pod_rust_router="udp-chain-route-rust"
    local pod_go_router="udp-chain-route-go"
    local pod_c_router="udp-chain-route-c"
    local pod_sender="udp-chain-send-c"

    # Log files
    local recv_log="${TEST_DIR}/receiver.log"
    local python_router_log="${TEST_DIR}/python-router.log"
    local dotnet_router_log="${TEST_DIR}/dotnet-router.log"
    local java_router_log="${TEST_DIR}/java-router.log"
    local rust_router_log="${TEST_DIR}/rust-router.log"
    local go_router_log="${TEST_DIR}/go-router.log"
    local c_router_log="${TEST_DIR}/c-router.log"
    local send_log="${TEST_DIR}/sender.log"
    local received_file="${TEST_DIR}/received_output.dat"
    local sanitized_file="${TEST_DIR}/received_output_payload.dat"

    # Stats files
    local recv_stats="${TEST_DIR}/receiver_stats.csv"
    local python_router_stats="${TEST_DIR}/python-router_stats.csv"
    local dotnet_router_stats="${TEST_DIR}/dotnet-router_stats.csv"
    local java_router_stats="${TEST_DIR}/java-router_stats.csv"
    local rust_router_stats="${TEST_DIR}/rust-router_stats.csv"
    local go_router_stats="${TEST_DIR}/go-router_stats.csv"
    local c_router_stats="${TEST_DIR}/c-router_stats.csv"
    local send_stats="${TEST_DIR}/sender_stats.csv"

    # Clean up any existing pods and artifacts
    delete_pod_if_exists "${pod_receiver}"
    delete_pod_if_exists "${pod_python_router}"
    delete_pod_if_exists "${pod_dotnet_router}"
    delete_pod_if_exists "${pod_java_router}"
    delete_pod_if_exists "${pod_rust_router}"
    delete_pod_if_exists "${pod_go_router}"
    delete_pod_if_exists "${pod_c_router}"
    delete_pod_if_exists "${pod_sender}"

    rm -f "${recv_log}" "${python_router_log}" "${dotnet_router_log}" "${java_router_log}" \
          "${rust_router_log}" "${go_router_log}" "${c_router_log}" "${send_log}" \
          "${recv_stats}" "${python_router_stats}" "${dotnet_router_stats}" "${java_router_stats}" \
          "${rust_router_stats}" "${go_router_stats}" "${c_router_stats}" "${send_stats}" \
          "${received_file}" "${sanitized_file}"

    # Deploy pods in reverse order (receiver first, sender last)
        log_progress "Deploying receiver pod..."
        cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_receiver}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: c
    role: receiver
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language c)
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
    - "0"
    - --durationms
    - "${RECEIVER_DURATION_MS}"
    volumeMounts:
    - name: workspace
      mountPath: /workspace
  - name: ${RECEIVER_ARTIFACT_CONTAINER}
    image: ${RECEIVER_ARTIFACT_IMAGE}
    imagePullPolicy: IfNotPresent
    command:
    - /bin/sh
    - -c
    - "while true; do sleep 3600; done"
    volumeMounts:
    - name: workspace
      mountPath: /workspace
  volumes:
  - name: workspace
    emptyDir: {}
EOF

    if ! wait_for_pod "${pod_receiver}"; then
        log_error "Receiver pod failed to start"
        exit 1
    fi

    local receiver_ip
    receiver_ip=$(get_pod_ip "${pod_receiver}")
    if [[ -z "${receiver_ip}" ]]; then
        log_error "Unable to resolve receiver IP"
        exit 1
    fi
    log_info "Receiver IP: ${receiver_ip}"

    monitor_pod_stats "${pod_receiver}" "${recv_stats}" "receiver" &
    local recv_monitor_pid=$!

    sleep 2

    # Python router (position 5, last router in chain)
    log_progress "Deploying Python router (position 5)..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_python_router}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: python
    role: router
    position: "5"
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language python)
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:${PYTHON_ROUTER_PORT}
    - --output-address
    - ${receiver_ip}:${RECEIVER_PORT}
    - --durationms
    - "${ROUTER_DURATION_MS}"
EOF

    if ! wait_for_pod "${pod_python_router}"; then
        log_error "Python router pod failed to start"
        exit 1
    fi

    local python_router_ip
    python_router_ip=$(get_pod_ip "${pod_python_router}")
    if [[ -z "${python_router_ip}" ]]; then
        log_error "Unable to resolve Python router IP"
        exit 1
    fi
    log_info "Python router IP: ${python_router_ip}"

    monitor_pod_stats "${pod_python_router}" "${python_router_stats}" "router" &
    local python_router_monitor_pid=$!

    sleep 2

    # DotNet router (position 4)
    log_progress "Deploying DotNet router (position 4)..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_dotnet_router}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: dotnet
    role: router
    position: "4"
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language dotnet)
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:${DOTNET_ROUTER_PORT}
    - --output-address
    - ${python_router_ip}:${PYTHON_ROUTER_PORT}
    - --durationms
    - "${ROUTER_DURATION_MS}"
EOF

    if ! wait_for_pod "${pod_dotnet_router}"; then
        log_error "DotNet router pod failed to start"
        exit 1
    fi

    local dotnet_router_ip
    dotnet_router_ip=$(get_pod_ip "${pod_dotnet_router}")
    if [[ -z "${dotnet_router_ip}" ]]; then
        log_error "Unable to resolve DotNet router IP"
        exit 1
    fi
    log_info "DotNet router IP: ${dotnet_router_ip}"

    monitor_pod_stats "${pod_dotnet_router}" "${dotnet_router_stats}" "router" &
    local dotnet_router_monitor_pid=$!

    sleep 2

    # Java router (position 3)
    log_progress "Deploying Java router (position 3)..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_java_router}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: java
    role: router
    position: "3"
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language java)
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:${JAVA_ROUTER_PORT}
    - --output-address
    - ${dotnet_router_ip}:${DOTNET_ROUTER_PORT}
    - --durationms
    - "${ROUTER_DURATION_MS}"
EOF

    if ! wait_for_pod "${pod_java_router}"; then
        log_error "Java router pod failed to start"
        exit 1
    fi

    local java_router_ip
    java_router_ip=$(get_pod_ip "${pod_java_router}")
    if [[ -z "${java_router_ip}" ]]; then
        log_error "Unable to resolve Java router IP"
        exit 1
    fi
    log_info "Java router IP: ${java_router_ip}"

    monitor_pod_stats "${pod_java_router}" "${java_router_stats}" "router" &
    local java_router_monitor_pid=$!

    sleep 2

    # Rust router (position 2)
    log_progress "Deploying Rust router (position 2)..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_rust_router}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: rust
    role: router
    position: "2"
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language rust)
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:${RUST_ROUTER_PORT}
    - --output-address
    - ${java_router_ip}:${JAVA_ROUTER_PORT}
    - --durationms
    - "${ROUTER_DURATION_MS}"
EOF

    if ! wait_for_pod "${pod_rust_router}"; then
        log_error "Rust router pod failed to start"
        exit 1
    fi

    local rust_router_ip
    rust_router_ip=$(get_pod_ip "${pod_rust_router}")
    if [[ -z "${rust_router_ip}" ]]; then
        log_error "Unable to resolve Rust router IP"
        exit 1
    fi
    log_info "Rust router IP: ${rust_router_ip}"

    monitor_pod_stats "${pod_rust_router}" "${rust_router_stats}" "router" &
    local rust_router_monitor_pid=$!

    sleep 2

    # Go router (position 1)
    log_progress "Deploying Go router (position 1)..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_go_router}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: go
    role: router
    position: "1"
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language go)
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:${GO_ROUTER_PORT}
    - --output-address
    - ${rust_router_ip}:${RUST_ROUTER_PORT}
    - --durationms
    - "${ROUTER_DURATION_MS}"
EOF

    if ! wait_for_pod "${pod_go_router}"; then
        log_error "Go router pod failed to start"
        exit 1
    fi

    local go_router_ip
    go_router_ip=$(get_pod_ip "${pod_go_router}")
    if [[ -z "${go_router_ip}" ]]; then
        log_error "Unable to resolve Go router IP"
        exit 1
    fi
    log_info "Go router IP: ${go_router_ip}"

    monitor_pod_stats "${pod_go_router}" "${go_router_stats}" "router" &
    local go_router_monitor_pid=$!

    sleep 2

    # C router (position 0, first router in chain)
    log_progress "Deploying C router (position 0)..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_c_router}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: c
    role: router
    position: "0"
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language c)
    imagePullPolicy: Always
    command:
    - /usr/local/bin/udptool
    args:
    - --route
    - --input-address
    - 0.0.0.0:${C_ROUTER_PORT}
    - --output-address
    - ${go_router_ip}:${GO_ROUTER_PORT}
    - --durationms
    - "${ROUTER_DURATION_MS}"
EOF

    if ! wait_for_pod "${pod_c_router}"; then
        log_error "C router pod failed to start"
        exit 1
    fi

    local c_router_ip
    c_router_ip=$(get_pod_ip "${pod_c_router}")
    if [[ -z "${c_router_ip}" ]]; then
        log_error "Unable to resolve C router IP"
        exit 1
    fi
    log_info "C router IP: ${c_router_ip}"

    monitor_pod_stats "${pod_c_router}" "${c_router_stats}" "router" &
    local c_router_monitor_pid=$!

    sleep 2

    # Sender (starts the chain)
    log_progress "Deploying sender pod..."
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_sender}
  namespace: ${NAMESPACE}
  labels:
    app: udptool
    language: c
    role: sender
    test-run: chain-load
spec:
  restartPolicy: Never
  containers:
  - name: udptool
    image: $(get_image_for_language c)
    imagePullPolicy: Always
    command: ["/bin/sh", "-c"]
    args:
    - "sleep 1 && /usr/local/bin/udptool --send --file /data/input.dat --address ${c_router_ip}:${C_ROUTER_PORT} --counter 0 --durationms ${CHAIN_DURATION_MS} --bitrate ${BITRATE_BPS}"
    volumeMounts:
    - name: test-data
      mountPath: /data
      readOnly: true
  volumes:
  - name: test-data
    configMap:
      name: ${configmap_name}
EOF

    if ! wait_for_pod "${pod_sender}"; then
        log_error "Sender pod failed to start"
        exit 1
    fi

    local sender_ip
    sender_ip=$(get_pod_ip "${pod_sender}")
    log_info "Sender IP: ${sender_ip}"

    monitor_pod_stats "${pod_sender}" "${send_stats}" "sender" &
    local send_monitor_pid=$!

    echo ""
    log_info "All 8 pods deployed successfully"
    log_info "Running chain benchmark for $((CHAIN_DURATION_MS / 1000)) seconds ($((CHAIN_DURATION_MS / 60000)) minutes)..."
    log_info "Monitoring metrics (${MONITOR_INTERVAL}-second interval)..."
    echo ""

    # Wait for test completion
    local test_failed=false
    local routers_to_force_delete=()
    local start_time=$(date +%s)

    if ! wait_for_pod_completion "${pod_sender}" "${CHAIN_TIMEOUT_SEC}"; then
        log_error "Sender did not complete successfully"
        test_failed=true
    else
        log_progress "Sender completed"
    fi

    # Wait for routers; defer forced deletion so we can capture logs
    for pod_name in "${pod_c_router}" "${pod_go_router}" "${pod_rust_router}" "${pod_java_router}" "${pod_dotnet_router}" "${pod_python_router}"; do
        if ! wait_for_pod_completion "${pod_name}" "${ROUTER_TIMEOUT_SEC}"; then
            log_warn "${pod_name} still running or failed; will force delete after log capture"
            routers_to_force_delete+=("${pod_name}")
        else
            log_progress "${pod_name} completed"
        fi
    done

    if ! wait_for_container_termination "${pod_receiver}" "udptool" "${CHAIN_TIMEOUT_SEC}"; then
        log_error "Receiver did not complete successfully"
        test_failed=true
    else
        log_progress "Receiver processing completed"
    fi

    log_info "Copying output file from receiver sidecar..."
    # Use relative path to avoid tar warnings about stripping leading '/'
    if kubectl cp -c "${RECEIVER_ARTIFACT_CONTAINER}" "${NAMESPACE}/${pod_receiver}:workspace/output.dat" "${received_file}" 2>/dev/null; then
        log_info "Receiver output copied to ${received_file}"
    else
        log_warn "Could not copy output file from receiver sidecar container (${RECEIVER_ARTIFACT_CONTAINER})"
    fi

    local end_time=$(date +%s)
    local total_elapsed=$((end_time - start_time))

    # Stop all monitoring processes
    stop_monitor "${send_monitor_pid}"
    stop_monitor "${c_router_monitor_pid}"
    stop_monitor "${go_router_monitor_pid}"
    stop_monitor "${rust_router_monitor_pid}"
    stop_monitor "${java_router_monitor_pid}"
    stop_monitor "${dotnet_router_monitor_pid}"
    stop_monitor "${python_router_monitor_pid}"
    stop_monitor "${recv_monitor_pid}"

    # Ensure final metrics samples
    ensure_stats_sample "${pod_sender}" "${send_stats}" "sender" || log_warn "Sender metrics unavailable"
    ensure_stats_sample "${pod_c_router}" "${c_router_stats}" "router" || log_warn "C router metrics unavailable"
    ensure_stats_sample "${pod_go_router}" "${go_router_stats}" "router" || log_warn "Go router metrics unavailable"
    ensure_stats_sample "${pod_rust_router}" "${rust_router_stats}" "router" || log_warn "Rust router metrics unavailable"
    ensure_stats_sample "${pod_java_router}" "${java_router_stats}" "router" || log_warn "Java router metrics unavailable"
    ensure_stats_sample "${pod_dotnet_router}" "${dotnet_router_stats}" "router" || log_warn "DotNet router metrics unavailable"
    ensure_stats_sample "${pod_python_router}" "${python_router_stats}" "router" || log_warn "Python router metrics unavailable"
    ensure_stats_sample "${pod_receiver}" "${recv_stats}" "receiver" || log_warn "Receiver metrics unavailable"

    echo ""
    log_info "Collecting logs and metrics..."

    # Collect logs
    collect_pod_logs "${pod_sender}" "${send_log}"
    collect_pod_logs "${pod_c_router}" "${c_router_log}"
    collect_pod_logs "${pod_go_router}" "${go_router_log}"
    collect_pod_logs "${pod_rust_router}" "${rust_router_log}"
    collect_pod_logs "${pod_java_router}" "${java_router_log}"
    collect_pod_logs "${pod_dotnet_router}" "${dotnet_router_log}"
    collect_pod_logs "${pod_python_router}" "${python_router_log}"
    collect_pod_logs "${pod_receiver}" "${recv_log}"

    if [[ ${#routers_to_force_delete[@]} -gt 0 ]]; then
        log_warn "Force deleting ${#routers_to_force_delete[@]} router pod(s) after log collection"
        for pod_name in "${routers_to_force_delete[@]}"; do
            kubectl delete pod -n "${NAMESPACE}" "${pod_name}" --force --grace-period=0 >/dev/null 2>&1 || true
        done
    fi

    # Data integrity check
    echo ""
    log_info "Data Integrity Check"
    log_info "──────────────────────────────────"
    log_info "Expected checksum: ${payload_checksum}"

    local actual_checksum="FAILED"
    local integrity_file="${received_file}"

    if [[ -f "${received_file}" ]]; then
        if sanitize_payload_file "${received_file}" "${sanitized_file}"; then
            integrity_file="${sanitized_file}"
            log_info "Stripped udptool headers; checksum will use payload-only file ${sanitized_file}"
        fi

        actual_checksum=$(sha256sum "${integrity_file}" 2>/dev/null | awk '{print $1}' || echo "FAILED")
        log_info "Actual checksum:   ${actual_checksum}"
    else
        log_warn "Received file not found at ${received_file}"
        log_info "Actual checksum:   FAILED (file not copied)"
    fi

    local data_integrity_status="fail"
    if [[ "${actual_checksum}" == "${payload_checksum}" ]]; then
        log_info "${GREEN}✓ Data integrity validated: checksums match${NC}"
        data_integrity_status="pass"
    else
        log_error "✗ Data integrity failed: checksum mismatch"
        test_failed=true
    fi

    # Extract metrics from logs
    local send_bytes send_elapsed send_files
    send_bytes=$(extract_metric "${send_log}" "bytes_sent" "0")
    send_elapsed=$(extract_metric "${send_log}" "elapsed_ms" "0")
    send_files=$(extract_metric "${send_log}" "files_processed" "0")

    local c_router_bytes c_router_packets c_router_elapsed
    c_router_bytes=$(extract_metric "${c_router_log}" "bytes_forwarded" "0")
    c_router_packets=$(extract_metric "${c_router_log}" "packets_forwarded" "0")
    c_router_elapsed=$(extract_metric "${c_router_log}" "elapsed_ms" "0")

    local go_router_bytes go_router_packets go_router_elapsed
    go_router_bytes=$(extract_metric "${go_router_log}" "bytes_forwarded" "0")
    go_router_packets=$(extract_metric "${go_router_log}" "packets_forwarded" "0")
    go_router_elapsed=$(extract_metric "${go_router_log}" "elapsed_ms" "0")

    local rust_router_bytes rust_router_packets rust_router_elapsed
    rust_router_bytes=$(extract_metric "${rust_router_log}" "bytes_forwarded" "0")
    rust_router_packets=$(extract_metric "${rust_router_log}" "packets_forwarded" "0")
    rust_router_elapsed=$(extract_metric "${rust_router_log}" "elapsed_ms" "0")

    local java_router_bytes java_router_packets java_router_elapsed
    java_router_bytes=$(extract_metric "${java_router_log}" "bytes_forwarded" "0")
    java_router_packets=$(extract_metric "${java_router_log}" "packets_forwarded" "0")
    java_router_elapsed=$(extract_metric "${java_router_log}" "elapsed_ms" "0")

    local dotnet_router_bytes dotnet_router_packets dotnet_router_elapsed
    dotnet_router_bytes=$(extract_metric "${dotnet_router_log}" "bytes_forwarded" "0")
    dotnet_router_packets=$(extract_metric "${dotnet_router_log}" "packets_forwarded" "0")
    dotnet_router_elapsed=$(extract_metric "${dotnet_router_log}" "elapsed_ms" "0")

    local python_router_bytes python_router_packets python_router_elapsed
    python_router_bytes=$(extract_metric "${python_router_log}" "bytes_forwarded" "0")
    python_router_packets=$(extract_metric "${python_router_log}" "packets_forwarded" "0")
    python_router_elapsed=$(extract_metric "${python_router_log}" "elapsed_ms" "0")

    local recv_bytes recv_elapsed recv_files
    recv_bytes=$(extract_metric "${recv_log}" "bytes_received" "0")
    recv_elapsed=$(extract_metric "${recv_log}" "elapsed_ms" "0")
    recv_files=$(extract_metric "${recv_log}" "files_processed" "0")

    # Calculate bitrates and packet loss
    local send_bitrate="0"
    if [[ "${send_elapsed}" != "0" ]]; then
        send_bitrate=$(awk "BEGIN {printf \"%.2f\", (${send_bytes} * 8 * 1000) / ${send_elapsed}}")
    fi

    local recv_bitrate="0"
    local recv_duration_sec=$((CHAIN_DURATION_MS / 1000))
    if [[ ${recv_duration_sec} -gt 0 && "${recv_bytes}" != "0" ]]; then
        recv_bitrate=$(awk "BEGIN {printf \"%.2f\", (${recv_bytes} * 8) / ${recv_duration_sec}}")
    fi

    local packet_loss_percent="0"
    if [[ "${send_bytes}" != "0" ]]; then
        packet_loss_percent=$(awk "BEGIN {printf \"%.2f\", (1 - ${recv_bytes} / ${send_bytes}) * 100}")
    fi
    log_info "Packet loss: ${packet_loss_percent}%"
    echo ""

    # Calculate resource statistics
    IFS=, read -r send_mem_samples send_mem_min send_mem_max send_mem_avg <<<"$(calculate_stats "${send_stats}" 2)"
    IFS=, read -r send_cpu_samples send_cpu_min send_cpu_max send_cpu_avg <<<"$(calculate_stats "${send_stats}" 3)"

    IFS=, read -r c_router_mem_samples c_router_mem_min c_router_mem_max c_router_mem_avg <<<"$(calculate_stats "${c_router_stats}" 2)"
    IFS=, read -r c_router_cpu_samples c_router_cpu_min c_router_cpu_max c_router_cpu_avg <<<"$(calculate_stats "${c_router_stats}" 3)"

    IFS=, read -r go_router_mem_samples go_router_mem_min go_router_mem_max go_router_mem_avg <<<"$(calculate_stats "${go_router_stats}" 2)"
    IFS=, read -r go_router_cpu_samples go_router_cpu_min go_router_cpu_max go_router_cpu_avg <<<"$(calculate_stats "${go_router_stats}" 3)"

    IFS=, read -r rust_router_mem_samples rust_router_mem_min rust_router_mem_max rust_router_mem_avg <<<"$(calculate_stats "${rust_router_stats}" 2)"
    IFS=, read -r rust_router_cpu_samples rust_router_cpu_min rust_router_cpu_max rust_router_cpu_avg <<<"$(calculate_stats "${rust_router_stats}" 3)"

    IFS=, read -r java_router_mem_samples java_router_mem_min java_router_mem_max java_router_mem_avg <<<"$(calculate_stats "${java_router_stats}" 2)"
    IFS=, read -r java_router_cpu_samples java_router_cpu_min java_router_cpu_max java_router_cpu_avg <<<"$(calculate_stats "${java_router_stats}" 3)"

    IFS=, read -r dotnet_router_mem_samples dotnet_router_mem_min dotnet_router_mem_max dotnet_router_mem_avg <<<"$(calculate_stats "${dotnet_router_stats}" 2)"
    IFS=, read -r dotnet_router_cpu_samples dotnet_router_cpu_min dotnet_router_cpu_max dotnet_router_cpu_avg <<<"$(calculate_stats "${dotnet_router_stats}" 3)"

    IFS=, read -r python_router_mem_samples python_router_mem_min python_router_mem_max python_router_mem_avg <<<"$(calculate_stats "${python_router_stats}" 2)"
    IFS=, read -r python_router_cpu_samples python_router_cpu_min python_router_cpu_max python_router_cpu_avg <<<"$(calculate_stats "${python_router_stats}" 3)"

    IFS=, read -r recv_mem_samples recv_mem_min recv_mem_max recv_mem_avg <<<"$(calculate_stats "${recv_stats}" 2)"
    IFS=, read -r recv_cpu_samples recv_cpu_min recv_cpu_max recv_cpu_avg <<<"$(calculate_stats "${recv_stats}" 3)"

    # Calculate chain efficiency and latency
    local chain_efficiency="0"
    if [[ "${send_bytes}" != "0" ]]; then
        chain_efficiency=$(awk "BEGIN {printf \"%.2f\", (${recv_bytes} / ${send_bytes}) * 100}")
    fi

    local end_to_end_latency_ms=$((recv_elapsed > send_elapsed ? recv_elapsed - send_elapsed : 0))

    # Generate JSON summary
    local summary_file="${TEST_DIR}/chain_summary.json"
    cat > "${summary_file}" <<EOF
{
  "test_suite": "aks-chain-benchmark",
  "chain_duration_ms": ${CHAIN_DURATION_MS},
  "router_duration_ms": ${ROUTER_DURATION_MS},
  "receiver_duration_ms": ${RECEIVER_DURATION_MS},
  "target_bitrate_bps": ${BITRATE_BPS},
  "router_sequence": ["c", "go", "rust", "java", "dotnet", "python"],
  "timestamp": "$(date -Iseconds)",
  "data_integrity": {
    "expected_checksum": "${payload_checksum}",
    "actual_checksum": "${actual_checksum}",
    "status": "${data_integrity_status}",
    "packet_loss_percent": ${packet_loss_percent}
  },
  "sender": {
    "bytes_sent": ${send_bytes},
    "files_sent": ${send_files},
    "elapsed_ms": ${send_elapsed},
    "bitrate_bps": ${send_bitrate},
    "memory_mb": {
      "min": ${send_mem_min:-null},
      "max": ${send_mem_max:-null},
      "avg": ${send_mem_avg:-null}
    },
    "cpu_percent": {
      "min": ${send_cpu_min:-null},
      "max": ${send_cpu_max:-null},
      "avg": ${send_cpu_avg:-null}
    }
  },
  "routers": [
    {
      "language": "c",
      "position": 0,
      "bytes_received": ${c_router_bytes},
      "bytes_forwarded": ${c_router_bytes},
      "packets_forwarded": ${c_router_packets},
      "elapsed_ms": ${c_router_elapsed},
      "memory_mb": {
        "min": ${c_router_mem_min:-null},
        "max": ${c_router_mem_max:-null},
        "avg": ${c_router_mem_avg:-null}
      },
      "cpu_percent": {
        "min": ${c_router_cpu_min:-null},
        "max": ${c_router_cpu_max:-null},
        "avg": ${c_router_cpu_avg:-null}
      }
    },
    {
      "language": "go",
      "position": 1,
      "bytes_received": ${go_router_bytes},
      "bytes_forwarded": ${go_router_bytes},
      "packets_forwarded": ${go_router_packets},
      "elapsed_ms": ${go_router_elapsed},
      "memory_mb": {
        "min": ${go_router_mem_min:-null},
        "max": ${go_router_mem_max:-null},
        "avg": ${go_router_mem_avg:-null}
      },
      "cpu_percent": {
        "min": ${go_router_cpu_min:-null},
        "max": ${go_router_cpu_max:-null},
        "avg": ${go_router_cpu_avg:-null}
      }
    },
    {
      "language": "rust",
      "position": 2,
      "bytes_received": ${rust_router_bytes},
      "bytes_forwarded": ${rust_router_bytes},
      "packets_forwarded": ${rust_router_packets},
      "elapsed_ms": ${rust_router_elapsed},
      "memory_mb": {
        "min": ${rust_router_mem_min:-null},
        "max": ${rust_router_mem_max:-null},
        "avg": ${rust_router_mem_avg:-null}
      },
      "cpu_percent": {
        "min": ${rust_router_cpu_min:-null},
        "max": ${rust_router_cpu_max:-null},
        "avg": ${rust_router_cpu_avg:-null}
      }
    },
    {
      "language": "java",
      "position": 3,
      "bytes_received": ${java_router_bytes},
      "bytes_forwarded": ${java_router_bytes},
      "packets_forwarded": ${java_router_packets},
      "elapsed_ms": ${java_router_elapsed},
      "memory_mb": {
        "min": ${java_router_mem_min:-null},
        "max": ${java_router_mem_max:-null},
        "avg": ${java_router_mem_avg:-null}
      },
      "cpu_percent": {
        "min": ${java_router_cpu_min:-null},
        "max": ${java_router_cpu_max:-null},
        "avg": ${java_router_cpu_avg:-null}
      }
    },
    {
      "language": "dotnet",
      "position": 4,
      "bytes_received": ${dotnet_router_bytes},
      "bytes_forwarded": ${dotnet_router_bytes},
      "packets_forwarded": ${dotnet_router_packets},
      "elapsed_ms": ${dotnet_router_elapsed},
      "memory_mb": {
        "min": ${dotnet_router_mem_min:-null},
        "max": ${dotnet_router_mem_max:-null},
        "avg": ${dotnet_router_mem_avg:-null}
      },
      "cpu_percent": {
        "min": ${dotnet_router_cpu_min:-null},
        "max": ${dotnet_router_cpu_max:-null},
        "avg": ${dotnet_router_cpu_avg:-null}
      }
    },
    {
      "language": "python",
      "position": 5,
      "bytes_received": ${python_router_bytes},
      "bytes_forwarded": ${python_router_bytes},
      "packets_forwarded": ${python_router_packets},
      "elapsed_ms": ${python_router_elapsed},
      "memory_mb": {
        "min": ${python_router_mem_min:-null},
        "max": ${python_router_mem_max:-null},
        "avg": ${python_router_mem_avg:-null}
      },
      "cpu_percent": {
        "min": ${python_router_cpu_min:-null},
        "max": ${python_router_cpu_max:-null},
        "avg": ${python_router_cpu_avg:-null}
      }
    }
  ],
  "receiver": {
    "bytes_received": ${recv_bytes},
    "files_received": ${recv_files},
    "elapsed_ms": ${recv_elapsed},
    "bitrate_bps": ${recv_bitrate},
    "memory_mb": {
      "min": ${recv_mem_min:-null},
      "max": ${recv_mem_max:-null},
      "avg": ${recv_mem_avg:-null}
    },
    "cpu_percent": {
      "min": ${recv_cpu_min:-null},
      "max": ${recv_cpu_max:-null},
      "avg": ${recv_cpu_avg:-null}
    }
  },
  "summary": {
    "total_throughput_bps": ${recv_bitrate},
    "end_to_end_latency_ms": ${end_to_end_latency_ms},
    "total_packets_sent": ${send_files},
    "total_packets_received": ${recv_files},
    "chain_efficiency_percent": ${chain_efficiency}
  }
}
EOF

    # Display performance summary
    echo ""
    log_perf "Chain Performance Summary"
    log_perf "──────────────────────────────────"
    log_perf "Sender:        ${send_mem_avg:-N/A} MB avg,  ${send_cpu_avg:-N/A}% CPU,  ${send_bitrate} bps"
    log_perf "C Router:      ${c_router_mem_avg:-N/A} MB avg,  ${c_router_cpu_avg:-N/A}% CPU,  ${c_router_packets} packets"
    log_perf "Go Router:     ${go_router_mem_avg:-N/A} MB avg,  ${go_router_cpu_avg:-N/A}% CPU,  ${go_router_packets} packets"
    log_perf "Rust Router:   ${rust_router_mem_avg:-N/A} MB avg,  ${rust_router_cpu_avg:-N/A}% CPU,  ${rust_router_packets} packets"
    log_perf "Java Router:   ${java_router_mem_avg:-N/A} MB avg,  ${java_router_cpu_avg:-N/A}% CPU,  ${java_router_packets} packets"
    log_perf "DotNet Router: ${dotnet_router_mem_avg:-N/A} MB avg,  ${dotnet_router_cpu_avg:-N/A}% CPU,  ${dotnet_router_packets} packets"
    log_perf "Python Router: ${python_router_mem_avg:-N/A} MB avg,  ${python_router_cpu_avg:-N/A}% CPU,  ${python_router_packets} packets"
    log_perf "Receiver:      ${recv_mem_avg:-N/A} MB avg,  ${recv_cpu_avg:-N/A}% CPU,  ${recv_bitrate} bps"
    log_perf "──────────────────────────────────"
    log_perf "Chain Efficiency: ${chain_efficiency}%"
    log_perf "End-to-End Latency: ${end_to_end_latency_ms} ms"
    log_perf "Total Throughput: ${recv_bitrate} bps"
    echo ""

    log_info "Results exported to: ${summary_file}"
    echo ""

    # Cleanup ConfigMap
    kubectl delete configmap -n "${NAMESPACE}" "${configmap_name}" --ignore-not-found=true >/dev/null 2>&1 || true

    if [[ "${test_failed}" == "true" ]]; then
        log_error "${RED}Benchmark completed with errors${NC}"
        exit 1
    else
        log_info "${GREEN}✓ Benchmark completed successfully${NC}"
        exit 0
    fi
}

main "$@"
