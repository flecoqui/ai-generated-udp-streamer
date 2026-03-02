#!/usr/bin/env bash
# Auto-select safe bitrate for each language implementation.
# Strategy: start at START_Mbps (default 1), increment by 1 Mbps until any packet loss (>0 bytes lost) occurs.
# Last bitrate with zero loss is recorded. Maximum bitrate with zero packet loss is selected.
# Test: sends 1MB file once at each bitrate level, checking for complete transmission.
# Output: bitrate_selection.json in repo root.
# Optional env vars:
#   LANGUAGES="c go rust dotnet python java"  (subset allowed)
#   START_Mbps=1            # starting bitrate
#   MAX_Mbps=200            # upper safety cap
#   TEST_FILE_SIZE=1048576  # 1 MB test file
#   PORT_BASE=6100
# Requires build toolchains present. Safe to re-run; rebuilds.

set -euo pipefail

LANGUAGES=${LANGUAGES:-"c go rust dotnet python java"}
START_Mbps=${START_Mbps:-1}
MAX_Mbps=${MAX_Mbps:-200}
TEST_FILE_SIZE=${TEST_FILE_SIZE:-104857600}  # 100 MB
TEST_FILE=${TEST_FILE:-/tmp/bitrate_test.dat}
PORT_BASE=${PORT_BASE:-6100}
OUT_JSON=bitrate_selection.json
TMP_DIR=$(mktemp -d /tmp/bitrate-select-XXXX)
trap 'rm -rf "$TMP_DIR"' EXIT

# Helper: logging function (output to stderr to avoid polluting function returns)
log() { echo "[select-bitrate] $*" >&2; }

# Generate test file (1 MiB) - always regenerate to ensure correct size
log "Generating ${TEST_FILE_SIZE}-byte test file..."
head -c ${TEST_FILE_SIZE} /dev/urandom > "$TEST_FILE"
log "Test file ready: $TEST_FILE ($(wc -c < "$TEST_FILE") bytes)"

# Helper: extract numeric field from JSON
extract_field() { # json field
  local json=$1 field=$2
  printf '%s' "$json" | sed -n "s/.*\"$field\":\([0-9][0-9]*\).*/\1/p" | head -n1
}

# Helper: extract field that might be null
extract_field_allow_null() { # json field
  local json=$1 field=$2
  printf '%s' "$json" | sed -n "s/.*\"$field\":\([0-9][0-9]*\|null\).*/\1/p" | head -n1
}

# Build and run functions for each language
build_c() {
  log "Building C implementation..."
  gcc -O2 -std=c17 -Wall -Wextra -o "$TMP_DIR/udptool_c" src/c/udptoolc/main.c 2>&1 | grep -v "^$" || true
}
run_c() { "$TMP_DIR/udptool_c" "$@"; }

build_go() {
  log "Building Go implementation..."
  (cd src/go/udptoolgo && go build -o "$TMP_DIR/udptool_go" .) 2>&1 | grep -v "^$" || true
}
run_go() { "$TMP_DIR/udptool_go" "$@"; }

build_rust() {
  log "Building Rust implementation..."
  (cd src/rust/udptoolrust && cargo build --quiet --release) 2>&1 | grep -v "^$" || true
  cp src/rust/udptoolrust/target/release/udptoolrust "$TMP_DIR/udptool_rust"
}
run_rust() { "$TMP_DIR/udptool_rust" "$@"; }

build_dotnet() {
  log "Building .NET implementation..."
  dotnet publish -c Release --self-contained -r linux-x64 -o "$TMP_DIR/dotnet" src/dotnet/udptooldotnet/udptooldotnet.csproj 2>&1 | grep -v "^$" || true
}
run_dotnet() { "$TMP_DIR/dotnet/udptooldotnet" "$@"; }

build_python() { 
  log "Python implementation ready (no build required)..."
}
run_python() { python3 src/python/udptoolpython/main.py "$@"; }

build_java() {
  log "Building Java implementation..."
  mkdir -p "$TMP_DIR/java"
  javac -d "$TMP_DIR/java" $(find src/java/udptooljava/src/main/java -name '*.java') 2>&1 | grep -v "^$" || true
}
run_java() { java -cp "$TMP_DIR/java" com.example.udptool.Main "$@"; }

