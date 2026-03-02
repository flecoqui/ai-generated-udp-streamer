#!/usr/bin/env bash
set -euo pipefail

# Load test script to validate sustained UDP send/recv functionality in AKS
# Each language implementation sends traffic for a fixed duration to measure throughput
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-aks-send-recv-load.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)
#   LOAD_DURATION_MS: Duration for each send/recv pair (default: 60000 = 60s)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/aks-send-recv-load-test"
CONFIG_FILE="${PROJECT_ROOT}/artifacts/aks-config.env"
TEST_PORT=19999
LOAD_DURATION_MS=${LOAD_DURATION_MS:-90000}
LOAD_GRACE_SEC=${LOAD_GRACE_SEC:-30}
TIMEOUT_SEC=$((LOAD_DURATION_MS / 1000 + LOAD_GRACE_SEC))
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-1000000}
MONITOR_INTERVAL=${MONITOR_INTERVAL:-1}
TEST_FILE_PATH=""
TEST_FILE_SIZE=0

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

log_perf() {
    echo -e "${BLUE}[PERF]${NC} $*"
}

collect_proc_metrics() {
    local pod_name="$1"
    local rss_kb cpu_usage
    local rss_cmd="grep VmRSS /proc/1/status | awk '{print \$2}'"
    local cpu_cmd="grep '^cpu ' /proc/stat | awk '{print \$2+\$3+\$4+\$5}'"
    rss_kb=$(kubectl exec -n "${NAMESPACE}" "${pod_name}" -c udptool -- sh -c "${rss_cmd}" 2>/dev/null || true)
    if [[ -z "${rss_kb}" ]]; then
        echo ""
        return 1
    fi
    local rss_mb
    rss_mb=$(awk -v kb="${rss_kb}" 'BEGIN { if (kb == "" || kb == 0) { printf "" } else { printf "%.2f", kb / 1024 } }')
    if [[ -z "${rss_mb}" ]]; then
        echo ""
        return 1
    fi
    echo ",${rss_mb}Mi"
    return 0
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

    local proc_metrics
    proc_metrics=$(collect_proc_metrics "${pod_name}") || true
    if [[ -n "${proc_metrics}" ]]; then
        echo ",${proc_metrics#*,}"
        return 0
    fi

    echo ""
    return 1
}

append_top_sample() {
    local pod_name="$1"
    local output_file="$2"
    local role_label="$3"

    local metrics
    metrics=$(get_container_metrics "${pod_name}") || return 1

    local cpu_raw mem_raw
    IFS=',' read -r cpu_raw mem_raw <<<"${metrics}"

    local cpu_percent
    
    cpu_percent=$(convert_cpu_to_percent "${cpu_raw}")
    local mem_mb
    mem_mb=$(convert_mem_to_mb "${mem_raw}")

    if [[ -z "${cpu_percent}" && -z "${mem_mb}" ]]; then
        return 1
    fi

    local timestamp
    timestamp=$(date +%s)
    echo "${timestamp},${mem_mb},${cpu_percent},${role_label}" >> "${output_file}"
    return 0
}

