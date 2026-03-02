# Quickstart: Multi-Language UDP Routing Chain Benchmark

**Feature**: 001-chain-benchmark  
**Purpose**: Execute and analyze 30-minute multi-language UDP routing chain benchmark in AKS

## Prerequisites

- AKS cluster accessible via kubectl
- Namespace `udptool-benchmark` exists
- ACR images for all 6 languages deployed (udptool-c, udptool-go, udptool-rust, udptool-java, udptool-dotnet, udptool-python)
- Sufficient cluster resources (8 pods × avg 20MB memory = ~160MB total)
- `artifacts/aks-config.env` configured with ACR_LOGIN_SERVER and NAMESPACE

## Quick Start (Default 30-Minute Test)

```bash
# From repository root in VS Code Dev Container
./scripts/test/test-aks-chain-load.sh
```

This will:
1. Deploy 8-pod chain: sender → C → Go → Rust → Java → DotNet → Python → receiver
2. Run for 30 minutes at 1 Mbps bitrate
3. Collect CPU/memory metrics every 1 second
4. Validate data integrity via SHA256 checksum
5. Export results to `artifacts/aks-chain-load-test/chain_summary.json`

## Expected Output

```
[INFO] AKS UDP Chain Benchmark Suite
[INFO] =======================================
[INFO] Chain sequence: C -> Go -> Rust -> Java -> DotNet -> Python
[INFO] Target bitrate: 1000000 bps
[INFO] Chain duration: 1800 seconds (30 minutes)

[INFO] Creating test payload...
[INFO] Test file: artifacts/aks-chain-load-test/chain_payload.txt (1539 bytes)
[INFO] Expected checksum: a1b2c3d4e5f6...

[INFO] Deploying receiver pod...
[INFO] Receiver IP: 10.244.1.20

[INFO] Deploying Python router (position 5)...
[INFO] Python router IP: 10.244.1.19

[INFO] Deploying DotNet router (position 4)...
[INFO] DotNet router IP: 10.244.1.18

[INFO] Deploying Java router (position 3)...
[INFO] Java router IP: 10.244.1.17

[INFO] Deploying Rust router (position 2)...
[INFO] Rust router IP: 10.244.1.16

[INFO] Deploying Go router (position 1)...
[INFO] Go router IP: 10.244.1.15

[INFO] Deploying C router (position 0)...
[INFO] C router IP: 10.244.1.14

[INFO] Deploying sender pod...
[INFO] Sender IP: 10.244.1.13

[INFO] Running chain benchmark for 1800 seconds...
[INFO] Monitoring metrics (1-second interval)...

[... 30 minutes of execution ...]

[INFO] All pods completed successfully
[INFO] Collecting logs and metrics...

[INFO] Data Integrity Check
[INFO] Expected checksum: a1b2c3d4e5f6...
[INFO] Actual checksum:   a1b2c3d4e5f6...
[INFO] ✓ Data integrity validated: checksums match
[INFO] Packet loss: 0.08%

[PERF] Chain Performance Summary
[PERF] ──────────────────────────────────
[PERF] Sender:        0.62 MB avg,  1.65% CPU,  977777.78 bps
[PERF] C Router:      0.58 MB avg,  1.52% CPU,  142800 packets
[PERF] Go Router:     2.15 MB avg,  3.15% CPU,  142750 packets
[PERF] Rust Router:   0.61 MB avg,  1.48% CPU,  142700 packets
[PERF] Java Router:  14.20 MB avg,  7.80% CPU,  142650 packets
[PERF] DotNet Router: 8.45 MB avg,  2.90% CPU,  142620 packets
[PERF] Python Router: 7.12 MB avg,  4.50% CPU,  142600 packets
[PERF] Receiver:      2.10 MB avg,  0.95% CPU,  975555.56 bps
[PERF] ──────────────────────────────────
[PERF] Chain Efficiency: 99.72%
[PERF] End-to-End Latency: 10.155 seconds
[PERF] Total Throughput: 975555.56 bps

[INFO] Results exported to: artifacts/aks-chain-load-test/chain_summary.json
[INFO] ✓ Benchmark completed successfully
```

## Custom Configuration

### Change Test Duration

```bash
# 10-minute test
CHAIN_DURATION_MS=600000 ./scripts/test/test-aks-chain-load.sh

# 60-minute test
CHAIN_DURATION_MS=3600000 ./scripts/test/test-aks-chain-load.sh
```

### Change Bitrate

```bash
# 500 Kbps
BITRATE_BPS=500000 ./scripts/test/test-aks-chain-load.sh

# 5 Mbps
BITRATE_BPS=5000000 ./scripts/test/test-aks-chain-load.sh
```

### Combine Options

```bash
# 5-minute test at 2 Mbps
CHAIN_DURATION_MS=300000 BITRATE_BPS=2000000 ./scripts/test/test-aks-chain-load.sh
```

## View Real-Time Metrics in Grafana

See detailed setup instructions in [`grafana/README.md`](../../grafana/README.md).

### Quick Setup

```bash
# Install Grafana via Helm
helm repo add grafana https://grafana.github.io/helm-charts
helm install grafana grafana/grafana --namespace monitoring --create-namespace

# Port-forward for local access
kubectl port-forward -n monitoring svc/grafana 3000:80

# Import dashboard
# 1. Open http://localhost:3000 (admin/admin)
# 2. Add Prometheus datasource: http://prometheus-server.monitoring.svc.cluster.local:80
# 3. Import grafana/dashboards/chain-benchmark.json
```

