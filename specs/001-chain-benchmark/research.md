# Research: Multi-Language UDP Routing Chain Benchmark

**Feature**: 001-chain-benchmark  
**Phase**: 0 - Outline & Research  
**Date**: 2025-11-20

## Research Tasks

### 1. Sequential Pod Deployment Strategy (Chain Dependency Management)

**Decision**: Deploy pods sequentially with IP resolution at each step, using same pattern as existing test-aks-send-route-recv-load.sh

**Rationale**:
- Each router needs previous pod's IP address to configure `--input-address`
- Kubernetes pod IPs are assigned after pod reaches Running state
- Sequential deployment ensures IPs are available before next pod creation
- Existing scripts validate this pattern works reliably in AKS

**Alternatives Considered**:
- **Kubernetes Service discovery**: Rejected because adds DNS resolution overhead and complexity; direct IP addresses provide lowest latency for benchmarking
- **Parallel deployment with retries**: Rejected because introduces timing uncertainty and doesn't guarantee pod ordering; sequential deployment is deterministic
- **StatefulSet with headless service**: Rejected because overkill for single-run benchmark; adds Kubernetes resource overhead without benefit

**Implementation Approach**:
```bash
# Pattern from existing scripts:
1. Deploy receiver pod, wait for Ready, capture IP
2. Deploy python-router, configure output=receiver_ip, wait Ready, capture IP  
3. Deploy dotnet-router, configure output=python_ip, wait Ready, capture IP
4. Deploy java-router, configure output=dotnet_ip, wait Ready, capture IP
5. Deploy rust-router, configure output=java_ip, wait Ready, capture IP
6. Deploy go-router, configure output=rust_ip, wait Ready, capture IP
7. Deploy c-router, configure output=go_ip, wait Ready, capture IP
8. Deploy sender, configure address=c-router_ip, start transmission
```

---

### 2. Grafana Dashboard Data Source Configuration

**Decision**: Use Prometheus metrics-server as data source, querying container_cpu_usage_seconds_total and container_memory_working_set_bytes metrics with pod label selectors

**Rationale**:
- AKS clusters have metrics-server enabled by default (provides kubectl top pod data)
- Prometheus format is standard for Kubernetes monitoring
- Label selectors allow filtering by pod name pattern (udp-chain-*-router)
- Time-series queries support comparison panels with identical time ranges

**Alternatives Considered**:
- **Azure Monitor**: Rejected because requires additional setup and may not be available in all AKS environments; metrics-server is built-in
- **Custom metrics exporter**: Rejected because adds deployment complexity; metrics-server already provides needed data
- **Log-based metrics**: Rejected because CSV files are local to test runner, not accessible to Grafana; real-time pod metrics required

**Grafana Dashboard Structure**:
```json
{
  "panels": [
    {
      "title": "Router CPU Comparison",
      "targets": [
        {"expr": "rate(container_cpu_usage_seconds_total{pod=~'udp-chain-.*-router'}[1m]) * 100"},
      ],
      "legend": {"{{pod}}"} 
    },
    {
      "title": "Router Memory Usage",
      "targets": [
        {"expr": "container_memory_working_set_bytes{pod=~'udp-chain-.*-router'} / 1024 / 1024"}
      ]
    },
    {
      "title": "Network Throughput (per router)",
      "targets": [
        {"expr": "rate(container_network_receive_bytes_total{pod=~'udp-chain-.*-router'}[1m])"},
        {"expr": "rate(container_network_transmit_bytes_total{pod=~'udp-chain-.*-router'}[1m])"}
      ]
    }
  ]
}
```

---

### 3. Port Allocation Strategy for 6-Router Chain

**Decision**: Use sequential port allocation starting at 20100, incrementing by 1 for each router in chain

**Rationale**:
- Avoids conflicts with existing tests (test-aks-send-route-recv uses 20000-20001)
- Simple sequential numbering makes debugging easier (C=20100, Go=20101, Rust=20102, etc.)
- All routers listen on 0.0.0.0:<port> (accepts from any source IP)
- Output address specifies next router's pod IP and port explicitly

**Alternatives Considered**:
- **Single shared port**: Rejected because each router needs dedicated listener; port reuse would require SO_REUSEPORT which adds complexity
- **Random port assignment**: Rejected because makes debugging harder; deterministic ports simplify troubleshooting
- **Service-based routing**: Rejected because adds unnecessary abstraction; direct IP:port routing is clearest for benchmark

**Port Mapping**:
```bash
C_ROUTER_PORT=20100      # C router listens here
GO_ROUTER_PORT=20101     # Go router listens here
RUST_ROUTER_PORT=20102   # Rust router listens here
JAVA_ROUTER_PORT=20103   # Java router listens here
DOTNET_ROUTER_PORT=20104 # DotNet router listens here
PYTHON_ROUTER_PORT=20105 # Python router listens here
RECEIVER_PORT=20106      # Receiver listens here
```

---

### 4. Data Integrity Validation Approach

