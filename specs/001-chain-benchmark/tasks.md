# Tasks: Multi-Language UDP Routing Chain Benchmark

**Input**: Design documents from `/specs/001-chain-benchmark/`  
**Prerequisites**: plan.md ✅, spec.md ✅, research.md ✅, data-model.md ✅, contracts/ ✅

**Tests**: Tests are NOT explicitly requested in the specification - focus on implementation and manual validation

**Constitution Alignment**: Tasks cover shared CLI contract (existing udptool), container execution (AKS pods), metrics instrumentation (kubectl top + JSON logs), deterministic benchmarking (30-min sustained load), and resource validation (CPU/memory monitoring)

**Organization**: Tasks grouped by user story to enable independent implementation and testing

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1, US2, US3)
- Include exact file paths in descriptions

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Project initialization and directory structure for benchmark artifacts

- [ ] T001 Create grafana/ directory structure at repository root for dashboard and datasource configs
- [ ] T002 Create artifacts/aks-chain-load-test/ directory structure (created at runtime by script, documented here for reference)
- [ ] T003 Validate existing udptool CLI contract supports chain benchmark (--route, --input-address, --output-address, --durationms flags already present)
- [ ] T004 [P] Document port allocation strategy (20100-20106) in specs/001-chain-benchmark/research.md (already complete)
- [ ] T005 [P] Document sequential deployment approach in specs/001-chain-benchmark/research.md (already complete)

**Checkpoint**: Directory structure ready, design decisions documented

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core components that MUST exist before any user story implementation

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [ ] T006 Create helper functions library for kubectl operations (wait_for_pod, get_pod_ip, wait_for_pod_completion) - can be extracted from existing test-aks-send-route-recv-load.sh
- [ ] T007 [P] Create metrics collection functions (get_container_metrics, append_top_sample, monitor_pod_stats) - adapt from existing test scripts
- [ ] T008 [P] Create metrics aggregation functions (calculate_stats for min/max/avg from CSV) - adapt from existing test scripts  
- [ ] T009 Create cleanup and error handling framework (trap handlers, force delete pods) - adapt from existing patterns
- [ ] T010 [P] Create test payload generation function (1539-byte text file with SHA256 checksum calculation)
- [ ] T011 [P] Create log parsing and metric extraction functions (extract_metric using jq, grep JSON from logs)

**Checkpoint**: Foundation ready - all helper functions available for user story implementation

---

## Phase 3: User Story 1 - Execute Multi-Language Chain Benchmark (Priority: P1) 🎯 MVP

**Goal**: Deploy 8-pod chain (sender → 6 routers → receiver), run for 30 minutes, validate data integrity, export JSON results

**Independent Test**: Execute `./scripts/test/test-aks-chain-load.sh` and verify:
1. All 8 pods deploy and reach Ready state
2. Pods run for 30 minutes without crashes
3. Receiver checksum matches sender checksum (data integrity pass)
4. `artifacts/aks-chain-load-test/chain_summary.json` exists with all required fields

### Implementation for User Story 1

