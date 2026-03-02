#!/usr/bin/env bash
set -euo pipefail

# Load test script for UDP sender->router->receiver flow in AKS with monitoring
# Combines routing architecture from perf test with sustained load monitoring
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-aks-send-route-recv-load.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)
#   LOAD_DURATION_MS: Duration for sender/receiver pods (default: 90000 = 90s)
#   ROUTE_DURATION_MS: Optional override for router runtime (default: LOAD_DURATION_MS + 10000)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}" )" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/aks-send-route-recv-load-test"
CONFIG_FILE="${PROJECT_ROOT}/artifacts/aks-config.env"
ROUTER_PORT=${ROUTER_PORT:-20000}
RECEIVER_PORT=${RECEIVER_PORT:-20001}
LOAD_DURATION_MS=${LOAD_DURATION_MS:-90000}
LOAD_GRACE_SEC=${LOAD_GRACE_SEC:-30}
DEFAULT_ROUTE_DURATION=$((LOAD_DURATION_MS + 10000))
ROUTE_DURATION_MS=${ROUTE_DURATION_MS:-$DEFAULT_ROUTE_DURATION}
ROUTE_WARMUP_BUFFER_MS=${ROUTE_WARMUP_BUFFER_MS:-5000}
RECEIVER_DURATION_MS=$((ROUTE_DURATION_MS + ROUTE_WARMUP_BUFFER_MS + 5000))
TIMEOUT_SEC=$(((RECEIVER_DURATION_MS) / 1000 + LOAD_GRACE_SEC))
ROUTER_TIMEOUT_SEC=$(((ROUTE_DURATION_MS + ROUTE_WARMUP_BUFFER_MS) / 1000 + LOAD_GRACE_SEC))
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-1000000}
MONITOR_INTERVAL=${MONITOR_INTERVAL:-1}
TEST_FILE_PATH=""
TEST_FILE_SIZE=0

mkdir -p "${TEST_DIR}" >/dev/null 2>&1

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

