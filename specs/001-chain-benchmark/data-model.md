# Data Model: Multi-Language UDP Routing Chain Benchmark

**Feature**: 001-chain-benchmark  
**Phase**: 1 - Design & Contracts  
**Date**: 2025-11-20

## Overview

This document defines the data structures used by the chain benchmark system, including configuration, runtime state, metrics collection, and result aggregation. All entities use plain text formats (Bash variables, CSV, JSON) for simplicity and tool compatibility.

---

## 1. Chain Configuration

**Purpose**: Defines the benchmark test parameters and router sequence

**Fields**:
- `CHAIN_DURATION_MS` (integer): Sender runtime in milliseconds (default: 1800000 = 30 minutes)
- `ROUTER_DURATION_MS` (integer): Router runtime in milliseconds (default: CHAIN_DURATION_MS + 5000)
- `RECEIVER_DURATION_MS` (integer): Receiver runtime in milliseconds (default: ROUTER_DURATION_MS + 5000)
- `BITRATE_BPS` (integer): Target transmission bitrate in bits per second (default: 1000000)
- `PAYLOAD_FILE` (string): Path to test payload file (default: artifacts/aks-chain-load-test/chain_payload.txt)
- `PAYLOAD_SIZE` (integer): Test payload size in bytes (default: 1539)
- `ROUTER_SEQUENCE` (array): Ordered list of router languages ["c", "go", "rust", "java", "dotnet", "python"]
- `PORT_BASE` (integer): Starting port number for router chain (default: 20100)

**Validation Rules**:
- `CHAIN_DURATION_MS` must be > 0 and divisible by 1000 (whole seconds)
- `BITRATE_BPS` must be > 0 and <= 10000000 (10 Mbps max to avoid cluster saturation)
- `ROUTER_SEQUENCE` must contain 6 unique language names from: [c, go, rust, dotnet, python, java]
- `PORT_BASE` must be in range 20000-30000 to avoid conflicts with system ports

**Storage**: Bash script variables at runtime, no persistent storage

---

## 2. Router Pod Specification

**Purpose**: Defines a single router in the chain with its connectivity

**Fields**:
- `pod_name` (string): Kubernetes pod name (format: `udp-chain-<language>-router`, e.g., `udp-chain-go-router`)
- `language` (string): Router implementation language (c | go | rust | java | dotnet | python)
- `image` (string): ACR container image (format: `<ACR_SERVER>/udptool-<language>:latest`)
- `input_port` (integer): Port this router listens on (20100-20106)
- `output_address` (string): Next router's IP:port (format: `<pod_ip>:<port>`, e.g., `10.244.1.15:20101`)
- `duration_ms` (integer): Router runtime duration (from ROUTER_DURATION_MS)
- `position` (integer): Position in chain (0-5, where 0=first router receiving from sender)

**Relationships**:
- Each router has exactly one predecessor (previous router or sender) providing `input_port` traffic
- Each router has exactly one successor (next router or receiver) defined by `output_address`
- First router (position=0, C) receives from sender
- Last router (position=5, Python) sends to receiver

**State Transitions**:
1. **Pending**: Pod created, waiting for Kubernetes scheduler
2. **Running**: Container started, waiting for Ready condition (udptool process listening)
3. **Ready**: Accepting UDP traffic on `input_port`
4. **Completed**: Duration elapsed, pod status=Succeeded
5. **Failed**: Error or crash, pod status=Failed