- [ ] T012 [US1] Create scripts/test/test-aks-chain-load.sh main script file with header, usage documentation, and variable declarations (CHAIN_DURATION_MS=1800000, ROUTER_DURATION_MS=1805000, RECEIVER_DURATION_MS=1810000, PORT_BASE=20100, BITRATE_BPS=1000000)
- [ ] T013 [US1] Implement configuration loading section in scripts/test/test-aks-chain-load.sh (source artifacts/aks-config.env, validate ACR_LOGIN_SERVER and NAMESPACE variables)
- [ ] T014 [P] [US1] Implement test payload creation in scripts/test/test-aks-chain-load.sh (create_test_file function generating 1539-byte chain_payload.txt with header, 20 lorem ipsum segments, footer)
- [ ] T015 [P] [US1] Implement ConfigMap creation in scripts/test/test-aks-chain-load.sh (kubectl create configmap udptool-chain-test-data from payload file)
- [ ] T016 [US1] Implement receiver pod deployment in scripts/test/test-aks-chain-load.sh (deploy first, port 20106, duration RECEIVER_DURATION_MS, capture IP)
- [ ] T017 [US1] Implement Python router deployment in scripts/test/test-aks-chain-load.sh (position 5, port 20105, output=receiver_ip:20106, capture IP)
- [ ] T018 [US1] Implement DotNet router deployment in scripts/test/test-aks-chain-load.sh (position 4, port 20104, output=python_ip:20105, capture IP)
- [ ] T019 [US1] Implement Java router deployment in scripts/test/test-aks-chain-load.sh (position 3, port 20103, output=dotnet_ip:20104, capture IP)
- [ ] T020 [US1] Implement Rust router deployment in scripts/test/test-aks-chain-load.sh (position 2, port 20102, output=java_ip:20103, capture IP)
- [ ] T021 [US1] Implement Go router deployment in scripts/test/test-aks-chain-load.sh (position 1, port 20101, output=rust_ip:20102, capture IP)
- [ ] T022 [US1] Implement C router deployment in scripts/test/test-aks-chain-load.sh (position 0, port 20100, output=go_ip:20101, capture IP)
- [ ] T023 [US1] Implement sender pod deployment in scripts/test/test-aks-chain-load.sh (deploy last, address=c_router_ip:20100, duration CHAIN_DURATION_MS, bitrate BITRATE_BPS)
- [ ] T024 [P] [US1] Implement metrics monitoring launch in scripts/test/test-aks-chain-load.sh (start 8 background monitor_pod_stats processes writing to *_stats.csv files)
- [ ] T025 [US1] Implement pod completion waiting loop in scripts/test/test-aks-chain-load.sh (wait for sender, all routers, receiver to reach Succeeded status with timeout handling)
- [ ] T026 [US1] Implement metrics monitoring cleanup in scripts/test/test-aks-chain-load.sh (kill background monitor processes, ensure final samples captured)
- [ ] T027 [P] [US1] Implement log collection in scripts/test/test-aks-chain-load.sh (kubectl logs for all 8 pods to *_router.log, sender.log, receiver.log files)
- [ ] T028 [P] [US1] Implement data integrity validation in scripts/test/test-aks-chain-load.sh (SHA256 checksum comparison: expected vs kubectl exec receiver sha256sum, calculate packet_loss_percent)
- [ ] T029 [US1] Implement metrics parsing in scripts/test/test-aks-chain-load.sh (extract bytes_forwarded, packets_forwarded, elapsed_ms from each router log using jq)
- [ ] T030 [US1] Implement CSV metrics aggregation in scripts/test/test-aks-chain-load.sh (call calculate_stats for memory and CPU, compute min/max/avg per pod)
- [ ] T031 [US1] Implement JSON result generation in scripts/test/test-aks-chain-load.sh (create artifacts/aks-chain-load-test/chain_summary.json with test metadata, sender metrics, routers array, receiver metrics, summary section per schema)
- [ ] T032 [US1] Implement performance summary display in scripts/test/test-aks-chain-load.sh (log_perf output showing per-router memory/CPU/packets, chain efficiency, end-to-end latency, total throughput)
- [ ] T033 [P] [US1] Implement cleanup handlers in scripts/test/test-aks-chain-load.sh (trap EXIT INT TERM to kubectl delete pods with test-run=chain-load label, delete ConfigMap)
- [ ] T034 [US1] Add script execution permissions and validate bash syntax (chmod +x scripts/test/test-aks-chain-load.sh, shellcheck if available)

**Checkpoint**: User Story 1 complete - script can execute 30-min benchmark, validate data integrity, export JSON results

---

## Phase 4: User Story 2 - Monitor Real-Time Chain Performance (Priority: P2)

**Goal**: Deploy Grafana dashboard showing real-time CPU, memory, network metrics for all 6 routers with comparative visualization

**Independent Test**: 
1. Deploy dashboard: `kubectl apply -f grafana/dashboards/chain-benchmark.json`
2. Port-forward Grafana: `kubectl port-forward -n monitoring svc/grafana 3000:80`
3. Access http://localhost:3000, navigate to Chain Benchmark dashboard
4. Verify 6 panels display (CPU comparison, Memory comparison, Network ingress, Network egress, Packet rate, Topology)
5. Run benchmark script and verify metrics auto-refresh every 1-5 seconds

### Implementation for User Story 2

