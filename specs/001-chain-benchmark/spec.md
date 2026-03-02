# Feature Specification: Multi-Language UDP Routing Chain Benchmark

**Feature Branch**: `001-chain-benchmark`  
**Created**: 2025-11-20  
**Status**: Draft  
**Input**: User description: "Benchmark the performance of the route feature in c, go, rust, java, dotnet and python in AKS using a multi-language routing chain"

## Constitution Alignment Checklist

- ✓ Capture the shared CLI contract (flags, configuration sources, exit codes) that every language implementation MUST honor.
- ✓ Define how the feature operates inside the Dev Container, Docker, and Kubernetes using the same orchestration commands.
- ✓ Specify the metrics to emit and consume, including schema, collection endpoints, and storage for benchmark evidence.
- ✓ State the benchmark workload, tooling, datasets, and acceptance thresholds that prove performance goals.
- ✓ Record resource budgets (memory, CPU, network) and the validation approach used to enforce them.

## User Scenarios & Testing

### User Story 1 - Execute Multi-Language Chain Benchmark (Priority: P1)

As a performance engineer, I want to execute a 30-minute benchmark test that routes UDP packets through a chain of 6 different language implementations (C→Go→Rust→Java→DotNet→Python) so that I can measure and compare the routing performance characteristics of each language under sustained load.

**Why this priority**: This is the core functionality that enables comparative performance analysis across all language implementations. Without this capability, the entire benchmarking effort cannot proceed.

**Independent Test**: Can be fully tested by executing the benchmark script, observing that all 8 pods (1 sender, 6 routers, 1 receiver) are deployed successfully, run for 30 minutes, and complete with the receiver confirming data integrity. Delivers immediate value by producing performance comparison data.

**Acceptance Scenarios**:

1. **Given** AKS cluster is accessible and namespace exists, **When** benchmark script is executed, **Then** all 8 pods deploy successfully and enter Running state within 60 seconds
2. **Given** all pods are running, **When** 30-minute test duration elapses, **Then** sender transmits data continuously, each router forwards packets to the next in chain, and receiver collects all data
3. **Given** test completes, **When** receiver validates received data, **Then** data integrity check passes (received file matches transmitted file within acceptable packet loss threshold)
4. **Given** test completes, **When** logs are collected, **Then** each pod emits JSON-formatted metrics including bytes_forwarded, packets_forwarded, elapsed_ms
5. **Given** test completes, **When** script aggregates results, **Then** summary JSON file contains per-language throughput, latency, and resource utilization metrics

---

### User Story 2 - Monitor Real-Time Chain Performance (Priority: P2)

As a performance engineer, I want to view real-time performance metrics for each router in the chain via Grafana dashboard so that I can identify bottlenecks, resource saturation, and comparative efficiency during the benchmark execution.

**Why this priority**: Real-time monitoring enables immediate identification of issues during test execution and provides visual comparison of language implementations. This is secondary to having a working benchmark but critical for analysis.

**Independent Test**: Can be tested independently by deploying the Grafana dashboard to AKS, configuring data sources, and verifying that metrics for each pod are displayed with 1-second refresh rate. Delivers value even without running full 30-minute benchmark by showing current pod states.

**Acceptance Scenarios**:

1. **Given** Grafana is deployed in AKS, **When** dashboard is accessed, **Then** panel layout shows 6 router sections (C, Go, Rust, Java, DotNet, Python) with CPU, memory, network ingress/egress metrics
2. **Given** benchmark is running, **When** dashboard auto-refreshes, **Then** metrics update within 1-5 seconds showing current values
3. **Given** metrics are displayed, **When** comparing routers side-by-side, **Then** each router shows identical time range for accurate comparison
4. **Given** test completes, **When** viewing historical data, **Then** dashboard allows scrubbing through 30-minute timeline to analyze specific events

---

### User Story 3 - Export Benchmark Results for Analysis (Priority: P3)

As a performance engineer, I want benchmark results exported to structured JSON format with timestamps, per-router metrics, and aggregate statistics so that I can perform offline analysis, generate reports, and track performance trends over time.

**Why this priority**: While important for long-term analysis and reporting, this is tertiary to actually running the benchmark and visualizing results. Can be implemented after core functionality works.

**Independent Test**: Can be tested by running benchmark, allowing it to complete, and verifying JSON output file contains all required fields with valid data. Delivers value by enabling automated reporting and trend analysis.

**Acceptance Scenarios**:

1. **Given** benchmark completes, **When** results are written, **Then** JSON file contains test metadata (start_time, duration_ms, chain_order)
2. **Given** JSON file exists, **When** parsing router metrics, **Then** each router entry includes bytes_in, bytes_out, packets_forwarded, avg_cpu_percent, avg_mem_mb, max_mem_mb
3. **Given** JSON file exists, **When** validating structure, **Then** file is valid JSON and includes summary section with total_throughput_bps, end_to_end_latency_ms, data_integrity_status

---

### Edge Cases

- What happens when one router pod in the chain crashes mid-test? (Test should detect failure, log error, and mark test as incomplete)
- How does system handle network partition between two routers in chain? (Should timeout after grace period, report communication failure)
- What if receiver runs out of disk space during 30-minute test? (Should detect write failure, terminate test gracefully, preserve partial results)
- How does system behave if AKS cluster has insufficient resources to schedule all 8 pods? (Pre-flight check should validate resource availability, fail fast with clear error)
- What happens if test is manually interrupted before 30 minutes? (Should cleanup all pods, save partial metrics, mark test as interrupted)

## Requirements

### Functional Requirements

- **FR-001**: System MUST deploy 8 pods in sequence: 1 C sender → 1 C router → 1 Go router → 1 Rust router → 1 Java router → 1 DotNet router → 1 Python router → 1 C receiver
- **FR-002**: System MUST configure each router pod with input address (previous pod IP:port) and output address (next pod IP:port) to form unbroken chain
- **FR-003**: System MUST run benchmark for exactly 30 minutes (1,800,000 milliseconds) with sender transmitting continuously and receiver collecting until sender completes
- **FR-004**: Sender MUST transmit test payload file repeatedly using `--counter 0 --durationms 1800000` with configurable bitrate (default 1 Mbps)
- **FR-005**: Each router MUST forward all received packets to next router in chain with minimal buffering delay
- **FR-006**: Receiver MUST validate data integrity by comparing received bytes against expected payload checksum or file comparison
- **FR-007**: System MUST collect resource metrics (CPU percentage, memory MB) from each pod at 1-second intervals throughout test duration
- **FR-008**: System MUST collect throughput metrics (bytes_forwarded, packets_forwarded) from each router pod's final JSON output
- **FR-009**: System MUST create Grafana dashboard with 6 router comparison panels showing CPU, memory, network ingress, network egress time-series
- **FR-010**: Dashboard MUST auto-refresh metrics every 1-5 seconds during active benchmark
- **FR-011**: System MUST export benchmark results to JSON file containing per-router metrics and aggregate summary statistics
- **FR-012**: System MUST cleanup all test pods upon completion or failure to prevent resource leaks
- **FR-013**: System MUST use ConfigMap to inject test payload file into sender pod (consistent with existing test patterns)
- **FR-014**: Each pod MUST emit structured JSON log with standard fields: language, mode, bytes_forwarded, packets_forwarded, elapsed_ms
- **FR-015**: System MUST verify all pods reach Ready state before starting test to prevent incomplete chain

### Key Entities

- **Chain Configuration**: Defines router sequence (languages, ports, durations), payload file path, bitrate, total test duration
- **Router Pod**: Kubernetes pod running udptool in route mode with input-address and output-address configured to form chain link
- **Test Payload**: Data file transmitted repeatedly by sender, size configurable (default 1539 bytes from existing tests)
- **Metrics Sample**: Time-series data point containing timestamp, pod_name, role, cpu_percent, mem_mb collected at 1-second intervals
- **Benchmark Result**: Aggregated output containing per-router performance (throughput, resource usage), end-to-end metrics (total latency, data integrity), test metadata (start time, duration)
- **Grafana Dashboard**: Visualization configuration with panels for each router showing comparative performance metrics over time

## Success Criteria

### Measurable Outcomes

- **SC-001**: Engineer can execute single script command that deploys all 8 pods and completes 30-minute benchmark without manual intervention
- **SC-002**: Benchmark completes with all 6 routers successfully forwarding packets end-to-end (receiver reports >95% of expected bytes received)
- **SC-003**: Grafana dashboard displays real-time metrics with <5 second lag between metric generation and visualization
- **SC-004**: Engineers can identify performance differences between language implementations by comparing CPU usage (±20% variation), memory footprint (±50 MB variation), and throughput (±10% variation) across routers
- **SC-005**: Data integrity validation confirms <1% packet loss across entire 6-router chain during 30-minute sustained load
- **SC-006**: Benchmark results export to JSON file containing all required metrics within 60 seconds of test completion
- **SC-007**: Dashboard allows visual identification of bottleneck router by showing which router has highest CPU/memory usage or lowest throughput
- **SC-008**: System handles router pod failure gracefully by detecting timeout, logging failure, and terminating test with diagnostic information