**Validation Rules**:
- `pod_name` must be unique within namespace
- `image` must exist in ACR and match language
- `input_port` must be unique across all routers in chain
- `output_address` IP must be reachable (previous pod's IP)

---

## 3. Metrics Sample (CSV)

**Purpose**: Single time-series data point for pod resource usage

**CSV Schema** (`*_stats.csv`):
```csv
timestamp,mem_mb,cpu_percent,role
1732104520,2.45,3.20,router
1732104521,2.48,3.15,router
```

**Fields**:
- `timestamp` (integer): Unix epoch seconds (e.g., 1732104520)
- `mem_mb` (float): Memory usage in megabytes (e.g., 2.45)
- `cpu_percent` (float): CPU usage as percentage (e.g., 3.20 = 3.2%)
- `role` (string): Pod role (sender | router | receiver)

**Validation Rules**:
- `timestamp` must be monotonically increasing within file
- `mem_mb` must be >= 0
- `cpu_percent` must be >= 0 and <= 800 (assuming 8-core limit)
- CSV must have header row

**Aggregation**:
From metrics samples, calculate:
- `samples_count`: Number of valid data points
- `min_value`: Minimum metric value
- `max_value`: Maximum metric value
- `avg_value`: Arithmetic mean

---

## 4. Pod Metrics Log (JSON)

**Purpose**: Application-level performance metrics emitted by udptool process

**JSON Schema** (pod logs, e.g., `c-router.log`):
```json
{
  "event": "udptool_stub",
  "language": "c",
  "mode": "route",
  "file": null,
  "address": null,
  "input_address": "0.0.0.0:20100",
  "output_address": "10.244.1.15:20101",
  "counter": 0,
  "duration_ms": 1805000,
  "bitrate_bps": null,
  "files_processed": 0,
  "bytes_sent": 0,
  "bytes_received": 11046942,
  "bytes_forwarded": 11046942,
  "packets_forwarded": 7178,
  "elapsed_ms": 1800123,
  "recv_bitrate_bps": null
}
```

**Fields** (subset relevant to routing):
- `language` (string): Implementation language
- `mode` (string): Must be "route"
- `input_address` (string): Listener address (0.0.0.0:<port>)
- `output_address` (string): Forward destination (<ip>:<port>)
- `duration_ms` (integer): Configured runtime duration
- `bytes_received` (integer): Total bytes received on input socket
- `bytes_forwarded` (integer): Total bytes forwarded to output socket
- `packets_forwarded` (integer): Total UDP packets forwarded
- `elapsed_ms` (integer): Actual runtime in milliseconds

**Validation Rules**:
- `mode` must equal "route" for router pods
- `bytes_forwarded` should equal `bytes_received` (no packet drops ideally)
- `packets_forwarded` must be > 0 for successful test
- `elapsed_ms` should be within 5% of `duration_ms`

---

## 5. Benchmark Result (JSON)

**Purpose**: Aggregated benchmark results for entire chain test

**JSON Schema** (`chain_summary.json`):
```json
{
  "test_suite": "aks-chain-benchmark",
  "chain_duration_ms": 1800000,
  "router_duration_ms": 1805000,
  "receiver_duration_ms": 1810000,
  "target_bitrate_bps": 1000000,
  "router_sequence": ["c", "go", "rust", "java", "dotnet", "python"],
  "timestamp": "2025-11-20T10:30:00Z",
  "data_integrity": {
    "expected_checksum": "a1b2c3d4...",
    "actual_checksum": "a1b2c3d4...",
    "status": "pass",
    "packet_loss_percent": 0.12
  },
  "sender": {
    "bytes_sent": 220000000,
    "files_sent": 143000,
    "elapsed_ms": 1800045,
    "bitrate_bps": 977777.78,
    "memory_mb": {"min": 0.55, "max": 0.90, "avg": 0.62},
    "cpu_percent": {"min": 1.20, "max": 2.10, "avg": 1.65}
  },
  "routers": [
    {
      "language": "c",
      "position": 0,
      "bytes_received": 220000000,
      "bytes_forwarded": 219900000,
      "packets_forwarded": 142800,
      "elapsed_ms": 1800123,
      "memory_mb": {"min": 0.52, "max": 0.88, "avg": 0.58},
      "cpu_percent": {"min": 1.10, "max": 1.90, "avg": 1.52}
    },
    {
      "language": "go",
      "position": 1,
      "bytes_received": 219900000,
      "bytes_forwarded": 219800000,
      "packets_forwarded": 142750,
      "elapsed_ms": 1800156,
      "memory_mb": {"min": 2.00, "max": 4.20, "avg": 2.15},
      "cpu_percent": {"min": 2.80, "max": 3.50, "avg": 3.15}
    }
    // ... (4 more routers: rust, java, dotnet, python)
  ],
  "receiver": {
    "bytes_received": 219500000,
    "files_received": 142600,
    "elapsed_ms": 1810200,
    "bitrate_bps": 975555.56,
    "memory_mb": {"min": 1.80, "max": 5.20, "avg": 2.10},
    "cpu_percent": {"min": 0.80, "max": 1.20, "avg": 0.95}
  },
  "summary": {
    "total_throughput_bps": 975555.56,
    "end_to_end_latency_ms": 10155,
    "total_packets_sent": 143000,
    "total_packets_received": 142600,
    "chain_efficiency_percent": 99.72
  }
}
```

**Field Descriptions**:
- `test_suite`: Always "aks-chain-benchmark"
- `data_integrity.status`: "pass" | "fail" (checksum match result)
- `data_integrity.packet_loss_percent`: (1 - bytes_received/bytes_sent) × 100
- `routers[].position`: Index in chain (0-5)
- `summary.end_to_end_latency_ms`: receiver.elapsed_ms - sender.elapsed_ms
- `summary.chain_efficiency_percent`: (receiver.bytes / sender.bytes) × 100

**Validation Rules**:
- `routers` array must have exactly 6 elements
- `router_sequence` order must match `routers[].position` ordering
- All `bytes_forwarded` values should be within 1% of `bytes_received` for same router
- `chain_efficiency_percent` should be >= 95% per success criteria

---

## 6. Test Payload

**Purpose**: Data file transmitted repeatedly by sender and validated by receiver

**Fields**:
- `file_path` (string): Location in ConfigMap (mounted as /data/input.dat in sender pod)
- `file_size` (integer): Size in bytes (default: 1539)
- `content` (text): Multi-line text with header, segments, footer
- `checksum` (string): SHA256 hash for integrity validation

**Validation Rules**:
- File size must match ConfigMap data length
- Content must be UTF-8 text (no null bytes to avoid shell escaping issues)
- Checksum must be recalculated if content changes

**Generation** (in test script):
```bash
cat > "${PAYLOAD_FILE}" <<EOF
AKS UDP Chain Benchmark
=======================
Sender -> C -> Go -> Rust -> Java -> DotNet -> Python -> Receiver
[20 segments of lorem ipsum text]
End of chain benchmark payload.
EOF
```

---

## Entity Relationship Diagram

```
Chain Configuration
    ↓ (defines)
    ├─→ Sender Pod
    │       ↓ sends to
    │   Router Pod (C, position=0)
    │       ↓ forwards to
    │   Router Pod (Go, position=1)
    │       ↓ forwards to
    │   Router Pod (Rust, position=2)
    │       ↓ forwards to
    │   Router Pod (Java, position=3)
    │       ↓ forwards to
    │   Router Pod (DotNet, position=4)
    │       ↓ forwards to
    │   Router Pod (Python, position=5)
    │       ↓ forwards to
    │   Receiver Pod
    │
    ├─→ Test Payload (ConfigMap)
    │       ↓ used by
    │   Sender Pod
    │
    └─→ Metrics Sample (CSV)
            ↓ collected from
            ├─ Sender Pod
            ├─ 6× Router Pods
            └─ Receiver Pod
                    ↓ aggregated into
                Benchmark Result (JSON)
```

---

## Data Flow

1. **Initialization**: Script generates Test Payload, creates ConfigMap, calculates checksum
2. **Deployment**: Script creates pods sequentially, captures IPs, configures output addresses
3. **Execution**: Sender transmits, routers forward, receiver collects for 30 minutes
4. **Monitoring**: Background processes collect Metrics Samples (CSV) every 1 second
5. **Completion**: Pods terminate, script collects Pod Metrics Logs (JSON)
6. **Validation**: Script compares receiver checksum against expected, calculates packet loss
7. **Aggregation**: Script parses logs + CSVs, generates Benchmark Result (JSON)
8. **Cleanup**: Script deletes pods, preserves artifacts for analysis

---

## Storage Locations

| Entity | Format | Location | Lifetime |
|--------|--------|----------|----------|
| Chain Configuration | Bash variables | In-memory | Test duration |
| Router Pod Specification | Kubernetes YAML | Temporary files in TEST_DIR | Test duration |
| Metrics Sample | CSV | `artifacts/aks-chain-load-test/*_stats.csv` | Permanent |
| Pod Metrics Log | JSON | `artifacts/aks-chain-load-test/*.log` | Permanent |
| Benchmark Result | JSON | `artifacts/aks-chain-load-test/chain_summary.json` | Permanent |
| Test Payload | Text | `artifacts/aks-chain-load-test/chain_payload.txt` | Permanent |

All artifacts preserved for post-test analysis and historical comparison.