- [ ] T035 [P] [US2] Create grafana/datasources/prometheus-aks.yaml datasource configuration (Prometheus type, metrics-server URL, access=proxy, scrape interval)
- [ ] T036 [US2] Create grafana/dashboards/chain-benchmark.json dashboard file with metadata (title: "AKS Chain Benchmark", tags: ["udp", "performance", "chain"], timezone: "browser", refresh: "5s")
- [ ] T037 [P] [US2] Implement CPU comparison panel in grafana/dashboards/chain-benchmark.json (query: `rate(container_cpu_usage_seconds_total{pod=~"udp-chain-.*-router"}[1m]) * 100`, legend: {{pod}}, line graph, time-series)
- [ ] T038 [P] [US2] Implement memory comparison panel in grafana/dashboards/chain-benchmark.json (query: `container_memory_working_set_bytes{pod=~"udp-chain-.*-router"} / 1024 / 1024`, units: MB, line graph)
- [ ] T039 [P] [US2] Implement network ingress panel in grafana/dashboards/chain-benchmark.json (query: `rate(container_network_receive_bytes_total{pod=~"udp-chain-.*-router"}[1m])`, units: bytes/sec, stacked area)
- [ ] T040 [P] [US2] Implement network egress panel in grafana/dashboards/chain-benchmark.json (query: `rate(container_network_transmit_bytes_total{pod=~"udp-chain-.*-router"}[1m])`, units: bytes/sec, stacked area)
- [ ] T041 [P] [US2] Implement packet forwarding rate panel in grafana/dashboards/chain-benchmark.json (query: derived from network bytes, units: packets/sec, bar gauge showing per-router rates)
- [ ] T042 [P] [US2] Implement chain topology diagram panel in grafana/dashboards/chain-benchmark.json (static diagram or node-graph showing sender → C → Go → Rust → Java → DotNet → Python → receiver flow)
- [ ] T043 [US2] Configure dashboard panel layout in grafana/dashboards/chain-benchmark.json (grid layout: 2 rows × 3 columns, responsive sizing, synchronized time ranges across all panels)
- [ ] T044 [US2] Configure dashboard time controls in grafana/dashboards/chain-benchmark.json (default range: last 30 minutes, refresh dropdown: 5s/10s/30s/1m, time picker visible)
- [ ] T045 [P] [US2] Add dashboard variables in grafana/dashboards/chain-benchmark.json (namespace filter, pod filter, optional test-run label filter)
- [ ] T046 [US2] Validate dashboard JSON schema and test import (check valid JSON, import to Grafana instance, verify panels render without errors)

**Checkpoint**: User Story 2 complete - Grafana dashboard displays real-time router performance with comparative views

---

## Phase 5: User Story 3 - Export Benchmark Results for Analysis (Priority: P3)

**Goal**: Ensure JSON export includes all required fields for offline analysis, reporting, and trend tracking

**Independent Test**:
1. Run benchmark: `./scripts/test/test-aks-chain-load.sh`
2. Validate JSON: `cat artifacts/aks-chain-load-test/chain_summary.json | jq . > /dev/null` (valid JSON)
3. Check schema compliance: `jq -e '.test_suite == "aks-chain-benchmark"' artifacts/aks-chain-load-test/chain_summary.json`
4. Extract metrics: `jq '.routers[] | {language, avg_memory: .memory_mb.avg}' artifacts/aks-chain-load-test/chain_summary.json`
5. Verify summary fields: `jq '.summary | keys' artifacts/aks-chain-load-test/chain_summary.json` includes total_throughput_bps, chain_efficiency_percent, end_to_end_latency_ms

### Implementation for User Story 3

