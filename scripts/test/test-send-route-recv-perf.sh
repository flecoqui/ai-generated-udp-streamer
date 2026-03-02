#!/usr/bin/env bash
set -euo pipefail

# Performance test script for UDP send-route-recv functionality
# Measures memory, CPU, and bitrate for each process (sender, router, receiver)
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-send-route-recv-perf.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)
#                Overrides bitrate_selection.json if provided

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/send-route-recv-perf-test"
ROUTER_PORT=20000
RECEIVER_PORT=20001
MONITOR_INTERVAL=0.1  # Monitor every 100ms
BITRATE_SELECTION_JSON=${BITRATE_SELECTION_JSON:-"${PROJECT_ROOT}/bitrate_selection.json"}
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-500000} 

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
    # Kill any background processes
    jobs -p | xargs -r kill 2>/dev/null || true
    wait 2>/dev/null || true
}
# Retrieve selected bitrate (in bps) for a given language key if selection file exists
get_selected_bitrate_bps() { # human-readable language name as used in test_language
    local lang_display=$1
    if [[ ! -f "$BITRATE_SELECTION_JSON" ]]; then
        echo ""; return 0
    fi
    local key=""
    case "$lang_display" in
        "C") key="c" ;;
        "Go") key="go" ;;
        "Rust") key="rust" ;;
        "Python") key="python" ;;
        "Java") key="java" ;;
        ".NET") key="dotnet" ;;
        *) echo ""; return 0 ;;
    esac
    if command -v jq >/dev/null 2>&1; then
        local mbps
        mbps=$(jq -r --arg k "$key" '.[$k].selected_mbps // empty' "$BITRATE_SELECTION_JSON" 2>/dev/null || echo "")
        if [[ -n "$mbps" && "$mbps" != "null" ]]; then
            echo $((mbps * 1000 * 1000))
        else
            echo ""
        fi
        return 0
    fi
    local mbps
    mbps=$(sed -n "s/.*\"$key\": { \"selected_mbps\": \([0-9][0-9]*\).*/\1/p" "$BITRATE_SELECTION_JSON" | head -n1)
    if [[ -n "$mbps" ]]; then
        echo $((mbps * 1000 * 1000))
    else
        echo ""
    fi
}
# Monitor process resources (memory and CPU)
# Monitor process resources (memory and CPU using /proc for better CPU measurement)
# NOTE: UDP I/O processes typically show low CPU because they spend most time in kernel
# I/O wait states (blocked on socket operations), not executing user/kernel CPU instructions.
# This is expected behavior for network I/O bound workloads.
monitor_process() {
    local pid=$1
    local output_file=$2
    local label=$3
    
    # Only write header if file doesn't exist (for synchronous pre-sampling)
    if [[ ! -f "${output_file}" ]]; then
        echo "timestamp_ms,rss_kb,vsz_kb,cpu_percent,label" > "${output_file}"
    fi
    
    local start_time=$(date +%s%3N)
    
    # Read initial CPU stats from /proc
    local prev_stat=$(cat /proc/$pid/stat 2>/dev/null || echo "")
    local prev_utime=0
    local prev_stime=0
    local prev_time=$start_time
    
    if [[ -n "$prev_stat" ]]; then
        prev_utime=$(echo "$prev_stat" | awk '{print $14}')
        prev_stime=$(echo "$prev_stat" | awk '{print $15}')
    fi
    
    # Take an immediate first sample before the process might exit
    local stats=$(ps -p "$pid" -o rss=,vsz= 2>/dev/null || echo "0 0")
    local rss=$(echo "$stats" | awk '{print $1}')
    local vsz=$(echo "$stats" | awk '{print $2}')
    
    if [[ "$rss" != "0" ]]; then
        echo "0,${rss},${vsz},0.0,${label}" >> "${output_file}"
    fi
    
    while kill -0 "$pid" 2>/dev/null; do
        local current_time=$(date +%s%3N)
        local elapsed=$((current_time - start_time))
        
        # Get memory stats from ps
        stats=$(ps -p "$pid" -o rss=,vsz= 2>/dev/null || echo "0 0")
        rss=$(echo "$stats" | awk '{print $1}')
        vsz=$(echo "$stats" | awk '{print $2}')
        
        # Calculate CPU usage from /proc/[pid]/stat (more accurate for I/O-bound processes)
        local cpu=0.0
        local curr_stat=$(cat /proc/$pid/stat 2>/dev/null || echo "")
        
        if [[ -n "$curr_stat" && -n "$prev_stat" ]]; then
            local curr_utime=$(echo "$curr_stat" | awk '{print $14}')
            local curr_stime=$(echo "$curr_stat" | awk '{print $15}')
            
            # Calculate time delta in jiffies (typically 100 per second)
            local delta_time=$((current_time - prev_time))
            local delta_cpu=$((curr_utime + curr_stime - prev_utime - prev_stime))
            
            # Convert to CPU percentage: (delta_cpu_jiffies / clock_ticks_per_sec) / (delta_time_ms / 1000) * 100
            # Assuming 100 Hz (USER_HZ), so 1 jiffy = 10ms
            if [[ $delta_time -gt 0 ]]; then
                cpu=$(awk "BEGIN {printf \"%.2f\", ($delta_cpu * 10.0 * 100.0) / $delta_time}")
            fi
            
            prev_utime=$curr_utime
            prev_stime=$curr_stime
            prev_time=$current_time
            prev_stat="$curr_stat"
        fi
        
        if [[ "$rss" != "0" ]]; then
            echo "${elapsed},${rss},${vsz},${cpu},${label}" >> "${output_file}"
        fi
        
        sleep "$MONITOR_INTERVAL"
    done
}
calculate_stats() {
    local monitor_file=$1
    local metric_col=$2  # 2=rss, 3=vsz, 4=cpu
    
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
    local binary="$2"
    local test_file="$3"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    log_info "Testing ${lang}..."
    
    local output_file="${TEST_DIR}/${lang}_received.dat"
    local router_log="${TEST_DIR}/${lang}_router.log"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    local router_monitor="${TEST_DIR}/${lang}_router_monitor.csv"
    local recv_monitor="${TEST_DIR}/${lang}_recv_monitor.csv"
    local send_monitor="${TEST_DIR}/${lang}_send_monitor.csv"
    local perf_report="${TEST_DIR}/${lang}_perf.json"
    
    rm -f "${output_file}" "${router_log}" "${recv_log}" "${send_log}"
    rm -f "${router_monitor}" "${recv_monitor}" "${send_monitor}" "${perf_report}"
    
    # Start router in background
    log_info "  Starting ${lang} router..."
    eval "$binary --route --input-address \"127.0.0.1:${ROUTER_PORT}\" \
        --output-address \"127.0.0.1:${RECEIVER_PORT}\" --durationms 3000" > "${router_log}" 2>&1 &
    local router_pid=$!
    monitor_process "$router_pid" "${router_monitor}" "router" &
    local router_monitor_pid=$!
    
    # Start receiver in background
    log_info "  Starting ${lang} receiver..."
    eval "$binary --recv --file \"${output_file}\" --address \"127.0.0.1:${RECEIVER_PORT}\" \
        --counter 1" > "${recv_log}" 2>&1 &
    local recv_pid=$!
    monitor_process "$recv_pid" "${recv_monitor}" "recv" &
    local recv_monitor_pid=$!
    
    # Give router and receiver time to bind
    sleep 0.5
    
    if ! kill -0 "$router_pid" 2>/dev/null; then
        log_error "  ${lang} router failed to start"
        cat "${router_log}"
        kill "$recv_pid" "$recv_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    if ! kill -0 "$recv_pid" 2>/dev/null; then
        log_error "  ${lang} receiver failed to start"
        cat "${recv_log}"
        kill "$router_pid" "$router_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start sender
    local selected_bitrate_bps="${BITRATE_BPS}"
    # Fallback to bitrate_selection.json if default 1000000 unchanged
    if [[ -z "$selected_bitrate_bps" ]]; then
        selected_bitrate_bps=$(get_selected_bitrate_bps "$lang")
    fi
    if [[ -n "$selected_bitrate_bps" ]]; then
        log_info "  Starting ${lang} sender (target bitrate: ${selected_bitrate_bps} bps)..."
    else
        log_info "  Starting ${lang} sender (no target bitrate, unrestricted)..."
    fi
    local send_start=$(date +%s%3N)
    local bitrate_arg=""
    if [[ -n "$selected_bitrate_bps" ]]; then
        bitrate_arg="--bitrate ${selected_bitrate_bps}"
    fi
    eval "$binary --send --file \"${test_file}\" --address \"127.0.0.1:${ROUTER_PORT}\" \
        --counter 1 ${bitrate_arg}" > "${send_log}" 2>&1 &
    local send_pid=$!
    
    # Take immediate synchronous sample before background monitoring (critical for fast processes)
    echo "timestamp_ms,rss_kb,vsz_kb,cpu_percent,label" > "${send_monitor}"
    local send_stats=$(ps -p "$send_pid" -o rss=,vsz=,pcpu= 2>/dev/null || echo "0 0 0.0")
    local send_rss=$(echo "$send_stats" | awk '{print $1}')
    local send_vsz=$(echo "$send_stats" | awk '{print $2}')
    local send_cpu=$(echo "$send_stats" | awk '{print $3}')
    if [[ "$send_rss" != "0" ]]; then
        echo "0,${send_rss},${send_vsz},${send_cpu},send" >> "${send_monitor}"
    fi
    
    # Continue monitoring sender in background for additional samples
    monitor_process "$send_pid" "${send_monitor}" "send" &
    local send_monitor_pid=$!
    
    # Wait for sender to complete
    wait "$send_pid" 2>/dev/null || true
    local send_exit=$?
    local send_end=$(date +%s%3N)
    local send_duration=$((send_end - send_start))
    
    kill "$send_monitor_pid" 2>/dev/null || true
    wait "$send_monitor_pid" 2>/dev/null || true
    
    if [[ $send_exit -ne 0 ]]; then
        log_error "  ${lang} sender failed"
        cat "${send_log}"
        kill "$router_pid" "$recv_pid" "$router_monitor_pid" "$recv_monitor_pid" 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Wait for receiver to complete
    local wait_count=0
    while kill -0 "$recv_pid" 2>/dev/null && [[ $wait_count -lt 20 ]]; do
        sleep 0.1
        wait_count=$((wait_count + 1))
    done
    
    if kill -0 "$recv_pid" 2>/dev/null; then
        kill "$recv_pid" 2>/dev/null || true
    fi
    wait "$recv_pid" 2>/dev/null || true
    
    kill "$recv_monitor_pid" 2>/dev/null || true
    wait "$recv_monitor_pid" 2>/dev/null || true
    
    # Wait for router to finish its duration
    wait_count=0
    while kill -0 "$router_pid" 2>/dev/null && [[ $wait_count -lt 35 ]]; do
        sleep 0.1
        wait_count=$((wait_count + 1))
    done
    
    if kill -0 "$router_pid" 2>/dev/null; then
        kill "$router_pid" 2>/dev/null || true
    fi
    wait "$router_pid" 2>/dev/null || true
    
    kill "$router_monitor_pid" 2>/dev/null || true
    wait "$router_monitor_pid" 2>/dev/null || true
    
    # Verify output file exists
    if [[ ! -f "${output_file}" ]]; then
        log_error "  ${lang} receiver did not create output file"
        cat "${router_log}"
        cat "${recv_log}"
        cat "${send_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Compare files
    if ! diff -q "${test_file}" "${output_file}" > /dev/null 2>&1; then
        log_error "  ${lang} file content mismatch!"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Calculate performance metrics
    local file_size=$(wc -c < "${test_file}")
    local send_bytes=$(grep -o '{.*}' "${send_log}" | jq -r '.bytes_sent' 2>/dev/null || echo "$file_size")
    local recv_bytes=$(grep -o '{.*}' "${recv_log}" | jq -r '.bytes_received' 2>/dev/null || echo "$file_size")
    local routed_bytes=$(grep -o '{.*}' "${router_log}" | jq -r '.bytes_forwarded' 2>/dev/null || echo "0")
    local routed_packets=$(grep -o '{.*}' "${router_log}" | jq -r '.packets_forwarded' 2>/dev/null || echo "0")
    local send_elapsed=$(grep -o '{.*}' "${send_log}" | jq -r '.elapsed_ms' 2>/dev/null || echo "$send_duration")
    local recv_elapsed=$(grep -o '{.*}' "${recv_log}" | jq -r '.elapsed_ms' 2>/dev/null || echo "0")
    local router_elapsed=$(grep -o '{.*}' "${router_log}" | jq -r '.elapsed_ms' 2>/dev/null || echo "0")
    
    # Always use our timestamp-based measurement for consistent, accurate timing
    # (includes process startup overhead, not just the UDP send operation)
    if [[ "$send_duration" -gt 0 ]]; then
        send_elapsed="$send_duration"
    fi
    
    # Calculate bitrate
    local send_bitrate=0
    if [[ "$send_elapsed" -gt 0 ]]; then
        send_bitrate=$(awk "BEGIN {printf \"%.2f\", ($send_bytes * 8 * 1000) / $send_elapsed}")
    fi
    
    # Get memory stats for sender
    local send_mem_stats=$(calculate_stats "${send_monitor}" 2)
    local send_mem_min=$(echo "$send_mem_stats" | cut -d',' -f1)
    local send_mem_max=$(echo "$send_mem_stats" | cut -d',' -f2)
    local send_mem_avg=$(echo "$send_mem_stats" | cut -d',' -f3)
    
    # Get memory stats for receiver
    local recv_mem_stats=$(calculate_stats "${recv_monitor}" 2)
    local recv_mem_min=$(echo "$recv_mem_stats" | cut -d',' -f1)
    local recv_mem_max=$(echo "$recv_mem_stats" | cut -d',' -f2)
    local recv_mem_avg=$(echo "$recv_mem_stats" | cut -d',' -f3)
    
    # Get memory stats for router
    local router_mem_stats=$(calculate_stats "${router_monitor}" 2)
    local router_mem_min=$(echo "$router_mem_stats" | cut -d',' -f1)
    local router_mem_max=$(echo "$router_mem_stats" | cut -d',' -f2)
    local router_mem_avg=$(echo "$router_mem_stats" | cut -d',' -f3)
    
    # Get CPU stats for sender
    local send_cpu_stats=$(calculate_stats "${send_monitor}" 4)
    local send_cpu_min=$(echo "$send_cpu_stats" | cut -d',' -f1)
    local send_cpu_max=$(echo "$send_cpu_stats" | cut -d',' -f2)
    local send_cpu_avg=$(echo "$send_cpu_stats" | cut -d',' -f3)
    
    # Get CPU stats for receiver
    local recv_cpu_stats=$(calculate_stats "${recv_monitor}" 4)
    local recv_cpu_min=$(echo "$recv_cpu_stats" | cut -d',' -f1)
    local recv_cpu_max=$(echo "$recv_cpu_stats" | cut -d',' -f2)
    local recv_cpu_avg=$(echo "$recv_cpu_stats" | cut -d',' -f3)
    
    # Get CPU stats for router
    local router_cpu_stats=$(calculate_stats "${router_monitor}" 4)
    local router_cpu_min=$(echo "$router_cpu_stats" | cut -d',' -f1)
    local router_cpu_max=$(echo "$router_cpu_stats" | cut -d',' -f2)
    local router_cpu_avg=$(echo "$router_cpu_stats" | cut -d',' -f3)
    
    # Create performance report JSON
        cat > "${perf_report}" <<EOF
{
  "language": "${lang}",
  "test_type": "send-route-recv",
  "file_size_bytes": ${file_size},
  "sender": {
    "bytes_sent": ${send_bytes},
    "elapsed_ms": ${send_elapsed},
    "bitrate_bps": ${send_bitrate},
        "target_bitrate_bps": ${selected_bitrate_bps:-null},
    "memory_kb": {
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
    "elapsed_ms": ${router_elapsed},
    "memory_kb": {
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
    "memory_kb": {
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
    
    log_info "  ${GREEN}✓${NC} ${lang} passed (${file_size} bytes, ${routed_packets} packets)"
    if [[ -n "$selected_bitrate_bps" ]]; then
        log_perf "    Sender: ${send_mem_avg} KB RAM (peak: ${send_mem_max} KB), ${send_cpu_avg}% CPU (peak: ${send_cpu_max}%), ${send_bitrate} bps (target ${selected_bitrate_bps} bps)"
    else
        log_perf "    Sender: ${send_mem_avg} KB RAM (peak: ${send_mem_max} KB), ${send_cpu_avg}% CPU (peak: ${send_cpu_max}%), ${send_bitrate} bps"
    fi
    log_perf "    Router: ${router_mem_avg} KB RAM (peak: ${router_mem_max} KB), ${router_cpu_avg}% CPU (peak: ${router_cpu_max}%)"
    log_perf "    Receiver: ${recv_mem_avg} KB RAM (peak: ${recv_mem_max} KB), ${recv_cpu_avg}% CPU (peak: ${recv_cpu_max}%)"
    
    PASSED_TESTS=$((PASSED_TESTS + 1))
    return 0
}

main() {
    log_info "UDP Send-Route-Recv Performance Test Suite"
    log_info "==========================================="
    
    mkdir -p "${TEST_DIR}"
    
    # Create test file (100KB - maximum reliable size for current UDP implementation)
    # Note: Larger files experience packet loss on localhost without flow control
    local test_file="${TEST_DIR}/test_route_data.txt"
    log_info "Creating test file (1MB)..."
    dd if=/dev/urandom of="${test_file}" bs=1K count=1024 2>/dev/null
    
    local file_size=$(wc -c < "${test_file}")
    log_info "Test file: ${test_file} (${file_size} bytes)"
    echo ""
    
    # Test C
    if [[ -x "${PROJECT_ROOT}/bin/udptoolc" ]]; then
        test_language "C" "${PROJECT_ROOT}/bin/udptoolc" "${test_file}"
        echo ""
    else
        log_warn "C binary not found, skipping"
    fi
    
    # Test Go
    if [[ -x "${PROJECT_ROOT}/bin/udptoolgo" ]]; then
        test_language "Go" "${PROJECT_ROOT}/bin/udptoolgo" "${test_file}"
        echo ""
    else
        log_warn "Go binary not found, skipping"
    fi
    
    # Test Rust
    if [[ -x "${PROJECT_ROOT}/bin/udptoolrust" ]]; then
        test_language "Rust" "${PROJECT_ROOT}/bin/udptoolrust" "${test_file}"
        echo ""
    else
        log_warn "Rust binary not found, skipping"
    fi
    
    # Test .NET
    if [[ -f "${PROJECT_ROOT}/bin/udptooldotnet" ]]; then
        test_language ".NET" "${PROJECT_ROOT}/bin/udptooldotnet" "${test_file}"
        echo ""
    else
        log_warn ".NET binary not found, skipping"
    fi
    
    # Test Python
    if [[ -x "${PROJECT_ROOT}/bin/udptoolpython" ]]; then
        test_language "Python" "${PROJECT_ROOT}/bin/udptoolpython" "${test_file}"
        echo ""
    else
        log_warn "Python binary not found, skipping"
    fi
    
    # Test Java
    if [[ -x "${PROJECT_ROOT}/bin/udptooljava" ]]; then
        test_language "Java" "${PROJECT_ROOT}/bin/udptooljava" "${test_file}"
        echo ""
    else
        log_warn "Java binary not found, skipping"
    fi
    
    # Generate summary report
    log_info "Generating performance summary..."
    local summary_file="${TEST_DIR}/performance_summary.json"
    
    echo "{" > "${summary_file}"
    echo "  \"test_suite\": \"send-route-recv-performance\"," >> "${summary_file}"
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
        log_warn "No tests were run (no binaries found)"
        return 1
    else
        log_error "${RED}Some tests failed${NC}"
        return 1
    fi
}

main "$@"
