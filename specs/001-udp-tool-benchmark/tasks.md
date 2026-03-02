# Tasks: UDP Tool Cross-Language Benchmark

**Input**: Design documents from `/specs/001-udp-tool-benchmark/`
**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Tests**: Scripts and udptool suites are included where explicitly called out in the specification. Additional unit tests are scoped per language as needed during implementation.

**Constitution Alignment**: Task groups ensure coverage for CLI parity, environment fidelity, metrics instrumentation, deterministic benchmarks, and resource budget enforcement.

**Organization**: Tasks are grouped by user story so that each slice is independently implementable and testable.

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Establish shared datasets, environment defaults, and artifact scaffolding.

- [ ] T001 Create canonical fixture generator script in `scripts/fixtures/prepare-fixtures.sh`
- [ ] T002 Define deterministic dataset manifest in `data/fixtures/manifest.json`
- [ ] T003 Add artifact repository guide in `artifacts/README.md`
- [ ] T004 Configure shared environment defaults in `scripts/common/env.sh`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Provide common validation, metrics schema, and reusable benchmark helpers required by every story.

- [ ] T005 Implement CLI parity validation helper in `scripts/common/cli-contract-check.sh`
- [ ] T006 Publish structured metrics schema in `scripts/metrics/schema.json`
- [ ] T007 [P] Scaffold shared benchmark helper library in `scripts/common/benchmark-lib.sh`
- [ ] T008 [P] Build reusable metrics collection utility in `scripts/metrics/collect-metrics.sh`

**Checkpoint**: Foundation ready—user stories can proceed in parallel.

---

## Phase 3: User Story 1 - Unified CLI Smoke Tests in Dev Container (Priority: P1) 🎯 MVP

**Goal**: Deliver parity-checked `udptool` binaries for all six languages with Dev Container smoke automation.

**Independent Test**: `scripts/run/dev-container-smoke.sh --language all` succeeds and `tests/integration/dev-container/cli_smoke.bats` passes.

### Implementation for User Story 1

- [ ] T009 [P] [US1] Implement CLI for C binary in `src/c/udptoolc/main.c`
- [ ] T010 [P] [US1] Implement CLI for Go binary in `src/go/udptoolgo/cmd/root.go`
- [ ] T011 [P] [US1] Implement CLI for Rust binary in `src/rust/udptoolrust/src/main.rs`
- [ ] T012 [P] [US1] Implement CLI for .NET binary in `src/dotnet/udptooldotnet/Program.cs`
- [ ] T013 [P] [US1] Implement CLI for Python binary in `src/python/udptoolpython/main.py`
- [ ] T014 [P] [US1] Implement CLI for Java binary in `src/java/udptooljava/src/main/java/com/example/udptool/Main.java`
- [ ] T015 [US1] Author Dev Container udptool suite in `tests/integration/dev-container/cli_smoke.bats`
- [ ] T016 [US1] Implement Dev Container orchestrator script in `scripts/run/dev-container-smoke.sh`
- [ ] T017 [US1] Document smoke workflow in `docs/dev-container-smoke.md`

**Checkpoint**: Dev Container automation validates CLI parity across all languages.

---

## Phase 4: User Story 2 - Automated Docker Benchmarks (Priority: P2)

**Goal**: Package each implementation as a Docker image and run automated benchmarks with metrics capture.

**Independent Test**: `scripts/run/docker-benchmark.sh --language all` completes and archives metrics under `artifacts/metrics/<language>/docker/`.

### Implementation for User Story 2

- [ ] T018 [P] [US2] Create Dockerfile for C implementation in `docker/c/Dockerfile`
- [ ] T019 [P] [US2] Create Dockerfile for Go implementation in `docker/go/Dockerfile`
- [ ] T020 [P] [US2] Create Dockerfile for Rust implementation in `docker/rust/Dockerfile`
- [ ] T021 [P] [US2] Create Dockerfile for .NET implementation in `docker/dotnet/Dockerfile`
- [ ] T022 [P] [US2] Create Dockerfile for Python implementation in `docker/python/Dockerfile`
- [ ] T023 [P] [US2] Create Dockerfile for Java implementation in `docker/java/Dockerfile`
- [ ] T024 [US2] Implement Docker benchmark orchestrator in `scripts/run/docker-benchmark.sh`
- [ ] T025 [US2] Capture Docker benchmark configuration in `scripts/run/docker-benchmark.env`
- [ ] T026 [US2] Add Docker benchmark verification suite in `tests/benchmarks/docker_suite.bats`

**Checkpoint**: Docker automation produces metrics and enforces resource budgets for every binary.

---

## Phase 5: User Story 3 - Kubernetes Benchmark Execution (Priority: P3)

**Goal**: Run per-language Jobs on the reference AKS cluster, handling multicast fallbacks and artifact sync.

**Independent Test**: `scripts/run/k8s-benchmark.sh --language all` completes with Jobs finishing in the cluster and metrics synced to `artifacts/metrics/<language>/kubernetes/`.

### Implementation for User Story 3