**Decision**: Calculate SHA256 checksum of test payload file, compare against receiver's final output file checksum after test completion

**Rationale**:
- SHA256 provides cryptographic-strength verification of byte-level integrity
- Single checksum comparison is fast and deterministic
- Works with any payload size without memory overhead
- Detects packet reordering, corruption, or loss across 6-router chain

**Alternatives Considered**:
- **Byte-by-byte comparison**: Rejected because requires loading both files into memory; checksum is more efficient
- **Packet sequence numbers**: Rejected because requires modifying udptool implementations; checksum works with existing code
- **Statistical sampling**: Rejected because doesn't guarantee 100% integrity; full checksum is definitive

**Implementation**:
```bash
# Before test
EXPECTED_CHECKSUM=$(sha256sum "${TEST_PAYLOAD}" | awk '{print $1}')

# After test (receiver pod)
kubectl exec -n "${NAMESPACE}" "${RECEIVER_POD}" -- sha256sum /workspace/output.dat > /tmp/recv_checksum.txt
ACTUAL_CHECKSUM=$(awk '{print $1}' /tmp/recv_checksum.txt)

if [[ "${EXPECTED_CHECKSUM}" == "${ACTUAL_CHECKSUM}" ]]; then
  log_info "Data integrity validated: checksums match"
else
  log_error "Data integrity failed: checksum mismatch"
fi
```

---

### 5. Router Duration Calculation for 30-Minute Chain

**Decision**: Use staggered durations: routers run 5 seconds longer than sender (1,805,000ms), receiver runs 10 seconds longer than routers (1,810,000ms)

**Rationale**:
- Sender runs exactly 30 minutes (1,800,000ms) as specified in requirements
- Routers need buffer to process in-flight packets after sender stops (5s grace)
- Receiver needs buffer to collect final packets from slowest router (additional 5s grace)
- Pattern matches existing test-aks-send-route-recv-load.sh staggered duration approach

**Alternatives Considered**:
- **Identical durations for all pods**: Rejected because doesn't account for packet propagation delay; final packets would be lost
- **Receiver-driven termination**: Rejected because receiver can't know when sender finished; timeout-based termination is simpler
- **Short grace periods (5-10s)**: Initial implementation used 5s buffers, but testing revealed "connection refused" errors when downstream routers shut down before upstream routers finished forwarding. Increased to 60s per hop.

**Duration Constants** (Updated after testing):
```bash
CHAIN_DURATION_MS=1800000           # 30 minutes for sender
ROUTER_DURATION_MS=1860000          # Sender + 60s grace (allows packet drainage)
RECEIVER_DURATION_MS=1920000        # Router + 60s grace (ensures all packets received)
CHAIN_TIMEOUT_SEC=2020              # ~33m 40s (includes 100s buffer for pod startup/shutdown)
```

**Lesson Learned**: In UDP chain routing, each hop needs substantial buffer time (60s minimum) to handle packet bursts and ensure downstream pods remain available while upstream pods drain their queues. The original 5s buffer was insufficient and caused connection refused errors.

---

### 6. Metrics Collection Interval vs. Storage Overhead

**Decision**: Collect metrics at 1-second intervals (1800 samples per pod over 30 minutes), store in CSV format

**Rationale**:
- 1-second granularity provides sufficient detail to identify performance spikes
- 8 pods × 1800 samples × 2 metrics (CPU, memory) = 28,800 data points, ~500KB total (manageable)
- CSV format is human-readable and easily imported to spreadsheet tools
- Matches existing test script patterns (test-aks-send-route-recv-load.sh uses MONITOR_INTERVAL=1)

**Alternatives Considered**:
- **Sub-second intervals (100ms)**: Rejected because generates 10× data (5MB+) with minimal insight gain; 1s resolution sufficient for 30min test
- **Longer intervals (5s)**: Rejected because misses short-duration spikes; 1s interval balances detail and overhead
- **Binary format (Parquet)**: Rejected because adds processing complexity; CSV is adequate for this scale

**Storage Estimate**:
```
Per pod: 1800 samples × 50 bytes/line (timestamp,mem_mb,cpu_percent,role) = 90KB
8 pods × 90KB = 720KB total CSV storage
JSON logs: 8 pods × ~500 bytes = 4KB
Total: ~725KB per test run
```

---

## Summary of Key Decisions

| Aspect | Decision | Primary Driver |
|--------|----------|----------------|
| Pod deployment | Sequential with IP resolution | Deterministic chain ordering |
| Grafana data source | Prometheus metrics-server | Built-in AKS availability |
| Port allocation | Sequential 20100-20106 | Debuggability and conflict avoidance |
| Data integrity | SHA256 checksum comparison | Cryptographic-strength verification |
| Router duration | Staggered (+5s, +10s) | Packet propagation grace periods |
| Metrics interval | 1-second sampling | Balance of detail vs. overhead |

All decisions prioritize **deterministic behavior**, **minimal new dependencies**, and **alignment with existing test patterns**.
