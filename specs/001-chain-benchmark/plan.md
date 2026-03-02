# Implementation Plan: Multi-Language UDP Routing Chain Benchmark

**Branch**: `001-chain-benchmark` | **Date**: 2025-11-20 | **Spec**: [spec.md](./spec.md)
**Input**: Feature specification from `/specs/001-chain-benchmark/spec.md`

**Note**: This template is filled in by the `/speckit.plan` command. See `.specify/templates/commands/plan.md` for the execution workflow.

## Summary

Create a comprehensive benchmarking system for testing UDP routing performance across 6 language implementations (C, Go, Rust, Java, DotNet, Python) running in AKS. The system deploys an 8-pod chain (1 sender → 6 routers → 1 receiver) that runs for 30 minutes, collecting CPU, memory, and throughput metrics. A Grafana dashboard provides real-time visualization of comparative performance, while JSON export enables offline analysis. This enables objective comparison of language-specific routing efficiency under sustained load.

## Technical Context

**Language/Version**: Bash 5.x (orchestration script), existing udptool implementations (C17, Go 1.22, Rust 1.76, Java 21, .NET 8, Python 3.12)  
**Primary Dependencies**: kubectl (AKS orchestration), jq (JSON processing), awk (metrics calculation), Grafana (visualization), Prometheus/metrics-server (metrics collection)  
**Storage**: Kubernetes ConfigMap (test payload), emptyDir volumes (pod workspace), local filesystem (CSV metrics, JSON results)  
**Testing**: Manual execution validation, data integrity verification (byte comparison), metrics validation (JSON schema)  
**Target Platform**: Azure Kubernetes Service (AKS) on Linux, compatible with existing udptool-benchmark namespace
**Project Type**: Infrastructure/benchmarking (Bash orchestration scripts + Kubernetes manifests + Grafana dashboards)  
**Performance Goals**: Complete 30-minute sustained load test with <1% packet loss across 6-router chain, collect 1800+ metric samples per pod (1-second interval), export results within 60 seconds of completion  
**Constraints**: Must reuse existing udptool CLI contract (--route, --send, --recv flags), fit within AKS cluster resource limits (8 concurrent pods), maintain <5 second metrics lag for real-time monitoring  
**Scale/Scope**: Single 8-pod deployment per test run, 6 routers × 30 minutes = 180 router-minutes of sustained forwarding, ~10,800 metric samples total (8 pods × 1800 samples × 2 metrics)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- ✅ **CLI contract**: All udptool implementations already expose identical flags (`--send`, `--recv`, `--route`, `--address`, `--input-address`, `--output-address`, `--counter`, `--durationms`, `--bitrate`, `--file`). Chain benchmark script uses same CLI contract without modification. Exit codes preserved (0=success, 1=error). (Principle "CLI Parity Across Implementations")

- ✅ **Container readiness**: Test script executes within VS Code Dev Container using kubectl to orchestrate AKS pods. Each udptool implementation runs in Docker containers (existing ACR images). Kubernetes manifests use identical Pod spec patterns with readiness probes already validated in existing test scripts. (Principle "Container-Fidelity Execution")

- ✅ **Metrics plan**: 
  - Pod-level metrics: kubectl top pod (CPU%, memory MB) scraped at 1-second intervals, stored in CSV format
  - Application metrics: Each udptool pod emits JSON logs with `bytes_forwarded`, `packets_forwarded`, `elapsed_ms` fields (existing schema)
  - Grafana data source: Prometheus metrics-server (already available in AKS) provides pod resource metrics
  - Schema alignment: CSV columns (timestamp, mem_mb, cpu_percent, role) and JSON fields match existing test patterns
  (Principle "Metrics-Driven Observability")