select_for_language() { # lang
  local lang=$1
  local port=$2
  local address="127.0.0.1:$port"
  local build_fn=build_$lang
  local run_fn=run_$lang

  log "Building $lang implementation";
  if ! $build_fn; then
    log "Build failed for $lang"
    echo "$lang:0"
    return 1
  fi

  local current=$START_Mbps
  local last_good=-1
  while [ $current -le $MAX_Mbps ]; do
    local bitrate_bps=$((current * 1000 * 1000))
    log ""
    log "$lang: Testing ${current} Mbps ($bitrate_bps bps)";

    # Concurrency run: receiver and sender
    local recv_log="$TMP_DIR/recv_${lang}_${current}.json"
    local send_log="$TMP_DIR/send_${lang}_${current}.json"
    local recv_file="$TMP_DIR/recv_${lang}_${current}.dat"

    # Calculate timeout: (file_size * 8 bits) / bitrate + 10 second buffer
    # Use bash arithmetic to avoid zero: at 1 Mbps, 1MB takes 8 seconds
    local transmission_time_sec=$(( (TEST_FILE_SIZE * 8 / bitrate_bps) + 15 ))
    if [ $transmission_time_sec -lt 10 ]; then
      transmission_time_sec=10
    fi
    
    # Start receiver in background with generous timeout
    $run_fn --recv --file "$recv_file" --address "$address" --counter 1 >"$recv_log" 2>&1 &
    local recv_pid=$!
    
    # Small delay to ensure receiver is bound
    sleep 0.5
    
    # Send file once at target bitrate
    $run_fn --send --file "$TEST_FILE" --address "$address" --counter 1 --bitrate $bitrate_bps >"$send_log" 2>&1 || true
    
    # Give receiver time to complete, then kill if still running
    sleep 2
    if ps -p $recv_pid > /dev/null 2>&1; then
      kill $recv_pid 2>/dev/null || true
      wait $recv_pid 2>/dev/null || true
    fi

    # Verify output files exist
    if [ ! -s "$recv_log" ] || [ ! -s "$send_log" ]; then
      log "$lang @ ${current} Mbps: missing output files"
      if [ -f "$send_log" ]; then
        log "Send log: $(cat "$send_log" 2>&1 | head -1)"
      fi
      if [ -f "$recv_log" ]; then
        log "Recv log: $(cat "$recv_log" 2>&1 | head -1)"
      fi
      break
    fi

    # Parse metrics
    local send_json recv_json
    send_json=$(cat "$send_log")
    recv_json=$(cat "$recv_log")
    local bytes_sent bytes_received recv_bitrate_bps
    bytes_sent=$(extract_field "$send_json" bytes_sent)
    bytes_received=$(extract_field "$recv_json" bytes_received)
    recv_bitrate_bps=$(extract_field "$recv_json" recv_bitrate_bps)
    
    if [ -z "$bytes_sent" ] || [ -z "$bytes_received" ]; then
      log "$lang @ ${current} Mbps: failed to parse metrics (sent='$bytes_sent', recv='$bytes_received')"
      break
    fi
    
    # Convert recv bitrate to Mbps for display
    local recv_mbps="N/A"
    if [ -n "$recv_bitrate_bps" ] && [ "$recv_bitrate_bps" -gt 0 ] 2>/dev/null; then
      recv_mbps=$(awk -v bps="$recv_bitrate_bps" 'BEGIN {printf "%.2f", bps/1000000}')
    fi
    
    # Check for packet loss
    local loss=$((bytes_sent - bytes_received))
    if [ $loss -eq 0 ]; then
      # Verify file integrity by comparing checksums
      local file_match="unknown"
      if [ -f "$recv_file" ] && [ -f "$TEST_FILE" ]; then
        local send_checksum recv_checksum
        send_checksum=$(md5sum "$TEST_FILE" | awk '{print $1}')
        recv_checksum=$(md5sum "$recv_file" | awk '{print $1}')
        if [ "$send_checksum" == "$recv_checksum" ]; then
          file_match="✓ identical"
        else
          file_match="✗ corrupted"
          log "$lang @ ${current} Mbps: WARNING - file corruption detected!"
        fi
      fi
      
      last_good=$current
      log "$lang @ ${current} Mbps: ✓ zero loss (sent=${bytes_sent}, recv=${bytes_received}, recv_rate=${recv_mbps} Mbps, file=${file_match})"
      
      # If file is corrupted despite zero packet loss, treat as failure
      if [ "$file_match" == "✗ corrupted" ]; then
        log "$lang @ ${current} Mbps: File integrity check failed"
        log "$lang: maximum zero-loss bitrate = ${last_good} Mbps (note: last test had file corruption)"
        break
      fi
      
      # Try next higher bitrate
      current=$((current + 1))
    else
      log "$lang @ ${current} Mbps: ✗ packet loss detected (lost=$loss bytes, recv_rate=${recv_mbps} Mbps)"
      log "$lang: maximum zero-loss bitrate = ${last_good} Mbps"
      break
    fi
  done

  if [ $last_good -eq -1 ]; then
    log "$lang: FAILED - no zero-loss bitrate found (even ${START_Mbps} Mbps has packet loss)"
    echo "$lang:0"
  else
    log "$lang: SUCCESS - selected bitrate = ${last_good} Mbps"
    echo "$lang:$last_good"
  fi
}

# Execute selection
log "Starting bitrate selection for languages: $LANGUAGES"
log "Starting bitrate: ${START_Mbps} Mbps, Max bitrate: ${MAX_Mbps} Mbps"
log "=========================================="
declare -A results
port_offset=0
for lang in $LANGUAGES; do
  port=$((PORT_BASE + port_offset))
  log ""
  log "Testing $lang on port $port..."
  sel=$(select_for_language "$lang" "$port")
  results[$lang]="${sel#*:}"
  port_offset=$((port_offset + 1))
done

log ""
log "=========================================="
log "Bitrate selection complete!"
log "=========================================="

# Write JSON (properly formatted)
{
  echo '{'
  first=1
  for lang in $LANGUAGES; do
    if [ $first -eq 0 ]; then echo ','; fi
    first=0
    bitrate=${results[$lang]:-0}
    printf '  "%s": { "selected_mbps": %s }' "$lang" "$bitrate"
  done
  echo ''
  echo '}'
} > "$OUT_JSON"

log ""
for lang in $LANGUAGES; do
  bitrate=${results[$lang]:-0}
  log "$lang: ${bitrate} Mbps"
done

log ""
log "Results written to: $OUT_JSON"
cat "$OUT_JSON"

exit 0
