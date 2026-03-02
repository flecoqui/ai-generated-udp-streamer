#!/usr/bin/env bash
set -euo pipefail

# Docker performance test script for UDP send-route-recv functionality
# Measures memory, CPU, and bitrate for each container (sender, router, receiver)
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=500000] test-docker-send-route-recv-perf.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 500000 = 500 Kbps)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/docker-send-route-recv-perf-test"
ROUTER_PORT=20000
RECEIVER_PORT=20001
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-500000}  # 500 Kbps for longer transmission times to capture metrics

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
    docker ps -a --filter "name=udp-route-perf-test-" --format "{{.Names}}" | xargs -r docker rm -f 2>/dev/null || true
}

trap cleanup EXIT INT TERM

# Monitor Docker container stats
monitor_docker_stats() {
    local container_name=$1
    local output_file=$2
    local skip_header=${3:-false}
    
    if [[ "$skip_header" != "true" ]]; then
        echo "timestamp,mem_usage_mb,mem_limit_mb,mem_percent,cpu_percent" > "${output_file}"
    fi
    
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
        echo "${timestamp},${mem_usage},${mem_limit},${mem_percent},${cpu_percent}" >> "${output_file}"
        
        sleep 0.2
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
    local test_file="$3"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    log_info "Testing ${lang}..."
    
    # Create separate directories for sender, router, and receiver
    local send_dir="${TEST_DIR}/${lang}_send"
    local router_dir="${TEST_DIR}/${lang}_router"
    local recv_dir="${TEST_DIR}/${lang}_recv"
    mkdir -p "${send_dir}" "${router_dir}" "${recv_dir}"
    
    # Copy test file to sender directory
    cp "${test_file}" "${send_dir}/input.dat"
    
    local output_file="${recv_dir}/output.dat"
    local router_log="${TEST_DIR}/${lang}_route.log"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local router_stats="${TEST_DIR}/${lang}_route_stats.csv"
    local recv_stats="${TEST_DIR}/${lang}_recv_stats.csv"
    local send_stats="${TEST_DIR}/${lang}_send_stats.csv"
    local perf_report="${TEST_DIR}/${lang}_perf.json"
    
    rm -f "${router_log}" "${recv_log}" "${send_log}" "${router_stats}" "${recv_stats}" "${send_stats}" "${perf_report}"
    
    local container_router="udp-route-perf-test-${lang,,}-router"
    local container_recv="udp-route-perf-test-${lang,,}-recv"
    local container_send="udp-route-perf-test-${lang,,}-send"
    
    # Start router container
    log_info "  Starting ${lang} router container..."
    if ! docker run -d \
        --name "${container_router}" \
        --network host \
        -v "${router_dir}:/workspace" \
        "${image}" \
        --route \
        --input-address "127.0.0.1:${ROUTER_PORT}" \
        --output-address "127.0.0.1:${RECEIVER_PORT}" \
        --durationms 120000 \
        > "${router_log}" 2>&1; then
        log_error "  ${lang} router container failed to start"
        cat "${router_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start monitoring router
    monitor_docker_stats "${container_router}" "${router_stats}" &
    local router_monitor_pid=$!
    
    # Start receiver container
    log_info "  Starting ${lang} receiver container..."
    if ! docker run -d \
        --name "${container_recv}" \
        --network host \
        -v "${recv_dir}:/workspace" \
        "${image}" \
        --recv \
        --file "/workspace/output.dat" \
        --address "127.0.0.1:${RECEIVER_PORT}" \
        --counter 1 \
        > "${recv_log}" 2>&1; then
        log_error "  ${lang} receiver container failed to start"
        cat "${recv_log}"
        docker rm -f "${container_router}" >/dev/null 2>&1
        kill "$router_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start monitoring receiver
    monitor_docker_stats "${container_recv}" "${recv_stats}" &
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
    log_info "  Starting ${lang} sender container @ $((BITRATE_BPS / 1000)) kbps..."
    local send_start=$(date +%s%3N)
    if ! docker run -d \
        --name "${container_send}" \
        --network host \
        -v "${send_dir}:/workspace:ro" \
        "${image}" \
        --send \
        --file "/workspace/input.dat" \
        --address "127.0.0.1:${ROUTER_PORT}" \
        --counter 1 \
        --bitrate "${BITRATE_BPS}" \
        > "${send_log}" 2>&1; then
        log_error "  ${lang} sender container failed to start"
        cat "${send_log}"
        docker rm -f "${container_router}" "${container_recv}" >/dev/null 2>&1
        kill "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Capture immediate sender stats before starting background monitor
    echo "timestamp,mem_usage_mb,mem_limit_mb,mem_percent,cpu_percent" > "${send_stats}"
    for i in {1..10}; do
        if docker ps --filter "name=${container_send}" --format "{{.Names}}" | grep -q "${container_send}" 2>/dev/null; then
            local initial_stats=$(docker stats --no-stream --format "{{.MemUsage}},{{.MemPerc}},{{.CPUPerc}}" "${container_send}" 2>/dev/null || echo "0MiB / 0MiB,0.00%,0.00%")
            local mem_raw=$(echo "$initial_stats" | cut -d',' -f1)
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
            local mem_percent=$(echo "$initial_stats" | cut -d',' -f2 | sed 's/%//')
            local cpu_percent=$(echo "$initial_stats" | cut -d',' -f3 | sed 's/%//')
            local timestamp=$(date +%s)
            echo "${timestamp},${mem_usage},${mem_limit},${mem_percent},${cpu_percent}" >> "${send_stats}"
            sleep 0.02
        else
            break
        fi
    done
    
    # Start monitoring sender in background (skip header since we already wrote it)
    monitor_docker_stats "${container_send}" "${send_stats}" true &
    local send_monitor_pid=$!
    
    # Wait for sender to complete
    local wait_count=0
    while docker ps --filter "name=${container_send}" --format "{{.Names}}" | grep -q "${container_send}"; do
        sleep 0.2
        wait_count=$((wait_count + 1))
        if [ $wait_count -gt 200 ]; then
            log_error "  ${lang} sender container timeout"
            docker rm -f "${container_send}" "${container_router}" "${container_recv}" >/dev/null 2>&1
            kill "$send_monitor_pid" "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
            FAILED_TESTS=$((FAILED_TESTS + 1))
            return 1
        fi
    done
    
    local send_end=$(date +%s%3N)
    local send_duration=$((send_end - send_start))
    
    docker logs "${container_send}" 2>&1 | tee -a "${send_log}" >/dev/null
    docker rm -f "${container_send}" >/dev/null 2>&1
    kill "$send_monitor_pid" 2>/dev/null || true
    wait "$send_monitor_pid" 2>/dev/null || true
    
    # Wait for receiver to finish
    wait_count=0
    while docker ps --filter "name=${container_recv}" --format "{{.Names}}" | grep -q "${container_recv}"; do
        sleep 0.2
        wait_count=$((wait_count + 1))
        if [ $wait_count -gt 50 ]; then
            break
        fi
    done
    
    docker logs "${container_recv}" 2>&1 | tee -a "${recv_log}" >/dev/null
    docker rm -f "${container_recv}" >/dev/null 2>&1
    kill "$recv_monitor_pid" 2>/dev/null || true
    wait "$recv_monitor_pid" 2>/dev/null || true
    
    # Wait for router to finish its duration
    wait_count=0
    while docker ps --filter "name=${container_router}" --format "{{.Names}}" | grep -q "${container_router}"; do
        sleep 0.5
        wait_count=$((wait_count + 1))
        if [ $wait_count -gt 10 ]; then
            break
        fi
    done
    
    docker logs "${container_router}" 2>&1 | tee -a "${router_log}" >/dev/null
    docker rm -f "${container_router}" >/dev/null 2>&1
    kill "$router_monitor_pid" 2>/dev/null || true
    wait "$router_monitor_pid" 2>/dev/null || true
    
    # Check if output file was created
    if [[ ! -f "${output_file}" ]]; then
        log_error "  ${lang} receiver did not create output file"
        cat "${router_log}"
        cat "${recv_log}"
        cat "${send_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Compare files
    if ! diff -q "${send_dir}/input.dat" "${output_file}" > /dev/null 2>&1; then
        log_error "  ${lang} file content mismatch!"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Calculate performance metrics
    local file_size=$(wc -c < "${send_dir}/input.dat")
    local send_bytes=$(grep -o '{.*}' "${send_log}" | jq -r '.bytes_sent' 2>/dev/null || echo "$file_size")
    local recv_bytes=$(grep -o '{.*}' "${recv_log}" | jq -r '.bytes_received' 2>/dev/null || echo "$file_size")
    local routed_bytes=$(grep -o '{.*}' "${router_log}" | jq -r '.bytes_forwarded' 2>/dev/null || echo "$file_size")
    local routed_packets=$(grep -o '{.*}' "${router_log}" | jq -r '.packets_forwarded' 2>/dev/null || echo "0")
    local send_elapsed=$(grep -o '{.*}' "${send_log}" | jq -r '.elapsed_ms' 2>/dev/null || echo "$send_duration")
    
    # Calculate bitrate
    local send_bitrate=0
    if [[ "$send_elapsed" -gt 0 ]]; then
        send_bitrate=$(awk "BEGIN {printf \"%.2f\", ($send_bytes * 8 * 1000) / $send_elapsed}")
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
  "test_type": "docker-send-route-recv",
  "file_size_bytes": ${file_size},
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
    
    log_info "  ${GREEN}✓${NC} ${lang} passed (${file_size} bytes, ${routed_packets} packets routed)"
    log_perf "    Sender: ${send_mem_avg} MB RAM (peak: ${send_mem_max} MB), ${send_cpu_avg}% CPU (peak: ${send_cpu_max}%), ${send_bitrate} bps"
    log_perf "    Router: ${router_mem_avg} MB RAM (peak: ${router_mem_max} MB), ${router_cpu_avg}% CPU (peak: ${router_cpu_max}%)"
    log_perf "    Receiver: ${recv_mem_avg} MB RAM (peak: ${recv_mem_max} MB), ${recv_cpu_avg}% CPU (peak: ${recv_cpu_max}%)"
    
    PASSED_TESTS=$((PASSED_TESTS + 1))
    return 0
}