- ✅ **Benchmark procedure**:
  - Workload: 1539-byte payload transmitted repeatedly at 1 Mbps for 30 minutes (1,800,000 ms)
  - Dataset: ConfigMap-injected test file (same pattern as test-aks-send-route-recv-load.sh)
  - Tooling: Bash orchestration script, kubectl for deployment, jq for log parsing, awk for metric aggregation
  - Acceptance thresholds: >95% byte delivery, <1% packet loss, <5 second metrics lag, all pods complete within grace period
  - Reproducibility: Script stored in `scripts/test/test-aks-chain-load.sh`, dashboard in `grafana/dashboards/chain-benchmark.json`
  (Principle "Deterministic Performance Benchmarks")

- ✅ **Resource discipline**:
  - Memory budget: Per existing tests, C/Rust ~1MB, Go ~10MB, Java/DotNet ~50MB, Python ~16MB. Chain total <150MB concurrent.
  - CPU budget: Per existing tests, <10% CPU per router under 1Mbps load. Chain total <60% CPU concurrent.
  - Network: 1 Mbps × 6 hops = 6 Mbps aggregate within AKS, well under cluster limits
  - Validation: Script monitors kubectl top pod metrics, fails test if any pod exceeds 2× expected memory or CPU
  - Graceful shutdown: Script includes cleanup trap (EXIT INT TERM), force-deletes pods on timeout, preserves partial metrics
  (Principle "Lean Resource Discipline")

**GATE STATUS**: ✅ PASS - All five constitutional principles satisfied. Proceed to Phase 0.

## Project Structure

### Documentation (this feature)

```text
specs/001-chain-benchmark/
├── plan.md              # This file (/speckit.plan command output)
├── research.md          # Phase 0 output (/speckit.plan command)
├── data-model.md        # Phase 1 output (/speckit.plan command)
├── quickstart.md        # Phase 1 output (/speckit.plan command)
├── contracts/           # Phase 1 output (/speckit.plan command)
│   └── chain-result-schema.json   # JSON schema for benchmark results
└── tasks.md             # Phase 2 output (/speckit.tasks command - NOT created by /speckit.plan)
```

### Source Code (repository root)

```text
scripts/test/
└── test-aks-chain-load.sh          # Main orchestration script (8-pod chain deployment)

grafana/
├── dashboards/
│   └── chain-benchmark.json        # Router comparison dashboard
└── datasources/
    └── prometheus-aks.yaml         # Prometheus metrics-server config

artifacts/aks-chain-load-test/      # Generated at runtime
├── chain_payload.txt               # Test payload file (1539 bytes)
├── c-router_stats.csv              # C router CPU/memory time-series
├── go-router_stats.csv             # Go router CPU/memory time-series
├── rust-router_stats.csv           # Rust router CPU/memory time-series
├── java-router_stats.csv           # Java router CPU/memory time-series
├── dotnet-router_stats.csv         # DotNet router CPU/memory time-series
├── python-router_stats.csv         # Python router CPU/memory time-series
├── sender_stats.csv                # Sender CPU/memory time-series
├── receiver_stats.csv              # Receiver CPU/memory time-series
├── c-router.log                    # C router JSON output
├── go-router.log                   # Go router JSON output
├── rust-router.log                 # Rust router JSON output
├── java-router.log                 # Java router JSON output
├── dotnet-router.log               # DotNet router JSON output
├── python-router.log               # Python router JSON output
├── sender.log                      # Sender JSON output
├── receiver.log                    # Receiver JSON output
└── chain_summary.json              # Aggregated results (per-router + totals)
```

**Structure Decision**: Single-project infrastructure pattern. The chain benchmark is orchestrated entirely via Bash script (scripts/test/) leveraging existing udptool container images. Grafana dashboards stored in grafana/ follow existing observability patterns. Runtime artifacts isolated to artifacts/aks-chain-load-test/ for easy cleanup and analysis.

## Complexity Tracking

No constitutional violations detected. All principles satisfied:
- Reuses existing udptool CLI contract (no new flags or modifications required)
- Single Bash orchestration script + Grafana dashboard (minimal new code)
- Metrics schema aligns with existing test patterns (CSV + JSON)
- Resource budgets validated against existing single-router test results

---

## Phase 0: Research Complete ✅

