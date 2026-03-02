# Data Model

## Entities

### BenchmarkScenario
- **Fields**:
  - `id` (string): Unique identifier such as `send_single_1mb`.
  - `mode` (enum): `send`, `recv`, or `route`.
  - `transport` (enum): `unicast` or `multicast`.
  - `dataset` (enum): `single_1mb`, `hundred_10kb`, `hundred_1mb`.
  - `duration_ms` (integer): Maximum allowed runtime per scenario.
  - `repeat_count` (integer): Number of iterations; `0` indicates indefinite streaming.
  - `routing_target` (string, optional): Destination address for route scenarios.
- **Relationships**: Referenced by `BenchmarkRun` as the workload blueprint.
- **Validation Rules**:
  - `duration_ms >= 0`.
  - `repeat_count >= 0`.
  - `routing_target` required when `mode == route`.
- **State Transitions**: Scenario definitions are immutable once published to preserve benchmark reproducibility.

### ImplementationVariant
- **Fields**:
  - `language` (enum): `c`, `go`, `rust`, `dotnet`, `python`, `java`.
  - `binary_path` (string): Path to built executable.
  - `container_image` (string): Fully qualified image tag.
  - `version_hash` (string): Git or semantic version identifier.
  - `binary_size_bytes` (integer): Size of the executable.
  - `image_size_bytes` (integer): Size of container image manifest.
- **Relationships**: Linked from `BenchmarkRun` to indicate which implementation executed the scenario.
- **Validation Rules**:
  - `binary_size_bytes <= 150 * 1024 * 1024`.
  - `image_size_bytes <= 600 * 1024 * 1024`.
- **State Transitions**: Version increments when binaries or container images change; previous records retained for comparison.

### ExecutionEnvironment
- **Fields**:
  - `name` (enum): `dev-container`, `docker`, `kubernetes`.
  - `orchestrator_version` (string): Toolchain version (e.g., Docker 26.1).
  - `node_spec` (string): CPU/memory characteristics of the host/cluster.
  - `capabilities` (array): Supported features like `multicast`, `prometheus`.
- **Relationships**: Referenced by `BenchmarkRun` for context.
- **Validation Rules**:
  - `name` must be one of the supported environments.
  - `multicast` capability required for multicast scenarios; otherwise run is marked `skipped`.

### BenchmarkRun
- **Fields**:
  - `run_id` (string): Unique identifier per execution.
  - `scenario_id` (string): Foreign key to `BenchmarkScenario`.
  - `implementation_language` (string): Foreign key to `ImplementationVariant`.
  - `environment` (string): Foreign key to `ExecutionEnvironment`.
  - `start_time` / `end_time` (ISO8601).
  - `status` (enum): `success`, `failed`, `skipped`, `degraded`.
  - `artifacts_path` (string): Root directory storing outputs.
- **Relationships**: Aggregates metrics from `MetricsRecord`.
- **Validation Rules**:
  - `start_time < end_time` for completed runs.
  - `status == skipped` requires justification (e.g., `multicastUnsupported`).
  - Artifacts path must exist and contain metrics/log files.
- **State Transitions**:
  - `pending` → `running` → (`success` | `failed` | `skipped` | `degraded`). State machine managed by orchestration scripts.

### MetricsRecord
- **Fields**:
  - `run_id` (string): Foreign key to `BenchmarkRun`.
  - `metric_name` (string): e.g., `duration_ms`, `throughput_mbps`, `memory_peak_mb`.
  - `metric_value` (number): Recorded measurement.
  - `unit` (string).
  - `threshold` (optional number): Expected ceiling/floor; null when not applicable.
  - `status` (enum): `pass`, `warn`, `fail`.
- **Relationships**: Multiple metrics records per `BenchmarkRun`.
- **Validation Rules**:
  - `status` must align with comparison against `threshold` when present.
  - `metric_value` non-negative.

### MetricsReport
- **Fields**:
  - `report_id` (string): Unique ID for aggregate report.
  - `generated_at` (ISO8601).
  - `languages_included` (array of strings).
  - `environments_included` (array of strings).
  - `summary_path` (string): Path to `artifacts/reports/summary.md`.
- **Relationships**: Aggregates multiple `BenchmarkRun` records.
- **Validation Rules**:
  - Must contain at least one language and one environment.
  - Summary file must exist at generation time.

## Derived Relationships
- `ImplementationVariant` ↔ `BenchmarkRun`: one-to-many; each run executes exactly one implementation.
- `ExecutionEnvironment` ↔ `BenchmarkRun`: one-to-many; each run occurs in one environment.
- `BenchmarkScenario` ↔ `BenchmarkRun`: one-to-many; scenario reused across runs.
- `BenchmarkRun` ↔ `MetricsRecord`: one-to-many; each run yields multiple metrics.
- `MetricsReport` aggregates `BenchmarkRun` identifiers for generating comparisons.