- [ ] T027 [P] [US3] Author Kubernetes Job manifest for C implementation in `k8s/jobs/udptool-c.yaml`
- [ ] T028 [P] [US3] Author Kubernetes Job manifest for Go implementation in `k8s/jobs/udptool-go.yaml`
- [ ] T029 [P] [US3] Author Kubernetes Job manifest for Rust implementation in `k8s/jobs/udptool-rust.yaml`
- [ ] T030 [P] [US3] Author Kubernetes Job manifest for .NET implementation in `k8s/jobs/udptool-dotnet.yaml`
- [ ] T031 [P] [US3] Author Kubernetes Job manifest for Python implementation in `k8s/jobs/udptool-python.yaml`
- [ ] T032 [P] [US3] Author Kubernetes Job manifest for Java implementation in `k8s/jobs/udptool-java.yaml`
- [ ] T033 [US3] Define benchmark configuration ConfigMap in `k8s/config/benchmark-configmap.yaml`
- [ ] T034 [US3] Implement Kubernetes benchmark orchestrator in `scripts/run/k8s-benchmark.sh`
- [ ] T035 [US3] Implement AKS bootstrap script in `scripts/deploy/deploy-aks.sh`
- [ ] T036 [US3] Implement AKS teardown script in `scripts/deploy/destroy-aks.sh`

**Checkpoint**: Kubernetes automation aligns with other environments and documents multicast fallbacks.

---

## Phase 6: User Story 4 - Consolidated Benchmark Reporting (Priority: P3)

**Goal**: Generate consolidated reports and visualizations comparing implementations across environments.

**Independent Test**: `scripts/report/generate-summary.sh` produces `artifacts/reports/summary.md` and chart assets with highlighted thresholds.

### Implementation for User Story 4

- [ ] T037 [P] [US4] Implement metrics aggregation pipeline in `scripts/report/aggregate.py`
- [ ] T038 [P] [US4] Implement visualization generator in `scripts/report/charts.py`
- [ ] T039 [US4] Author report generation script in `scripts/report/generate-summary.sh`
- [ ] T040 [US4] Document report interpretation guidance in `docs/reports/interpretation.md`

**Checkpoint**: Reports deliver actionable comparisons without manual log inspection.

---

## Phase 7: User Story 5 - CI-Oriented Regression Safeguards (Priority: P4)

**Goal**: Enforce CLI and resource regressions through automated CI workflows.

**Independent Test**: GitHub Actions workflow `.github/workflows/ci-benchmark.yml` runs successfully on a test branch, failing when CLI contract or metrics budgets regress.

### Implementation for User Story 5

- [ ] T041 [US5] Create CI benchmark workflow in `.github/workflows/ci-benchmark.yml`
- [ ] T042 [US5] Implement metrics validation step in `scripts/ci/validate-metrics.py`
- [ ] T043 [US5] Implement CLI contract diff check in `scripts/ci/check-cli-contract.sh`
- [ ] T044 [US5] Configure CI cache/bootstrap helper in `scripts/ci/setup-cache.sh`

**Checkpoint**: CI workflows guard future changes against contract or budget regressions.

---

## Phase 8: Polish & Cross-Cutting Concerns

**Purpose**: Final documentation, cleanup, and validation touching multiple stories.

- [ ] T045 Update top-level quickstart alignment notes in `docs/quickstart-updates.md`
- [ ] T046 Run end-to-end verification and capture results in `artifacts/reports/validation-log.md`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)** → **Foundational (Phase 2)** → enables all user stories.
- **User Story Phases (3–7)** depend on Foundational completion but can proceed in parallel where noted.
- **Polish (Phase 8)** depends on desired user stories being complete.

### User Story Dependencies

1. **US1 (P1)**: Baseline; no dependencies beyond Phase 2.
2. **US2 (P2)**: Depends on US1 binaries to package images.
3. **US3 (P3)**: Depends on US1 binaries and US2 container images.
4. **US4 (P3)**: Depends on metrics emitted by US1–US3 automation.
5. **US5 (P4)**: Depends on outputs from US1–US4 to enforce regression checks.

### Parallel Opportunities

- Tasks marked `[P]` are parallelizable (distinct files, minimal dependencies).
- Within US1, language-specific CLI implementations (T009–T014) can proceed concurrently.
- Docker and Kubernetes manifests per language (T018–T023, T027–T032) can run in parallel after foundation.
- Reporting aggregation and visualization tasks (T037–T038) can run concurrently once metrics format is stable.

---

## Implementation Strategy

1. **MVP (US1)**: Complete Phases 1–3 to deliver Dev Container parity and smoke automation.
2. **Incremental Delivery**: Add Docker (US2), Kubernetes (US3), Reporting (US4), and CI (US5) sequentially, validating after each checkpoint.
3. **Parallel Staffing**: After Phase 2, assign different language owners for US1 tasks while another contributor scaffolds Docker images to accelerate US2 readiness.

---

## Summary

- **Total Tasks**: 46
- **Tasks per User Story**:
  - US1: 9 tasks
  - US2: 9 tasks
  - US3: 10 tasks
  - US4: 4 tasks
  - US5: 4 tasks
- **Parallel Opportunities**: 17 tasks marked `[P]`
- **Independent Tests**:
  - US1: `scripts/run/dev-container-smoke.sh --language all`
  - US2: `scripts/run/docker-benchmark.sh --language all`
  - US3: `scripts/run/k8s-benchmark.sh --language all`
  - US4: `scripts/report/generate-summary.sh`
  - US5: `.github/workflows/ci-benchmark.yml` via workflow dispatch
- **Suggested MVP Scope**: Complete phases through User Story 1 for Dev Container parity.
- **Format Validation**: All tasks follow `- [ ] T### [P?] [Story?] Description with file path` structure.