All technical unknowns resolved in [research.md](./research.md):

1. **Sequential Pod Deployment Strategy**: Deploy pods in reverse chain order (receiver first, sender last), capturing IPs at each step
2. **Grafana Dashboard Data Source**: Use Prometheus metrics-server (built-in to AKS) with pod label selectors
3. **Port Allocation**: Sequential ports 20100-20106 for deterministic debugging
4. **Data Integrity Validation**: SHA256 checksum comparison (cryptographic-strength verification)
5. **Router Duration Calculation**: Staggered durations (+5s for routers, +10s for receiver) to handle packet propagation
6. **Metrics Collection Interval**: 1-second sampling for 30-minute test (optimal balance of detail vs. overhead)

## Phase 1: Design & Contracts Complete ✅

### Data Model

Defined in [data-model.md](./data-model.md):

- **Chain Configuration**: Bash variables defining test parameters (durations, bitrate, router sequence, ports)
- **Router Pod Specification**: Per-router connectivity (input_port, output_address, position in chain)
- **Metrics Sample (CSV)**: Time-series resource usage (timestamp, mem_mb, cpu_percent, role)
- **Pod Metrics Log (JSON)**: Application-level performance (bytes_forwarded, packets_forwarded, elapsed_ms)
- **Benchmark Result (JSON)**: Aggregated summary with per-router and chain-wide statistics
- **Test Payload**: 1539-byte text file with SHA256 checksum for integrity validation

### Contracts

JSON Schema defined in [contracts/chain-result-schema.json](./contracts/chain-result-schema.json):

- Validates benchmark result structure (test metadata, data integrity, sender/routers/receiver metrics, summary)
- Enforces required fields and data types
- Defines resource_stats object for min/max/avg aggregations
- Ensures routers array has exactly 6 elements in correct order

### Quickstart Guide

Comprehensive usage documentation in [quickstart.md](./quickstart.md):

- Default execution: `./scripts/test/test-aks-chain-load.sh`
- Custom configuration examples (duration, bitrate)
- Grafana dashboard setup and access
- Result analysis with jq queries
- Troubleshooting common issues
- File location reference

### Agent Context Updated ✅

GitHub Copilot context file updated with:
- Bash 5.x, kubectl, jq, awk, Grafana, Prometheus technologies
- Infrastructure/benchmarking project type
- Kubernetes ConfigMap, emptyDir volumes, CSV/JSON storage patterns

## Next Steps

**Ready for Phase 2**: Run `/speckit.tasks` to generate implementation task breakdown

The implementation plan is complete and validated against all constitutional principles. All design artifacts are in place for task generation.

---

## Implementation Preview

### Primary Artifacts to Create

1. **scripts/test/test-aks-chain-load.sh** (~1000 lines)
   - Sequential pod deployment with IP resolution
   - Background metrics monitoring (8 concurrent processes)
   - Log collection and parsing (jq for JSON extraction)
   - SHA256 checksum validation
   - JSON result aggregation with awk/jq
   - Cleanup trap handlers

2. **grafana/dashboards/chain-benchmark.json** (~500 lines)
   - 6-panel layout (CPU, Memory, Ingress, Egress, Packet Rate, Topology)
   - Prometheus queries with pod label selectors
   - 5-second auto-refresh
   - Comparative time-series visualization

3. **grafana/datasources/prometheus-aks.yaml** (~20 lines)
   - Prometheus metrics-server connection config
   - AKS cluster endpoint

### Estimated Effort

- Script development: 4-6 hours (adapt existing test-aks-send-route-recv-load.sh pattern)
- Grafana dashboard: 2-3 hours (panel configuration and query tuning)
- Testing and validation: 2-3 hours (30-min test runs × 3 iterations)
- **Total**: 8-12 hours

### Dependencies

- Existing udptool images in ACR (already deployed)
- AKS cluster with metrics-server (standard installation)
- Grafana instance in cluster (optional, for real-time monitoring)
- kubectl access to udptool-benchmark namespace
