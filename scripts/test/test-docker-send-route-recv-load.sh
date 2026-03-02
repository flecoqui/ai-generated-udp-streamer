#!/usr/bin/env bash
set -euo pipefail

# Docker load test script for UDP send-route-recv functionality
# Runs sustained 60-second tests to measure peak performance under load
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-docker-send-route-recv-load.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/docker-send-route-recv-load-test"
ROUTER_PORT=20000
RECEIVER_PORT=20001
MONITOR_INTERVAL=0.5  # Monitor every 500ms for load tests
LOAD_DURATION_MS=${LOAD_DURATION_MS:-90000}  # 60 seconds default
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-1000000}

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

log_perf() {
    echo -e "${BLUE}[PERF]${NC} $*"
}

cleanup() {
    # Stop and remove any test containers
    docker ps -a --filter "name=udp-route-load-test-" --format "{{.Names}}" | xargs -r docker rm -f 2>/dev/null || true
}

trap cleanup EXIT INT TERM

# Monitor Docker container stats
monitor_docker_stats() {
    local container_name=$1
    local output_file=$2
    local label=$3
    
    echo "timestamp,mem_usage_mb,mem_limit_mb,mem_percent,cpu_percent,label" > "${output_file}"
    
    while docker ps --filter "name=${container_name}" --format "{{.Names}}" | grep -q "${container_name}"; do
        local stats=$(docker stats --no-stream --format "{{.MemUsage}},{{.MemPerc}},{{.CPUPerc}}" "${container_name}" 2>/dev/null || echo "0MiB / 0MiB,0.00%,0.00%")
        
        local mem_raw=$(echo "$stats" | cut -d',' -f1)
        local mem_usage=$(echo "$mem_raw" | awk '{print $1}' | python3 -c "
import sys
val = sys.stdin.read().strip()
if 'GiB' in val:
    print(float(val.replace('GiB','')) * 1024)
elif 'MiB' in val:
    print(float(val.replace('MiB','')))
elif 'KiB' in val:
    print(float(val.replace('KiB','')) / 1024)
else:
    print(0)
" 2>/dev/null || echo "0")
        local mem_limit=$(echo "$mem_raw" | awk '{print $3}' | python3 -c "
import sys
val = sys.stdin.read().strip()
if 'GiB' in val:
    print(float(val.replace('GiB','')) * 1024)
elif 'MiB' in val:
    print(float(val.replace('MiB','')))
elif 'KiB' in val:
    print(float(val.replace('KiB','')) / 1024)
else:
    print(0)
" 2>/dev/null || echo "0")
        local mem_percent=$(echo "$stats" | cut -d',' -f2 | sed 's/%//')
        local cpu_percent=$(echo "$stats" | cut -d',' -f3 | sed 's/%//')
        
        local timestamp=$(date +%s)
        echo "${timestamp},${mem_usage},${mem_limit},${mem_percent},${cpu_percent},${label}" >> "${output_file}"
        
        sleep "${MONITOR_INTERVAL}"
    done
}

# Calculate statistics from monitoring data
calculate_stats() {
    local monitor_file=$1
    local metric_col=$2  # 2=mem_usage, 5=cpu_percent
    
    if [[ ! -f "$monitor_file" ]] || [[ $(wc -l < "$monitor_file") -le 1 ]]; then
        echo "0,0,0"
        return
    fi
    
    awk -F',' -v col="$metric_col" '
        NR > 1 {
            sum += $col
            if ($col > max) max = $col
            if (min == 0 || $col < min) min = $col
            count++
        }
        END {
            if (count > 0) {
                printf "%.2f,%.2f,%.2f", min, max, sum/count
            } else {
                print "0,0,0"
            }
        }
    ' "$monitor_file"
}

test_language() {
    local lang="$1"
    local image="$2"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    log_info "Testing ${lang} (${LOAD_DURATION_MS}ms load test @ $((BITRATE_BPS / 1000)) kbps)..."
    
    local send_dir="${TEST_DIR}/${lang}_send"
    local router_dir="${TEST_DIR}/${lang}_router"
    local recv_dir="${TEST_DIR}/${lang}_recv"
    mkdir -p "${send_dir}" "${router_dir}" "${recv_dir}"
    
    # Create test file for sender to repeatedly send
    dd if=/dev/urandom of="${send_dir}/input.dat" bs=1K count=100 2>/dev/null
    
    local router_log="${TEST_DIR}/${lang}_route.log"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local router_stats="${TEST_DIR}/${lang}_route_stats.csv"
    local recv_stats="${TEST_DIR}/${lang}_recv_stats.csv"
    local send_stats="${TEST_DIR}/${lang}_send_stats.csv"
    local perf_report="${TEST_DIR}/${lang}_load.json"
    
    rm -f "${router_log}" "${recv_log}" "${send_log}" "${router_stats}" "${recv_stats}" "${send_stats}" "${perf_report}"
    
    local container_router="udp-route-load-test-${lang,,}-router"
    local container_recv="udp-route-load-test-${lang,,}-recv"
    local container_send="udp-route-load-test-${lang,,}-send"
    
    # Start router container
    log_info "  Starting ${lang} router container (${LOAD_DURATION_MS}ms duration)..."
    if ! docker run -d \
        --name "${container_router}" \
        --network host \
        "${image}" \
        --route \
        --input-address "127.0.0.1:${ROUTER_PORT}" \
        --output-address "127.0.0.1:${RECEIVER_PORT}" \
        --durationms "${LOAD_DURATION_MS}" \
        > "${router_log}" 2>&1; then
        log_error "  ${lang} router container failed to start"
        cat "${router_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start monitoring router
    monitor_docker_stats "${container_router}" "${router_stats}" "router" &
    local router_monitor_pid=$!
    
    # Start receiver container
    log_info "  Starting ${lang} receiver container (${LOAD_DURATION_MS}ms duration)..."
    if ! docker run -d \
        --name "${container_recv}" \
        --network host \
        -v "${recv_dir}:/workspace" \
        "${image}" \
        --recv \
        --file "/workspace/output.dat" \
        --address "127.0.0.1:${RECEIVER_PORT}" \
        --counter 0 \
        --durationms "${LOAD_DURATION_MS}" \
        > "${recv_log}" 2>&1; then
        log_error "  ${lang} receiver container failed to start"
        cat "${recv_log}"
        docker rm -f "${container_router}" >/dev/null 2>&1
        kill "$router_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start monitoring receiver
    monitor_docker_stats "${container_recv}" "${recv_stats}" "receiver" &
    local recv_monitor_pid=$!
    
    sleep 1
    
    # Check if containers are still running
    if ! docker ps --filter "name=${container_router}" --format "{{.Names}}" | grep -q "${container_router}"; then
        log_error "  ${lang} router container exited prematurely"
        docker logs "${container_router}" 2>&1 | tee -a "${router_log}"
        docker rm -f "${container_recv}" >/dev/null 2>&1
        kill "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    if ! docker ps --filter "name=${container_recv}" --format "{{.Names}}" | grep -q "${container_recv}"; then
        log_error "  ${lang} receiver container exited prematurely"
        docker logs "${container_recv}" 2>&1 | tee -a "${recv_log}"
        docker rm -f "${container_router}" >/dev/null 2>&1
        kill "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start sender container
    log_info "  Starting ${lang} sender container (${LOAD_DURATION_MS}ms duration)..."
    local send_start=$(date +%s%3N)
    if ! docker run -d \
        --name "${container_send}" \
        --network host \
        -v "${send_dir}:/workspace:ro" \
        "${image}" \
        --send \
        --file "/workspace/input.dat" \
        --address "127.0.0.1:${ROUTER_PORT}" \
        --counter 0 \
        --durationms "${LOAD_DURATION_MS}" \
        --bitrate "${BITRATE_BPS}" \
        > "${send_log}" 2>&1; then
        log_error "  ${lang} sender container failed to start"
        cat "${send_log}"
        docker rm -f "${container_router}" "${container_recv}" >/dev/null 2>&1
        kill "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start monitoring sender
    monitor_docker_stats "${container_send}" "${send_stats}" "sender" &
    local send_monitor_pid=$!
    
    # Wait for all containers to complete
    log_info "  Running load test for $((LOAD_DURATION_MS / 1000)) seconds..."
    
    local wait_count=0
    local max_wait=$(( (LOAD_DURATION_MS / 1000) + 30 ))  # Duration + 30 second grace period
    while docker ps --filter "name=${container_send}" --format "{{.Names}}" | grep -q "${container_send}" || \
          docker ps --filter "name=${container_router}" --format "{{.Names}}" | grep -q "${container_router}" || \
          docker ps --filter "name=${container_recv}" --format "{{.Names}}" | grep -q "${container_recv}"; do
        sleep 1
        wait_count=$((wait_count + 1))
        if [ $wait_count -gt $max_wait ]; then
            log_error "  ${lang} containers timeout"
            docker rm -f "${container_send}" "${container_router}" "${container_recv}" >/dev/null 2>&1
            kill "$send_monitor_pid" "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
            FAILED_TESTS=$((FAILED_TESTS + 1))
            return 1
        fi
    done
    
    local send_end=$(date +%s%3N)
    local test_duration=$((send_end - send_start))
    
    # Collect logs
    docker logs "${container_send}" 2>&1 | tee -a "${send_log}" >/dev/null
    docker logs "${container_router}" 2>&1 | tee -a "${router_log}" >/dev/null
    docker logs "${container_recv}" 2>&1 | tee -a "${recv_log}" >/dev/null
    
    # Cleanup
    docker rm -f "${container_send}" "${container_router}" "${container_recv}" >/dev/null 2>&1
    kill "$send_monitor_pid" "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
    wait "$send_monitor_pid" "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
    
    # Extract metrics from logs
    local send_bytes=$(grep -o '{.*}' "${send_log}" | jq -r '.bytes_sent' 2>/dev/null || echo "0")
    local recv_bytes=$(grep -o '{.*}' "${recv_log}" | jq -r '.bytes_received' 2>/dev/null || echo "0")
    local routed_bytes=$(grep -o '{.*}' "${router_log}" | jq -r '.bytes_forwarded' 2>/dev/null || echo "0")
    local routed_packets=$(grep -o '{.*}' "${router_log}" | jq -r '.packets_forwarded' 2>/dev/null || echo "0")
    local send_elapsed=$(grep -o '{.*}' "${send_log}" | jq -r '.elapsed_ms' 2>/dev/null || echo "$test_duration")
    local recv_elapsed=$(grep -o '{.*}' "${recv_log}" | jq -r '.elapsed_ms' 2>/dev/null || echo "$test_duration")
    
    # Calculate bitrates
    local send_bitrate=0
    local recv_bitrate=0
    if [[ "$send_elapsed" -gt 0 ]]; then
        send_bitrate=$(awk "BEGIN {printf \"%.2f\", ($send_bytes * 8 * 1000) / $send_elapsed}")
    fi
    if [[ "$recv_elapsed" -gt 0 ]]; then
        recv_bitrate=$(awk "BEGIN {printf \"%.2f\", ($recv_bytes * 8 * 1000) / $recv_elapsed}")
    fi
    
    # Get memory stats (MB)
    local send_mem_stats=$(calculate_stats "${send_stats}" 2)
    local send_mem_min=$(echo "$send_mem_stats" | cut -d',' -f1)
    local send_mem_max=$(echo "$send_mem_stats" | cut -d',' -f2)
    local send_mem_avg=$(echo "$send_mem_stats" | cut -d',' -f3)
    
    local router_mem_stats=$(calculate_stats "${router_stats}" 2)
    local router_mem_min=$(echo "$router_mem_stats" | cut -d',' -f1)
    local router_mem_max=$(echo "$router_mem_stats" | cut -d',' -f2)
    local router_mem_avg=$(echo "$router_mem_stats" | cut -d',' -f3)
    
    local recv_mem_stats=$(calculate_stats "${recv_stats}" 2)
    local recv_mem_min=$(echo "$recv_mem_stats" | cut -d',' -f1)
    local recv_mem_max=$(echo "$recv_mem_stats" | cut -d',' -f2)
    local recv_mem_avg=$(echo "$recv_mem_stats" | cut -d',' -f3)
    
    # Get CPU stats (percentage)
    local send_cpu_stats=$(calculate_stats "${send_stats}" 5)
    local send_cpu_min=$(echo "$send_cpu_stats" | cut -d',' -f1)
    local send_cpu_max=$(echo "$send_cpu_stats" | cut -d',' -f2)
    local send_cpu_avg=$(echo "$send_cpu_stats" | cut -d',' -f3)
    
    local router_cpu_stats=$(calculate_stats "${router_stats}" 5)
    local router_cpu_min=$(echo "$router_cpu_stats" | cut -d',' -f1)
    local router_cpu_max=$(echo "$router_cpu_stats" | cut -d',' -f2)
    local router_cpu_avg=$(echo "$router_cpu_stats" | cut -d',' -f3)
    
    local recv_cpu_stats=$(calculate_stats "${recv_stats}" 5)
    local recv_cpu_min=$(echo "$recv_cpu_stats" | cut -d',' -f1)
    local recv_cpu_max=$(echo "$recv_cpu_stats" | cut -d',' -f2)
    local recv_cpu_avg=$(echo "$recv_cpu_stats" | cut -d',' -f3)
    
    # Create performance report JSON
    cat > "${perf_report}" <<EOF
{
  "language": "${lang}",
  "test_type": "docker-send-route-recv-load",
  "duration_ms": ${LOAD_DURATION_MS},
  "target_bitrate_bps": ${BITRATE_BPS},
  "sender": {
    "bytes_sent": ${send_bytes},
    "elapsed_ms": ${send_elapsed},
    "bitrate_bps": ${send_bitrate},
    "memory_mb": {
      "min": ${send_mem_min},
      "max": ${send_mem_max},
      "avg": ${send_mem_avg}
    },
    "cpu_percent": {
      "min": ${send_cpu_min},
      "max": ${send_cpu_max},
      "avg": ${send_cpu_avg}
    }
  },
  "router": {
    "bytes_forwarded": ${routed_bytes},
    "packets_forwarded": ${routed_packets},
    "memory_mb": {
      "min": ${router_mem_min},
      "max": ${router_mem_max},
      "avg": ${router_mem_avg}
    },
    "cpu_percent": {
      "min": ${router_cpu_min},
      "max": ${router_cpu_max},
      "avg": ${router_cpu_avg}
    }
  },
  "receiver": {
    "bytes_received": ${recv_bytes},
    "elapsed_ms": ${recv_elapsed},
    "bitrate_bps": ${recv_bitrate},
    "memory_mb": {
      "min": ${recv_mem_min},
      "max": ${recv_mem_max},
      "avg": ${recv_mem_avg}
    },
    "cpu_percent": {
      "min": ${recv_cpu_min},
      "max": ${recv_cpu_max},
      "avg": ${recv_cpu_avg}
    }
  }
}
EOF
    
    log_info "  ${GREEN}✓${NC} ${lang} completed (${routed_packets} packets routed)"
    log_perf "    Sender: ${send_mem_avg} MB RAM (peak: ${send_mem_max} MB), ${send_cpu_avg}% CPU (peak: ${send_cpu_max}%), ${send_bitrate} bps"
    log_perf "    Router: ${router_mem_avg} MB RAM (peak: ${router_mem_max} MB), ${router_cpu_avg}% CPU (peak: ${router_cpu_max}%)"
    log_perf "    Receiver: ${recv_mem_avg} MB RAM (peak: ${recv_mem_max} MB), ${recv_cpu_avg}% CPU (peak: ${recv_cpu_max}%), ${recv_bitrate} bps"
    
    PASSED_TESTS=$((PASSED_TESTS + 1))
    return 0
}

main() {
    log_info "Docker UDP Send-Route-Recv Load Test Suite"
    log_info "==========================================="
    log_info "Load duration: $((LOAD_DURATION_MS / 1000)) seconds"
    log_info "Target bitrate: $((BITRATE_BPS / 1000000)) Mbps"
    echo ""
    
    mkdir -p "${TEST_DIR}"
    
    # Test all languages
    for lang in ${LANGUAGES}; do
        local image=""
        case "${lang,,}" in
            c) image="udptool-c:latest" ;;
            go) image="udptool-go:latest" ;;
            rust) image="udptool-rust:latest" ;;
            dotnet|.net) lang=".NET"; image="udptool-dotnet:latest" ;;
            python) image="udptool-python:latest" ;;
            java) image="udptool-java:latest" ;;
            *) log_warn "Unknown language: ${lang}"; continue ;;
        esac
        
        if docker images "$image" -q | grep -q .; then
            test_language "$lang" "$image"
            echo ""
        else
            log_warn "${lang} Docker image not found, skipping"
        fi
    done
    
    # Generate summary report
    log_info "Generating load test summary..."
    local summary_file="${TEST_DIR}/load_summary.json"
    
    echo "{" > "${summary_file}"
    echo "  \"test_suite\": \"docker-send-route-recv-load\"," >> "${summary_file}"
    echo "  \"duration_ms\": ${LOAD_DURATION_MS}," >> "${summary_file}"
    echo "  \"target_bitrate_bps\": ${BITRATE_BPS}," >> "${summary_file}"
    echo "  \"timestamp\": \"$(date -Iseconds)\"," >> "${summary_file}"
    echo "  \"results\": [" >> "${summary_file}"
    
    local first=true
    for perf_file in "${TEST_DIR}"/*_load.json; do
        if [[ -f "$perf_file" ]]; then
            if [[ "$first" != "true" ]]; then
                echo "," >> "${summary_file}"
            fi
            cat "$perf_file" | sed 's/^/    /' >> "${summary_file}"
            first=false
        fi
    done
    
    echo "" >> "${summary_file}"
    echo "  ]" >> "${summary_file}"
    echo "}" >> "${summary_file}"
    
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
    log_info "Load test report: ${summary_file}"
    echo "========================================"
    
    if [[ ${FAILED_TESTS} -eq 0 && ${TOTAL_TESTS} -gt 0 ]]; then
        log_info "${GREEN}All tests passed!${NC}"
        return 0
    elif [[ ${TOTAL_TESTS} -eq 0 ]]; then
        log_warn "No tests were run (no Docker images found)"
        return 1
    else
        log_error "${RED}Some tests failed${NC}"
        return 1
    fi
}

main "$@"