main() {
    log_info "Docker UDP Send-Route-Recv Performance Test Suite"
    log_info "=================================================="
    
    mkdir -p "${TEST_DIR}"
    
    # Create test file (1MB for extended transmission times)
    # Combined with 500 Kbps bitrate, gives ~16 seconds transmission time for better metrics
    local test_file="${TEST_DIR}/test_data.txt"
    log_info "Creating test file (1MB)..."
    dd if=/dev/urandom of="${test_file}" bs=1K count=1024 2>/dev/null
    
    local file_size=$(wc -c < "${test_file}")
    log_info "Test file: ${test_file} (${file_size} bytes)"
    echo ""
    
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
            test_language "$lang" "$image" "$test_file"
            echo ""
        else
            log_warn "${lang} Docker image not found, skipping"
        fi
    done
    
    # Generate summary report
    log_info "Generating performance summary..."
    local summary_file="${TEST_DIR}/performance_summary.json"
    
    echo "{" > "${summary_file}"
    echo "  \"test_suite\": \"docker-send-route-recv-performance\"," >> "${summary_file}"
    echo "  \"timestamp\": \"$(date -Iseconds)\"," >> "${summary_file}"
    echo "  \"results\": [" >> "${summary_file}"
    
    local first=true
    for perf_file in "${TEST_DIR}"/*_perf.json; do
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
    log_info "Performance report: ${summary_file}"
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