ensure_stats_sample() {
    local pod_name="$1"
    local output_file="$2"
    local role_label="$3"

    if [[ ! -f "${output_file}" ]] || [[ $(wc -l < "${output_file}") -gt 1 ]]; then
        return 0
    fi

    for _ in {1..5}; do
        if append_top_sample "${pod_name}" "${output_file}" "${role_label}"; then
            return 0
        fi
        sleep 1
    done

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

# Periodically capture pod resource usage via "kubectl top"
monitor_pod_stats() {
    local pod_name="$1"
    local output_file="$2"
    local role_label="$3"

    echo "timestamp,mem_mb,cpu_percent,role" > "${output_file}"

    while kubectl get pod -n "${NAMESPACE}" "${pod_name}" >/dev/null 2>&1; do
        if append_top_sample "${pod_name}" "${output_file}" "${role_label}"; then
            sleep "${MONITOR_INTERVAL}"
        else
            sleep "${MONITOR_INTERVAL}"
        fi
    done
}

# Compute min/max/average for collected metrics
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
    kubectl delete pods -n "${NAMESPACE}" -l test-run=send-recv --ignore-not-found=true  >/dev/null  2>/dev/null || true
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
    local test_file="${TEST_DIR}/test_data.txt"
    mkdir -p "${TEST_DIR}"
    
    if [[ ! -f "${test_file}" ]]; then
        log_info "Creating test file..."
        {
            echo "AKS UDP Send/Recv Test Data"
            echo "============================"
            echo ""
            echo "This file contains test data to verify UDP transmission in AKS."
            echo "It includes multiple lines and special characters: !@#$%^&*()"
            echo ""
            for i in {1..10}; do
                echo "Line $i: The quick brown fox jumps over the lazy dog."
            done
            echo ""
            echo "Binary data test: $(printf '\x00\x01\x02\x03\x04\x05')"
            echo "End of test data."
        } > "${test_file}"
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
    
    log_info "Testing ${lang} (${LOAD_DURATION_MS}ms load test @ $((BITRATE_BPS / 1000)) kbps)..."
    
    local pod_recv="udp-load-${lang,,}-recv"
    local pod_send="udp-load-${lang,,}-send"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local perf_report="${TEST_DIR}/${lang}_load.json"
    local recv_stats="${TEST_DIR}/${lang}_recv_stats.csv"
    local send_stats="${TEST_DIR}/${lang}_send_stats.csv"
    local recv_monitor_pid=""
    local send_monitor_pid=""
    rm -f "${recv_log}" "${send_log}" "${perf_report}" "${recv_stats}" "${send_stats}"
    
    # Clean up any existing test pods
    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" --ignore-not-found=true >/dev/null 2>/dev/null || true
    kubectl delete pod -n "${NAMESPACE}" "${pod_send}" --ignore-not-found=true >/dev/null 2>/dev/null || true
    
    # Create receiver pod
    log_info "  Starting ${lang} receiver container (${LOAD_DURATION_MS}ms duration)..."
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
    - "0"
    - --durationms
    - "${LOAD_DURATION_MS}"
    volumeMounts:
    - name: workspace
      mountPath: /workspace
  volumes:
  - name: workspace
    emptyDir: {}
EOF
    
    # Wait for receiver to be ready
    if ! wait_for_pod "${pod_recv}" 30; then
        log_error "  ${lang} receiver container failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    monitor_pod_stats "${pod_recv}" "${recv_stats}" "receiver" &
    recv_monitor_pid=$!
    
    # Get receiver IP
    local recv_ip=$(get_pod_ip "${pod_recv}")
    if [[ -z "$recv_ip" ]]; then
        log_error "  Could not get receiver IP for ${lang}"
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # log_info "  Receiver IP: ${recv_ip}"
    
    # Give receiver time to bind to port
    sleep 2
    
    # Create sender pod
    log_info "  Starting ${lang} sender container (${LOAD_DURATION_MS}ms duration)..."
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
    - "sleep 1 && /usr/local/bin/udptool --send --file /data/input.dat --address TARGET_ADDR --counter 0 --durationms DURATIONMS --bitrate BITRATE"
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
    sed -i "s|DURATIONMS|${LOAD_DURATION_MS}|g" "${yaml_file}"
    
    if ! kubectl apply -f "${yaml_file}" >/dev/null 2>&1; then
        log_error "  Failed to create sender container"
        log_error "  YAML file: ${yaml_file}"
        cat "${yaml_file}"
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod "${pod_send}" 30; then
        log_error "  ${lang} sender container failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 || true
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    monitor_pod_stats "${pod_send}" "${send_stats}" "sender" &
    send_monitor_pid=$!
    
    log_info "  Running load test for $((LOAD_DURATION_MS / 1000)) seconds..."
    
    # Wait for sender to complete
    if ! wait_for_pod_completion "${pod_send}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} sender container did not complete"
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 || true
        stop_monitor "${send_monitor_pid}"
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Wait for receiver to complete
    if ! wait_for_pod_completion "${pod_recv}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} receiver container did not complete"
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        stop_monitor "${send_monitor_pid}"
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    stop_monitor "${send_monitor_pid}"
    stop_monitor "${recv_monitor_pid}"

    ensure_stats_sample "${pod_send}" "${send_stats}" "sender" || log_warn "  ${lang} sender metrics unavailable from kubectl top"
    ensure_stats_sample "${pod_recv}" "${recv_stats}" "receiver" || log_warn "  ${lang} receiver metrics unavailable from kubectl top"
    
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
    
    local send_bytes=$(grep -o '{.*}' "${send_log}" | tail -n1 | jq -r '.bytes_sent' 2>/dev/null || echo "0")
    local send_elapsed=$(grep -o '{.*}' "${send_log}" | tail -n1 | jq -r '.elapsed_ms' 2>/dev/null || echo "${LOAD_DURATION_MS}")
    if [[ -z "${send_elapsed}" || "${send_elapsed}" == "null" ]]; then
        send_elapsed="${LOAD_DURATION_MS}"
    fi
    local send_files=$(grep -o '{.*}' "${send_log}" | tail -n1 | jq -r '.files_processed' 2>/dev/null || echo "0")
    local recv_bytes=$(grep -o '{.*}' "${recv_log}" | tail -n1 | jq -r '.bytes_received' 2>/dev/null || echo "0")
    local recv_elapsed_raw=$(grep -o '{.*}' "${recv_log}" | tail -n1 | jq -r '.elapsed_ms' 2>/dev/null || echo "${LOAD_DURATION_MS}")
    if [[ -z "${recv_elapsed_raw}" || "${recv_elapsed_raw}" == "null" ]]; then
        recv_elapsed_raw="${LOAD_DURATION_MS}"
    fi
    local recv_elapsed="${recv_elapsed_raw}"
    if [[ "${recv_elapsed}" =~ ^[0-9]+$ ]]; then
        if (( 10#$recv_elapsed < 10#$LOAD_DURATION_MS )); then
            recv_elapsed="${LOAD_DURATION_MS}"
        fi
    else
        recv_elapsed="${LOAD_DURATION_MS}"
    fi
    local recv_files=$(grep -o '{.*}' "${recv_log}" | tail -n1 | jq -r '.files_processed' 2>/dev/null || echo "0")
    local recv_bitrate=$(grep -o '{.*}' "${recv_log}" | tail -n1 | jq -r '.recv_bitrate_bps' 2>/dev/null || echo "0")
    
    if grep -qi "error" "${recv_log}"; then
        log_error "  ${lang} receiver reported errors"
        sed 's/^/    /' "${recv_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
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
    if [[ "${recv_bitrate_effective}" == "null" || -z "${recv_bitrate_effective}" ]]; then
        recv_bitrate_effective=${recv_calc_bitrate}
    fi
    if [[ "${recv_calc_bitrate}" != "0" && "${recv_calc_bitrate}" != "0.00" ]]; then
        recv_bitrate_effective=${recv_calc_bitrate}
    fi

    IFS=, read -r send_mem_samples send_mem_min_raw send_mem_max_raw send_mem_avg_raw <<<"$(calculate_stats "${send_stats}" 2)"
    IFS=, read -r send_cpu_samples send_cpu_min_raw send_cpu_max_raw send_cpu_avg_raw <<<"$(calculate_stats "${send_stats}" 3)"
    IFS=, read -r recv_mem_samples recv_mem_min_raw recv_mem_max_raw recv_mem_avg_raw <<<"$(calculate_stats "${recv_stats}" 2)"
    IFS=, read -r recv_cpu_samples recv_cpu_min_raw recv_cpu_max_raw recv_cpu_avg_raw <<<"$(calculate_stats "${recv_stats}" 3)"

    local send_mem_min_json="${send_mem_min_raw}"
    local send_mem_max_json="${send_mem_max_raw}"
    local send_mem_avg_json="${send_mem_avg_raw}"
    local recv_mem_min_json="${recv_mem_min_raw}"
    local recv_mem_max_json="${recv_mem_max_raw}"
    local recv_mem_avg_json="${recv_mem_avg_raw}"
    local send_cpu_min_json="${send_cpu_min_raw}"
    local send_cpu_max_json="${send_cpu_max_raw}"
    local send_cpu_avg_json="${send_cpu_avg_raw}"
    local recv_cpu_min_json="${recv_cpu_min_raw}"
    local recv_cpu_max_json="${recv_cpu_max_raw}"
    local recv_cpu_avg_json="${recv_cpu_avg_raw}"

    local send_mem_avg_display="${send_mem_avg_raw:-N/A}"
    local send_mem_max_display="${send_mem_max_raw:-N/A}"
    local recv_mem_avg_display="${recv_mem_avg_raw:-N/A}"
    local recv_mem_max_display="${recv_mem_max_raw:-N/A}"
    local send_cpu_avg_display="${send_cpu_avg_raw:-N/A}"
    local send_cpu_max_display="${send_cpu_max_raw:-N/A}"
    local recv_cpu_avg_display="${recv_cpu_avg_raw:-N/A}"
    local recv_cpu_max_display="${recv_cpu_max_raw:-N/A}"

    if [[ "${send_mem_samples}" == "0" ]]; then
        send_mem_min_json="null"
        send_mem_max_json="null"
        send_mem_avg_json="null"
        send_mem_avg_display="N/A"
        send_mem_max_display="N/A"
    fi
    if [[ "${recv_mem_samples}" == "0" ]]; then
        recv_mem_min_json="null"
        recv_mem_max_json="null"
        recv_mem_avg_json="null"
        recv_mem_avg_display="N/A"
        recv_mem_max_display="N/A"
    fi
    if [[ "${send_cpu_samples}" == "0" ]]; then
        send_cpu_min_json="null"
        send_cpu_max_json="null"
        send_cpu_avg_json="null"
        send_cpu_avg_display="N/A"
        send_cpu_max_display="N/A"
    fi
    if [[ "${recv_cpu_samples}" == "0" ]]; then
        recv_cpu_min_json="null"
        recv_cpu_max_json="null"
        recv_cpu_avg_json="null"
        recv_cpu_avg_display="N/A"
        recv_cpu_max_display="N/A"
    fi
    
    cat > "${perf_report}" <<EOF
{
  "language": "${lang}",
  "test_type": "aks-send-recv-load",
  "duration_ms": ${LOAD_DURATION_MS},
  "target_bitrate_bps": ${BITRATE_BPS},
  "sender": {
    "bytes_sent": ${send_bytes},
    "files_sent": ${send_files},
    "elapsed_ms": ${send_elapsed},
        "bitrate_bps": ${send_bitrate},
        "memory_mb": {
            "min": ${send_mem_min_json},
            "max": ${send_mem_max_json},
            "avg": ${send_mem_avg_json}
        },
        "cpu_percent": {
            "min": ${send_cpu_min_json},
            "max": ${send_cpu_max_json},
            "avg": ${send_cpu_avg_json}
        }
  },
  "receiver": {
    "bytes_received": ${recv_bytes},
    "files_received": ${recv_files},
        "elapsed_ms": ${recv_elapsed},
        "bitrate_bps": ${recv_bitrate_effective},
        "memory_mb": {
            "min": ${recv_mem_min_json},
            "max": ${recv_mem_max_json},
            "avg": ${recv_mem_avg_json}
        },
        "cpu_percent": {
            "min": ${recv_cpu_min_json},
            "max": ${recv_cpu_max_json},
            "avg": ${recv_cpu_avg_json}
        }
  }
}
EOF
    
    log_info "  ${GREEN}✓${NC} ${lang} completed"
        log_perf "    Sender: ${send_mem_avg_display} MB RAM (peak: ${send_mem_max_display} MB), ${send_cpu_avg_display}% CPU (peak: ${send_cpu_max_display}%), ${send_bitrate} bps"
        log_perf "    Receiver: ${recv_mem_avg_display} MB RAM (peak: ${recv_mem_max_display} MB), ${recv_cpu_avg_display}% CPU (peak: ${recv_cpu_max_display}%), ${recv_bitrate_effective} bps"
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
    log_info "AKS UDP Send/Recv Load Test Suite"
    log_info "=================================="
    log_info "Testing languages: ${LANGUAGES}"
    log_info "Target bitrate: ${BITRATE_BPS} bps"
    log_info "Load duration: $((LOAD_DURATION_MS / 1000)) seconds per language"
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

    log_info "Aggregating load test results..."
    local summary_file="${TEST_DIR}/load_summary.json"
    {
        echo "{"
        echo "  \"test_suite\": \"aks-send-recv-load\"," 
        echo "  \"duration_ms\": ${LOAD_DURATION_MS},"
        echo "  \"target_bitrate_bps\": ${BITRATE_BPS},"
        echo "  \"timestamp\": \"$(date -Iseconds)\"," 
        echo "  \"results\": ["
        local first=true
        for perf_file in "${TEST_DIR}"/*_load.json; do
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
    log_info "Load summary: ${summary_file}"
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
