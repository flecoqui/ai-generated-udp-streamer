#!/usr/bin/env bash
set -euo pipefail

# Test script to validate UDP send->route->recv functionality across all languages
# Each language implementation routes UDP packets from a sender to a receiver
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-send-route-recv.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/send-route-recv-test"
SEND_PORT=20000
RECV_PORT=20001
TIMEOUT_SEC=30
LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
BITRATE_BPS=${BITRATE_BPS:-1000000}

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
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

cleanup() {
    # Kill any background processes
    jobs -p | xargs -r kill 2>/dev/null || true
    wait 2>/dev/null || true
}

trap cleanup EXIT INT TERM

test_language() {
    local lang="$1"
    local binary="$2"
    local test_file="$3"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    log_info "Testing ${lang}..."
    
    local output_file="${TEST_DIR}/${lang}_routed.dat"
    local route_log="${TEST_DIR}/${lang}_route.log"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    
    rm -f "${output_file}" "${route_log}" "${recv_log}" "${send_log}"
    
    # Start router in background
    log_info "  Starting ${lang} router (127.0.0.1:${SEND_PORT} -> 127.0.0.1:${RECV_PORT})..."
    timeout ${TIMEOUT_SEC} "${binary}" --route \
        --input-address "127.0.0.1:${SEND_PORT}" \
        --output-address "127.0.0.1:${RECV_PORT}" \
        --durationms 3000 \
        > "${route_log}" 2>&1 &
    local route_pid=$!
    
    # Give router time to bind to port
    sleep 0.5
    
    # Check if router is still running
    if ! kill -0 ${route_pid} 2>/dev/null; then
        log_error "  ${lang} router failed to start"
        cat "${route_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start receiver in background
    log_info "  Starting ${lang} receiver on port ${RECV_PORT}..."
    timeout ${TIMEOUT_SEC} "${binary}" --recv \
        --file "${output_file}" \
        --address "127.0.0.1:${RECV_PORT}" \
        --counter 1 \
        > "${recv_log}" 2>&1 &
    local recv_pid=$!
    
    # Give receiver time to bind to port
    sleep 0.5
    
    # Check if receiver is still running
    if ! kill -0 ${recv_pid} 2>/dev/null; then
        log_error "  ${lang} receiver failed to start"
        cat "${recv_log}"
        kill ${route_pid} 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Send file to router
    log_info "  Starting ${lang} sender to port ${SEND_PORT} @ $((BITRATE_BPS / 1000)) kbps..."
    if ! timeout ${TIMEOUT_SEC} "${binary}" --send \
        --file "${test_file}" \
        --address "127.0.0.1:${SEND_PORT}" \
        --counter 1 \
        --bitrate "${BITRATE_BPS}" \
        > "${send_log}" 2>&1; then
        log_error "  ${lang} sender failed"
        cat "${send_log}"
        kill ${route_pid} ${recv_pid} 2>/dev/null || true
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Wait for receiver to finish
    wait ${recv_pid} 2>/dev/null || true
    
    # Wait for router to finish naturally (it will exit after its duration)
    wait ${route_pid} 2>/dev/null || true
    
    # Check if output file was created
    if [[ ! -f "${output_file}" ]]; then
        log_error "  ${lang} receiver did not create output file"
        log_error "  Router log:"
        cat "${route_log}"
        log_error "  Receiver log:"
        cat "${recv_log}"
        log_error "  Sender log:"
        cat "${send_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Compare files
    if ! diff -q "${test_file}" "${output_file}" > /dev/null 2>&1; then
        log_error "  ${lang} file content mismatch!"
        log_error "  Original: $(wc -c < "${test_file}") bytes"
        log_error "  Received: $(wc -c < "${output_file}") bytes"
        log_error "  Router log:"
        cat "${route_log}"
        log_error "  Receiver log:"
        cat "${recv_log}"
        log_error "  Sender log:"
        cat "${send_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Verify metrics
    local send_bytes=$(jq -r '.bytes_sent' "${send_log}" 2>/dev/null || echo "0")
    local recv_bytes=$(jq -r '.bytes_received' "${recv_log}" 2>/dev/null || echo "0")
    local route_bytes=$(jq -r '.bytes_forwarded' "${route_log}" 2>/dev/null || echo "0")
    local route_packets=$(jq -r '.packets_forwarded' "${route_log}" 2>/dev/null || echo "0")
    local expected_bytes=$(wc -c < "${test_file}")
    
    if [[ "${send_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} sender reported ${send_bytes} bytes, expected ${expected_bytes}"
    fi
    
    if [[ "${recv_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} receiver reported ${recv_bytes} bytes, expected ${expected_bytes}"
    fi
    
    if [[ "${route_bytes}" == "0" ]]; then
        log_warn "  ${lang} router reported 0 bytes forwarded"
    fi
    
    if [[ "${route_packets}" == "0" ]]; then
        log_warn "  ${lang} router reported 0 packets forwarded"
    fi
    
    log_info "  ${GREEN}✓${NC} ${lang} passed (${expected_bytes} bytes, ${route_packets} packets routed)"
    PASSED_TESTS=$((PASSED_TESTS + 1))
    return 0
}

main() {
    log_info "UDP Send->Route->Recv Test Suite"
    log_info "================================="
    
    # Create test directory
    mkdir -p "${TEST_DIR}"
    
    # Create test file with known content
    local test_file="${TEST_DIR}/test_route_data.txt"
    log_info "Creating test file..."
    {
        echo "UDP Route Test Data"
        echo "==================="
        echo ""
        echo "This file tests UDP packet routing through a router."
        echo "Path: Sender -> Router -> Receiver"
        echo ""
        for i in {1..15}; do
            echo "Packet line $i: Lorem ipsum dolor sit amet, consectetur adipiscing elit."
        done
        echo ""
        echo "Binary test: $(printf '\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09')"
        echo "End of routing test data."
    } > "${test_file}"
    
    local file_size=$(wc -c < "${test_file}")
    log_info "Test file: ${test_file} (${file_size} bytes)"
    log_info "Route: Sender (port ${SEND_PORT}) -> Router -> Receiver (port ${RECV_PORT})"
    log_info "Testing languages: ${LANGUAGES}"
    log_info "Bitrate: $((BITRATE_BPS / 1000000)) Mbps"
    echo ""
    
    # Test each language if in LANGUAGES list
    for lang in ${LANGUAGES}; do
        case "$lang" in
            c)
                if [[ -x "${PROJECT_ROOT}/bin/udptoolc" ]]; then
                    test_language "C" "${PROJECT_ROOT}/bin/udptoolc" "${test_file}"
                else
                    log_warn "C binary not found, skipping"
                fi
                ;;
            go)
                if [[ -x "${PROJECT_ROOT}/bin/udptoolgo" ]]; then
                    test_language "Go" "${PROJECT_ROOT}/bin/udptoolgo" "${test_file}"
                else
                    log_warn "Go binary not found, skipping"
                fi
                ;;
            rust)
                if [[ -x "${PROJECT_ROOT}/bin/udptoolrust" ]]; then
                    test_language "Rust" "${PROJECT_ROOT}/bin/udptoolrust" "${test_file}"
                else
                    log_warn "Rust binary not found, skipping"
                fi
                ;;
            dotnet)
                if [[ -x "${PROJECT_ROOT}/bin/udptooldotnet" ]]; then
                    test_language ".NET" "${PROJECT_ROOT}/bin/udptooldotnet" "${test_file}"
                else
                    log_warn ".NET binary not found, skipping"
                fi
                ;;
            python)
                local python_binary="${PROJECT_ROOT}/bin/udptoolpython"
                if [[ -x "${python_binary}" ]]; then
                    test_language "Python" "${python_binary}" "${test_file}"
                else
                    log_warn "Python binary not found, skipping"
                fi
                ;;
            java)
                if [[ -x "${PROJECT_ROOT}/bin/udptooljava" ]]; then
                    test_language "Java" "${PROJECT_ROOT}/bin/udptooljava" "${test_file}"
                else
                    log_warn "Java binary not found, skipping"
                fi
                ;;
            *)
                log_warn "Unknown language: $lang, skipping"
                ;;
        esac
        echo ""
    done
    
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