- [ ] T047 [P] [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include test_suite field ("aks-chain-benchmark")
- [ ] T048 [P] [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include timestamp field (ISO 8601 format: `date -Iseconds`)
- [ ] T049 [P] [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include router_sequence array (["c", "go", "rust", "java", "dotnet", "python"])
- [ ] T050 [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include data_integrity section (expected_checksum, actual_checksum, status: pass/fail, packet_loss_percent)
- [ ] T051 [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include summary.total_throughput_bps (receiver bitrate)
- [ ] T052 [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include summary.end_to_end_latency_ms (receiver_elapsed - sender_elapsed)
- [ ] T053 [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include summary.total_packets_sent (sender files_sent)
- [ ] T054 [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include summary.total_packets_received (receiver files_received)
- [ ] T055 [US3] Enhance JSON export in scripts/test/test-aks-chain-load.sh to include summary.chain_efficiency_percent ((receiver_bytes / sender_bytes) × 100)
- [ ] T056 [P] [US3] Add JSON schema validation to scripts/test/test-aks-chain-load.sh (optional: validate against specs/001-chain-benchmark/contracts/chain-result-schema.json using jq or jsonschema tool if available)
- [ ] T057 [P] [US3] Update quickstart.md with jq query examples for common analysis tasks (memory comparison, CPU comparison, packet loss per hop, chain efficiency trends)

**Checkpoint**: User Story 3 complete - JSON export comprehensive, schema-compliant, optimized for analysis

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Documentation, validation, and improvements across all user stories

- [ ] T058 [P] Add comprehensive error messages to scripts/test/test-aks-chain-load.sh (if pod fails to deploy, include kubectl describe output; if checksum fails, show both values; if timeout, show which pod stuck)
- [ ] T059 [P] Add progress indicators to scripts/test/test-aks-chain-load.sh (display "Deploying router 1/6...", "Running benchmark... elapsed 5m/30m", "Collecting logs 3/8...")
- [ ] T060 [P] Optimize script performance (parallelize pod deployments where safe, reduce polling intervals for completed pods, batch kubectl operations)
- [ ] T061 Update specs/001-chain-benchmark/quickstart.md with actual script output examples (capture real benchmark run output, add to Expected Output section)
- [ ] T062 [P] Add troubleshooting section to scripts/test/test-aks-chain-load.sh header comments (common errors: namespace missing, ACR auth failed, insufficient cluster resources, metrics-server unavailable)
- [ ] T063 [P] Create README.md in grafana/dashboards/ explaining dashboard installation, panel descriptions, query customization
- [ ] T064 Validate all artifacts against constitution principles (CLI contract: udptool flags unchanged ✓, container execution: identical in all environments ✓, metrics: kubectl top + JSON logs ✓, benchmarking: deterministic 30-min test ✓, resources: monitored and validated ✓)
- [ ] T065 [P] Run full end-to-end validation per specs/001-chain-benchmark/quickstart.md (execute script, verify all checkpoints, validate dashboard, analyze JSON output)
- [ ] T066 Document manual validation procedure in specs/001-chain-benchmark/quickstart.md under "Validation Checklist" section (pod deployment, data integrity, metrics collection, JSON export, Grafana visualization)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies - can start immediately
- **Foundational (Phase 2)**: Depends on Setup completion - BLOCKS all user stories
- **User Story 1 (Phase 3)**: Depends on Foundational phase completion - CORE MVP
- **User Story 2 (Phase 4)**: Depends on Foundational phase completion - Can proceed in parallel with US1 (different files)
- **User Story 3 (Phase 5)**: Depends on User Story 1 completion (enhances US1 JSON export)
- **Polish (Phase 6)**: Depends on all desired user stories being complete

### User Story Dependencies

- **User Story 1 (P1)**: Can start after Foundational (Phase 2) - No dependencies on other stories - **MUST COMPLETE FIRST (MVP)**
- **User Story 2 (P2)**: Can start after Foundational (Phase 2) - Independent of US1 (separate files: grafana/ vs scripts/) - Can run in parallel with US1
- **User Story 3 (P3)**: Requires User Story 1 completion (modifies same script) - Sequential after US1

### Within Each User Story

**User Story 1 (Sequential dependencies)**:
- T012-T015: Setup (can parallelize T014-T015)
- T016-T023: Pod deployments (MUST be sequential, each needs previous pod's IP)
- T024: Start monitoring (depends on all pods deployed)
- T025-T026: Wait and cleanup (depends on monitoring started)
- T027-T034: Results processing (T027-T028 can parallelize, rest sequential)

**User Story 2 (Parallel opportunities)**:
- T035-T036: Setup (sequential)
- T037-T042: All panels can be created in parallel
- T043-T046: Configuration (sequential after panels)

**User Story 3 (Parallel opportunities)**:
- T047-T055: Most fields can be added in parallel (different sections of JSON)
- T056-T057: Validation and docs (can parallelize)

### Parallel Opportunities

**Phase 1 Setup**: T004 ∥ T005  
**Phase 2 Foundational**: T007 ∥ T008 ∥ T010 ∥ T011  
**Phase 3 US1**: T014 ∥ T015, then T027 ∥ T028 ∥ T033  
**Phase 4 US2**: T035, then T037 ∥ T038 ∥ T039 ∥ T040 ∥ T041 ∥ T042 ∥ T045  
**Phase 5 US3**: T047 ∥ T048 ∥ T049, T051-T055 (all parallel), T056 ∥ T057  
**Phase 6 Polish**: T058 ∥ T059 ∥ T060 ∥ T061 ∥ T062 ∥ T063 ∥ T065

**User Story 1 and User Story 2 can run in parallel** (different developers, different files: scripts/test/ vs grafana/)

---

## Parallel Example: User Story 1

```bash
# Cannot parallelize pod deployments (each needs previous pod's IP)
# But can parallelize these groups:

# Group 1: Setup tasks
Task: "Create test payload" (T014)
Task: "Create ConfigMap" (T015)

# Group 2: After test completes
Task: "Collect all pod logs" (T027)
Task: "Validate data integrity" (T028)  
Task: "Setup cleanup handlers" (T033)
```

---

## Parallel Example: User Story 2

```bash
# All Grafana panels can be created in parallel:
Task: "CPU comparison panel" (T037)
Task: "Memory comparison panel" (T038)
Task: "Network ingress panel" (T039)
Task: "Network egress panel" (T040)
Task: "Packet rate panel" (T041)
Task: "Topology diagram panel" (T042)
Task: "Dashboard variables" (T045)
```

---

## Implementation Strategy

### MVP First (User Story 1 Only) 🎯

1. Complete Phase 1: Setup (5 tasks, ~1 hour)
2. Complete Phase 2: Foundational (6 tasks, ~3 hours - helper functions)
3. Complete Phase 3: User Story 1 (23 tasks, ~12 hours - core benchmark script)
4. **STOP and VALIDATE**: 
   - Run `./scripts/test/test-aks-chain-load.sh`
   - Verify all 8 pods deploy and complete
   - Confirm data integrity pass
   - Check `chain_summary.json` exists
5. **MVP READY** - Can demo comparative language performance results

**MVP Effort**: ~16 hours (Phases 1-3)

### Incremental Delivery

1. **Foundation** (Phases 1-2): Directory structure + helper functions → ~4 hours
2. **MVP** (Phase 3): Benchmark execution + JSON export → +12 hours (total 16h)
3. **Monitoring** (Phase 4): Grafana dashboard → +4 hours (total 20h)
4. **Analysis** (Phase 5): Enhanced JSON export → +2 hours (total 22h)
5. **Polish** (Phase 6): Documentation + validation → +3 hours (total 25h)

Each phase adds value without breaking previous functionality.

### Parallel Team Strategy

With 2 developers:

1. **Both**: Complete Setup + Foundational together (~4 hours)
2. **Split**:
   - Developer A: User Story 1 (benchmark script) → ~12 hours
   - Developer B: User Story 2 (Grafana dashboard) → ~4 hours
3. **Merge**: Developer A's script working, Developer B's dashboard ready
4. **Developer B**: User Story 3 (enhance A's JSON export) → ~2 hours
5. **Both**: Polish & validation together → ~3 hours

**Total elapsed time with 2 devs**: ~17 hours (vs 25 hours solo)

---

## Task Summary

**Total Tasks**: 66
- Phase 1 (Setup): 5 tasks
- Phase 2 (Foundational): 6 tasks  
- Phase 3 (User Story 1 - MVP): 23 tasks ⭐
- Phase 4 (User Story 2): 12 tasks
- Phase 5 (User Story 3): 11 tasks
- Phase 6 (Polish): 9 tasks

**Parallel Opportunities**: 28 tasks marked [P] can run in parallel

**Independent Tests**:
- User Story 1: Run script, verify pods deploy/complete, check data integrity, validate JSON
- User Story 2: Deploy dashboard, access via port-forward, verify metrics display
- User Story 3: Validate JSON schema, test jq queries, verify all required fields

**Suggested MVP Scope**: Phases 1-3 only (34 tasks, ~16 hours) delivers fully functional benchmark with JSON export

---

## Notes

- All tasks include specific file paths for implementation
- Pod deployment tasks (T016-T023) MUST be sequential (IP dependency chain)
- Metrics monitoring (T024) spans 30 minutes - script waits for completion
- Grafana dashboard (Phase 4) is independent of benchmark script (Phase 3) - can parallelize
- JSON enhancement (Phase 5) modifies existing script from Phase 3 - must follow sequentially
- No tests requested in specification - validation via manual execution per quickstart.md
- Constitution principles validated: CLI contract (existing udptool), containers (AKS pods), metrics (kubectl top + JSON), benchmarking (30-min deterministic), resources (monitored)
