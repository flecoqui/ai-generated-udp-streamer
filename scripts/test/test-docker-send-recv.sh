#!/usr/bin/env bash
set -euo pipefail

# Test script to validate UDP send/recv functionality in Docker containers
# Each language implementation sends a file via UDP and receives it back
#
# Usage: [LANGUAGES="c go"] [BITRATE_BPS=1000000] test-docker-send-recv.sh
#   LANGUAGES: Space-separated list of languages to test (default: "c go rust dotnet python java")
#   BITRATE_BPS: Target transmission bitrate in bits per second (default: 1000000 = 1 Mbps)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TEST_DIR="${PROJECT_ROOT}/artifacts/docker-send-recv-test"
TEST_PORT=19999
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
    # Stop and remove any test containers
    docker ps -a --filter "name=udp-test-" --format "{{.Names}}" | xargs -r docker rm -f 2>/dev/null || true
}

trap cleanup EXIT INT TERM

test_language() {
    local lang="$1"
    local image="$2"
    local test_file="$3"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    log_info "Testing ${lang}..."
    
    # Create separate directories for sender and receiver
    local send_dir="${TEST_DIR}/${lang}_send"
    local recv_dir="${TEST_DIR}/${lang}_recv"
    mkdir -p "${send_dir}" "${recv_dir}"
    
    # Copy test file to sender directory
    cp "${test_file}" "${send_dir}/input.dat"
    
    local output_file="${recv_dir}/output.dat"
    local recv_log="${TEST_DIR}/${lang}_recv.log"
    local send_log="${TEST_DIR}/${lang}_send.log"
    
    rm -f "${recv_log}" "${send_log}"
    
    local container_recv="udp-test-${lang,,}-recv"
    local container_send="udp-test-${lang,,}-send"
    
    # Start receiver container with its own volume
    log_info "  Starting ${lang} receiver container..."
    if ! docker run -d \
        --name "${container_recv}" \
        --network host \
        -v "${recv_dir}:/workspace" \
        "${image}" \
        --recv \
        --file "/workspace/output.dat" \
        --address "127.0.0.1:${TEST_PORT}" \
        --counter 1 \
        > "${recv_log}" 2>&1; then
        log_error "  ${lang} receiver container failed to start"
        cat "${recv_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Give receiver time to bind to port
    sleep 1
    
    # Check if receiver container is still running
    if ! docker ps --filter "name=${container_recv}" --format "{{.Names}}" | grep -q "${container_recv}"; then
        log_error "  ${lang} receiver container exited prematurely"
        docker logs "${container_recv}" 2>&1 | tee -a "${recv_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Start sender container with its own volume
    log_info "  Starting ${lang} sender container @ $((BITRATE_BPS / 1000)) kbps..."
    if ! docker run -d \
        --name "${container_send}" \
        --network host \
        -v "${send_dir}:/workspace:ro" \
        "${image}" \
        --send \
        --file "/workspace/input.dat" \
        --address "127.0.0.1:${TEST_PORT}" \
        --counter 1 \
        --bitrate "${BITRATE_BPS}" \
        > "${send_log}" 2>&1; then
        log_error "  ${lang} sender container failed to start"
        cat "${send_log}"
        docker logs "${container_recv}" 2>&1 | tee -a "${recv_log}"
        docker rm -f "${container_recv}" >/dev/null 2>&1
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Wait for sender to complete
    local wait_count=0
    while docker ps --filter "name=${container_send}" --format "{{.Names}}" | grep -q "${container_send}"; do
        sleep 0.2
        wait_count=$((wait_count + 1))
        if [ $wait_count -gt 50 ]; then
            log_error "  ${lang} sender container timeout"
            docker logs "${container_send}" 2>&1 | tee -a "${send_log}"
            docker rm -f "${container_send}" "${container_recv}" >/dev/null 2>&1
            FAILED_TESTS=$((FAILED_TESTS + 1))
            return 1
        fi
    done
    
    docker logs "${container_send}" 2>&1 | tee -a "${send_log}" >/dev/null
    docker rm -f "${container_send}" >/dev/null 2>&1
    
    # Wait for receiver to finish
    wait_count=0
    while docker ps --filter "name=${container_recv}" --format "{{.Names}}" | grep -q "${container_recv}"; do
        sleep 0.2
        wait_count=$((wait_count + 1))
        if [ $wait_count -gt 50 ]; then
            log_warn "  ${lang} receiver container didn't exit, stopping it"
            break
        fi
    done
    
    docker logs "${container_recv}" 2>&1 | tee -a "${recv_log}" >/dev/null
    docker rm -f "${container_recv}" >/dev/null 2>&1
    
    # Check if output file was created
    if [[ ! -f "${output_file}" ]]; then
        log_error "  ${lang} receiver did not create output file"
        log_error "  Expected: ${output_file}"
        log_error "  Receiver directory contents:"
        ls -la "${recv_dir}/"
        log_error "  Receiver log:"
        cat "${recv_log}"
        log_error "  Sender log:"
        cat "${send_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Compare files
    if ! diff -q "${send_dir}/input.dat" "${output_file}" > /dev/null 2>&1; then
        log_error "  ${lang} file content mismatch!"
        log_error "  Original: $(wc -c < "${send_dir}/input.dat") bytes"
        log_error "  Received: $(wc -c < "${output_file}") bytes"
        log_error "  Receiver log:"
        cat "${recv_log}"
        log_error "  Sender log:"
        cat "${send_log}"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
    
    # Verify metrics (extract JSON from logs, skipping container ID line)
    local send_bytes=$(grep -o '{.*}' "${send_log}" | jq -r '.bytes_sent' 2>/dev/null || echo "0")
    local recv_bytes=$(grep -o '{.*}' "${recv_log}" | jq -r '.bytes_received' 2>/dev/null || echo "0")
    local expected_bytes=$(wc -c < "${send_dir}/input.dat")
    
    if [[ "${send_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} sender reported ${send_bytes} bytes, expected ${expected_bytes}"
    fi
    
    if [[ "${recv_bytes}" != "${expected_bytes}" ]]; then
        log_warn "  ${lang} receiver reported ${recv_bytes} bytes, expected ${expected_bytes}"
    fi
    
    log_info "  ${GREEN}✓${NC} ${lang} passed (${expected_bytes} bytes)"
    PASSED_TESTS=$((PASSED_TESTS + 1))
    return 0
}

main() {
    log_info "Docker UDP Send/Recv Test Suite"
    log_info "================================"
    
    # Create test directory
    mkdir -p "${TEST_DIR}"
    
    # Create test file with known content
    local test_file="${TEST_DIR}/test_data.txt"
    log_info "Creating test file..."
    {
        echo "Docker UDP Send/Recv Test Data"
        echo "==============================="
        echo ""
        echo "This file contains test data to verify UDP transmission in Docker."
        echo "It includes multiple lines and special characters: !@#$%^&*()"
        echo ""
        for i in {1..10}; do
            echo "Line $i: The quick brown fox jumps over the lazy dog."
        done
        echo ""
        echo "Binary data test: $(printf '\x00\x01\x02\x03\x04\x05')"
        echo "End of test data."
    } > "${test_file}"
    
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
            test_language "$lang" "$image" "${test_file}"
        else
            log_warn "${lang} Docker image not found, skipping"
        fi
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
        log_warn "No tests were run (no Docker images found)"
        return 1
    else
        log_error "${RED}Some tests failed${NC}"
        return 1
    fi
}

main "$@"