log_perf() {
    echo -e "${BLUE}[PERF]${NC} $*"
}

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
    kubectl delete pods -n "${NAMESPACE}" -l test-run=send-route-load --ignore-not-found=true >/dev/null 2>&1 || true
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
    local test_file="${TEST_DIR}/load_route_data.txt"
    mkdir -p "${TEST_DIR}" >/dev/null 2>&1
    if [[ ! -f "${test_file}" ]]; then
        log_info "Creating route load test payload..."
        {
            echo "AKS UDP Route Load Test"
            echo "========================"
            echo ""
            echo "Sender -> Router -> Receiver"
            echo "Streaming payload for sustained throughput validation."
            echo ""
            for i in {1..20}; do
                echo "Segment ${i}: Lorem ipsum dolor sit amet, consectetur adipiscing elit."
            done
            echo ""
            echo "End of route load test payload."
        } > "${test_file}"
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
    log_info "Testing ${lang} route load run (${LOAD_DURATION_MS}ms @ $((BITRATE_BPS / 1000)) kbps)..."

    local pod_recv="udp-route-load-${lang,,}-recv"
    local pod_router="udp-route-load-${lang,,}-router"
    local pod_send="udp-route-load-${lang,,}-send"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local router_log="${TEST_DIR}/${lang}_router.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local recv_stats="${TEST_DIR}/${lang}_recv_stats.csv"
    local router_stats="${TEST_DIR}/${lang}_router_stats.csv"
    local send_stats="${TEST_DIR}/${lang}_send_stats.csv"
    local load_report="${TEST_DIR}/${lang}_load.json"

    rm -f "${recv_log}" "${router_log}" "${send_log}" "${recv_stats}" "${router_stats}" "${send_stats}" "${load_report}"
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
    test-run: send-route-load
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
    - "0"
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

    monitor_pod_stats "${pod_recv}" "${recv_stats}" "receiver" &
    local recv_monitor_pid=$!

    local recv_ip
    recv_ip=$(get_pod_ip "${pod_recv}")
    if [[ -z "${recv_ip}" ]]; then
        log_error "  Unable to resolve receiver IP"
        stop_monitor "${recv_monitor_pid}"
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
    test-run: send-route-load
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
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod "${pod_router}" 30; then
        log_error "  ${lang} router failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_router}" 2>&1 || true
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    monitor_pod_stats "${pod_router}" "${router_stats}" "router" &
    local router_monitor_pid=$!

    local router_ip
    router_ip=$(get_pod_ip "${pod_router}")
    if [[ -z "${router_ip}" ]]; then
        log_error "  Unable to resolve router IP"
        stop_monitor "${router_monitor_pid}"
        stop_monitor "${recv_monitor_pid}"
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
    test-run: send-route-load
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

    sed -i "s|POD_SEND|${pod_send}|" "${sender_yaml}"
    sed -i "s|NAMESPACE|${NAMESPACE}|" "${sender_yaml}"
    sed -i "s|LANG|${lang,,}|" "${sender_yaml}"
    sed -i "s|IMAGE|${image}|" "${sender_yaml}"
    sed -i "s|TARGET_ADDR|${router_ip}:${ROUTER_PORT}|" "${sender_yaml}"
    sed -i "s|BITRATE|${BITRATE_BPS}|" "${sender_yaml}"
    sed -i "s|CONFIGMAP_NAME|${configmap_name}|" "${sender_yaml}"
    sed -i "s|DURATIONMS|${LOAD_DURATION_MS}|" "${sender_yaml}"

    if ! kubectl apply -f "${sender_yaml}" >/dev/null; then
        log_error "  Failed to create sender pod"
        stop_monitor "${router_monitor_pid}"
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if ! wait_for_pod "${pod_send}" 30; then
        log_error "  ${lang} sender failed to start"
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 || true
        stop_monitor "${router_monitor_pid}"
        stop_monitor "${recv_monitor_pid}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    monitor_pod_stats "${pod_send}" "${send_stats}" "sender" &
    local send_monitor_pid=$!

    log_info "  Running load test for $((LOAD_DURATION_MS / 1000)) seconds..."

    local test_failed=false

    if ! wait_for_pod_completion "${pod_send}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} sender did not complete"
        test_failed=true
    fi

    if ! wait_for_pod_completion "${pod_recv}" "${TIMEOUT_SEC}"; then
        log_error "  ${lang} receiver did not complete"
        test_failed=true
    fi

    if ! wait_for_pod_completion "${pod_router}" "${ROUTER_TIMEOUT_SEC}"; then
        log_warn "  ${lang} router still running, forcing deletion"
        kubectl delete pod -n "${NAMESPACE}" "${pod_router}" --ignore-not-found=true >/dev/null 2>&1 || true
    fi

    stop_monitor "${send_monitor_pid}"
    stop_monitor "${router_monitor_pid}"
    stop_monitor "${recv_monitor_pid}"

    ensure_stats_sample "${pod_send}" "${send_stats}" "sender" || log_warn "  Sender metrics unavailable"
    ensure_stats_sample "${pod_router}" "${router_stats}" "router" || log_warn "  Router metrics unavailable"
    ensure_stats_sample "${pod_recv}" "${recv_stats}" "receiver" || log_warn "  Receiver metrics unavailable"

    if [[ "${test_failed}" == "true" ]]; then
        kubectl logs -n "${NAMESPACE}" "${pod_send}" 2>&1 || true
        kubectl logs -n "${NAMESPACE}" "${pod_router}" 2>&1 || true
        kubectl logs -n "${NAMESPACE}" "${pod_recv}" 2>&1 || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    collect_pod_logs "${pod_send}" "${send_log}"
    collect_pod_logs "${pod_recv}" "${recv_log}"
    collect_pod_logs "${pod_router}" "${router_log}"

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

    local send_bitrate="0"
    if [[ "${send_elapsed}" != "0" ]]; then
        send_bitrate=$(awk "BEGIN {printf \"%.2f\", (${send_bytes} * 8 * 1000) / ${send_elapsed}}")
    fi
    
    # Calculate receiver bitrate using actual LOAD_DURATION_MS (not elapsed_ms from receiver)
    # because recv elapsed_ms represents final packet processing time, not total duration
    local recv_calc_bitrate="0"
    local recv_duration_sec=$((LOAD_DURATION_MS / 1000))
    if [[ ${recv_duration_sec} -gt 0 && "${recv_bytes}" != "0" ]]; then
        recv_calc_bitrate=$(awk "BEGIN {printf \"%.2f\", (${recv_bytes} * 8) / ${recv_duration_sec}}")
    fi
    recv_bitrate="${recv_calc_bitrate}"

    IFS=, read -r send_mem_samples send_mem_min_raw send_mem_max_raw send_mem_avg_raw <<<"$(calculate_stats "${send_stats}" 2)"
    IFS=, read -r send_cpu_samples send_cpu_min_raw send_cpu_max_raw send_cpu_avg_raw <<<"$(calculate_stats "${send_stats}" 3)"
    IFS=, read -r router_mem_samples router_mem_min_raw router_mem_max_raw router_mem_avg_raw <<<"$(calculate_stats "${router_stats}" 2)"
    IFS=, read -r router_cpu_samples router_cpu_min_raw router_cpu_max_raw router_cpu_avg_raw <<<"$(calculate_stats "${router_stats}" 3)"
    IFS=, read -r recv_mem_samples recv_mem_min_raw recv_mem_max_raw recv_mem_avg_raw <<<"$(calculate_stats "${recv_stats}" 2)"
    IFS=, read -r recv_cpu_samples recv_cpu_min_raw recv_cpu_max_raw recv_cpu_avg_raw <<<"$(calculate_stats "${recv_stats}" 3)"

    local send_mem_min_json="${send_mem_min_raw}"
    local send_mem_max_json="${send_mem_max_raw}"
    local send_mem_avg_json="${send_mem_avg_raw}"
    local router_mem_min_json="${router_mem_min_raw}"
    local router_mem_max_json="${router_mem_max_raw}"
    local router_mem_avg_json="${router_mem_avg_raw}"
    local recv_mem_min_json="${recv_mem_min_raw}"
    local recv_mem_max_json="${recv_mem_max_raw}"
    local recv_mem_avg_json="${recv_mem_avg_raw}"
    local send_cpu_min_json="${send_cpu_min_raw}"
    local send_cpu_max_json="${send_cpu_max_raw}"
    local send_cpu_avg_json="${send_cpu_avg_raw}"
    local router_cpu_min_json="${router_cpu_min_raw}"
    local router_cpu_max_json="${router_cpu_max_raw}"
    local router_cpu_avg_json="${router_cpu_avg_raw}"
    local recv_cpu_min_json="${recv_cpu_min_raw}"
    local recv_cpu_max_json="${recv_cpu_max_raw}"
    local recv_cpu_avg_json="${recv_cpu_avg_raw}"

    local send_mem_avg_display="${send_mem_avg_raw:-N/A}"
    local send_mem_max_display="${send_mem_max_raw:-N/A}"
    local router_mem_avg_display="${router_mem_avg_raw:-N/A}"
    local router_mem_max_display="${router_mem_max_raw:-N/A}"
    local recv_mem_avg_display="${recv_mem_avg_raw:-N/A}"
    local recv_mem_max_display="${recv_mem_max_raw:-N/A}"
    local send_cpu_avg_display="${send_cpu_avg_raw:-N/A}"
    local router_cpu_avg_display="${router_cpu_avg_raw:-N/A}"
    local recv_cpu_avg_display="${recv_cpu_avg_raw:-N/A}"

    if [[ "${send_mem_samples}" == "0" ]]; then
        send_mem_min_json="null"
        send_mem_max_json="null"
        send_mem_avg_json="null"
        send_mem_avg_display="N/A"
        send_mem_max_display="N/A"
    fi
    if [[ "${router_mem_samples}" == "0" ]]; then
        router_mem_min_json="null"
        router_mem_max_json="null"
        router_mem_avg_json="null"
        router_mem_avg_display="N/A"
        router_mem_max_display="N/A"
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
    fi
    if [[ "${router_cpu_samples}" == "0" ]]; then
        router_cpu_min_json="null"
        router_cpu_max_json="null"
        router_cpu_avg_json="null"
        router_cpu_avg_display="N/A"
    fi
    if [[ "${recv_cpu_samples}" == "0" ]]; then
        recv_cpu_min_json="null"
        recv_cpu_max_json="null"
        recv_cpu_avg_json="null"
        recv_cpu_avg_display="N/A"
    fi

    cat > "${load_report}" <<EOF
{
  "language": "${lang}",
  "test_type": "aks-send-route-recv-load",
  "load_duration_ms": ${LOAD_DURATION_MS},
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
  "router": {
    "bytes_forwarded": ${router_bytes},
    "packets_forwarded": ${router_packets},
    "duration_ms": ${ROUTE_DURATION_MS},
    "memory_mb": {
      "min": ${router_mem_min_json},
      "max": ${router_mem_max_json},
      "avg": ${router_mem_avg_json}
    },
    "cpu_percent": {
      "min": ${router_cpu_min_json},
      "max": ${router_cpu_max_json},
      "avg": ${router_cpu_avg_json}
    }
  },
  "receiver": {
    "bytes_received": ${recv_bytes},
    "files_received": ${recv_files},
    "elapsed_ms": ${recv_elapsed},
    "bitrate_bps": ${recv_bitrate},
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

    log_info "  ${GREEN}✓${NC} ${lang} completed (${router_packets} packets forwarded)"
    log_perf "    Sender: ${send_mem_avg_display} MB avg (${send_mem_max_display} MB max), ${send_cpu_avg_display}% avg CPU, ${send_bitrate} bps"
    log_perf "    Router: ${router_mem_avg_display} MB avg (${router_mem_max_display} MB max), ${router_cpu_avg_display}% avg CPU"
    log_perf "    Receiver: ${recv_mem_avg_display} MB avg (${recv_mem_max_display} MB max), ${recv_cpu_avg_display}% avg CPU, ${recv_bitrate} bps"

    PASSED_TESTS=$((PASSED_TESTS + 1))

    kubectl delete pod -n "${NAMESPACE}" "${pod_recv}" "${pod_router}" "${pod_send}" --ignore-not-found=true >/dev/null 2>&1 || true
    return 0
}

main() {
    log_info "AKS UDP Send-Route-Recv Load Test Suite"
    log_info "======================================="
    log_info "Testing languages: ${LANGUAGES}"
    log_info "Target bitrate: ${BITRATE_BPS} bps"
    log_info "Load duration: $((LOAD_DURATION_MS / 1000)) seconds"
    log_info "Router duration: ${ROUTE_DURATION_MS} ms"
    log_info "Receiver duration: ${RECEIVER_DURATION_MS} ms"
    echo ""

    if ! command -v kubectl >/dev/null 2>&1; then
        log_error "kubectl not found"
        exit 1
    fi

    if ! kubectl cluster-info >/dev/null 2>&1; then
        log_error "Cannot reach Kubernetes cluster"
        exit 1
    fi

    if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
        log_error "Namespace '${NAMESPACE}' is missing"
        exit 1
    fi

    TEST_FILE_PATH=$(create_test_file)
    TEST_FILE_SIZE=$(wc -c < "${TEST_FILE_PATH}")
    log_info "Test file: ${TEST_FILE_PATH} (${TEST_FILE_SIZE} bytes)"
    echo ""

    local configmap_name="udptool-route-load-test-data"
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

    log_info "Aggregating load test results..."
    local summary_file="${TEST_DIR}/load_summary.json"
    {
        echo "{"
        echo "  \"test_suite\": \"aks-send-route-recv-load\","
        echo "  \"duration_ms\": ${LOAD_DURATION_MS},"
        echo "  \"router_duration_ms\": ${ROUTE_DURATION_MS},"
        echo "  \"receiver_duration_ms\": ${RECEIVER_DURATION_MS},"
        echo "  \"target_bitrate_bps\": ${BITRATE_BPS},"
        echo "  \"timestamp\": \"$(date -Iseconds)\","
        echo "  \"results\": ["
        local first=true
        for load_file in "${TEST_DIR}"/*_load.json; do
            [[ -f "${load_file}" ]] || continue
            if [[ "${first}" != "true" ]]; then
                echo ","
            fi
            sed 's/^/    /' "${load_file}"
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