### Dashboard Panels (7 total)

1. **Chain Router Memory Usage** (time series)
   - Memory consumption (MB) for all 8 pods over time
   - Shows min/max/avg in legend table
   - Thresholds: Yellow at 50MB, Red at 100MB

2. **Chain Router CPU Usage** (time series)
   - CPU utilization (%) for all pods
   - Rate calculated over 1-minute window
   - Thresholds: Yellow at 50%, Red at 80%

3. **Packet Loss %** (gauge)
   - Formula: `(1 - receiver_bytes / sender_bytes) * 100`
   - Target: <1% (green), Warning: 1-5% (yellow), Critical: >5% (red)

4. **Chain Efficiency %** (gauge)
   - Percentage of bytes successfully delivered end-to-end
   - Target: >95% (green), Warning: 90-95% (yellow), Critical: <90% (red)

5. **Receiver Throughput** (gauge)
   - Current bitrate at receiver in bps
   - Target: ~1 Mbps (1,000,000 bps)

6. **Active Pods** (stat)
   - Count of running chain benchmark pods
   - Should show 8 during active test

7. **Network Throughput (RX/TX)** (time series)
   - Network bytes/sec for all pods
   - TX shown as negative (mirrored) for visual clarity
   - Helps identify bottlenecks in specific routers

### During Active Benchmark

Dashboard auto-refreshes every 5 seconds. Monitor for:
- Memory spikes (should stay <20 MB per router, except Java/DotNet)
- CPU usage (expect <10% for most routers)
- Packet loss (target: <1%)
- Chain efficiency (target: >95%)
- Network throughput consistency across routers

## Analyze Results

### View Summary JSON

```bash
cat artifacts/aks-chain-load-test/chain_summary.json | jq .
```

### Extract Key Metrics

```bash
# Chain efficiency
jq '.summary.chain_efficiency_percent' artifacts/aks-chain-load-test/chain_summary.json

# Router memory comparison
jq '.routers[] | {language, avg_memory: .memory_mb.avg}' artifacts/aks-chain-load-test/chain_summary.json

# Router CPU comparison
jq '.routers[] | {language, avg_cpu: .cpu_percent.avg}' artifacts/aks-chain-load-test/chain_summary.json

# Packet loss per hop
jq '.routers[] | {language, packets_forwarded}' artifacts/aks-chain-load-test/chain_summary.json
```

### View Raw Metrics CSV

```bash
# C router CPU over time
head -20 artifacts/aks-chain-load-test/c-router_stats.csv

# Python router memory peak
awk -F, 'NR>1 {print $2}' artifacts/aks-chain-load-test/python-router_stats.csv | sort -n | tail -1
```

## Troubleshooting

### Pods Not Starting

```bash
# Check pod status
kubectl get pods -n udptool-benchmark -l test-run=chain-load

# View pod events
kubectl describe pod -n udptool-benchmark <pod-name>

# Check image pull status
kubectl get pods -n udptool-benchmark -o jsonpath='{.items[*].status.containerStatuses[*].state}'
```

### Router Pod Crashes Mid-Test

```bash
# View logs before crash
kubectl logs -n udptool-benchmark <router-pod-name> --previous

# Check resource limits
kubectl top pod -n udptool-benchmark
```

### Data Integrity Failure

```bash
# Compare checksums manually
EXPECTED=$(sha256sum artifacts/aks-chain-load-test/chain_payload.txt | awk '{print $1}')
kubectl exec -n udptool-benchmark <receiver-pod> -- sha256sum /workspace/output.dat

# Check packet counts
jq '.routers[].packets_forwarded' artifacts/aks-chain-load-test/chain_summary.json
```

### Cleanup Stuck Pods

```bash
# Force delete all chain test pods
kubectl delete pods -n udptool-benchmark -l test-run=chain-load --force --grace-period=0
```

## File Locations

After test completion, artifacts are in `artifacts/aks-chain-load-test/`:

| File | Description |
|------|-------------|
| `chain_summary.json` | Aggregated results (primary output) |
| `chain_payload.txt` | Test payload file (1539 bytes) |
| `sender_stats.csv` | Sender CPU/memory time-series |
| `c-router_stats.csv` | C router CPU/memory time-series |
| `go-router_stats.csv` | Go router CPU/memory time-series |
| `rust-router_stats.csv` | Rust router CPU/memory time-series |
| `java-router_stats.csv` | Java router CPU/memory time-series |
| `dotnet-router_stats.csv` | DotNet router CPU/memory time-series |
| `python-router_stats.csv` | Python router CPU/memory time-series |
| `receiver_stats.csv` | Receiver CPU/memory time-series |
| `sender.log` | Sender JSON output |
| `c-router.log` | C router JSON output |
| `go-router.log` | Go router JSON output |
| `rust-router.log` | Rust router JSON output |
| `java-router.log` | Java router JSON output |
| `dotnet-router.log` | DotNet router JSON output |
| `python-router.log` | Python router JSON output |
| `receiver.log` | Receiver JSON output |

## Next Steps

- Compare results across multiple test runs (different bitrates, durations)
- Identify optimization opportunities for high-resource routers
- Correlate Grafana time-series with CSV data for deep dive analysis
- Export summary.json to spreadsheet for reporting
