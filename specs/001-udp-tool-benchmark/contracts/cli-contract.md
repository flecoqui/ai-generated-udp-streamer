# `udptool` CLI Contract

## Subcommands

| Subcommand | Purpose | Mandatory Flags | Optional Flags |
|------------|---------|-----------------|----------------|
| `--send` | Stream a local file over UDP to the specified address and port | `--file`, `--address` | `--counter`, `--durationms` |
| `--recv` | Capture a UDP stream and persist it to a local file | `--file`, `--address` | `--counter`, `--durationms` |
| `--route` | Receive a UDP stream and forward it to another address/port | `--input-address`, `--output-address` | `--durationms` |

## Flag Specification

| Flag | Type | Description | Default | Validation |
|------|------|-------------|---------|------------|
| `--file` | Path | Source file for send, destination file for recv | N/A | Must exist for send; parent directory must exist for recv |
| `--address` | `IP:PORT` | Target/source address for send/recv | N/A | IP must be IPv4 (unicast or multicast); port 1-65535 |
| `--input-address` | `IP:PORT` | Input address for routing | N/A | Required for `--route`; multicast allowed |
| `--output-address` | `IP:PORT` | Output address for routing | N/A | Required for `--route`; must not equal `--input-address` |
| `--counter` | Integer | Number of iterations; `0` = infinite | `1` | `>= 0` |
| `--durationms` | Integer | Maximum runtime in milliseconds; `0` = no limit | `0` | `>= 0` |
| `--help` | Flag | Display command usage | `false` | Prints standardized usage text |
| `--version` | Flag | Display semantic version info | `false` | Includes git hash build metadata |

## Exit Codes

| Code | Meaning | Notes |
|------|---------|-------|
| `0` | Success | Operation completed without validation or runtime errors |
| `1` | Validation failure | Missing/invalid flags, file access issues detected pre-run |
| `2` | Runtime error | Network failure, exceeded budgets, or unhandled exception |

## Logging & Metrics

- STDOUT: Structured JSON lines with fields `timestamp`, `language`, `scenario`, `event`, `detail`.
- STDERR: Human-readable diagnostics and stack traces.
- Metrics:
  - Emitted to STDOUT as JSONL under key `metrics` at completion.
  - Mirrored to file `artifacts/metrics/<language>/<environment>/<scenario>.json` by orchestration scripts.

## Deterministic Behavior

- Help text must match across languages (verified via `scripts/run/dev-container-smoke.sh --diff-help`).
- Default buffer sizes and retry policies documented in README appendix.
- Duration enforcement relies on monotonic clocks; all implementations must honor `--durationms` with ±50 ms tolerance.

## Configuration Sources

- CLI flags take precedence over environment variables.
- Environment variables (optional):
  - `UDPTOOL_LOG_LEVEL` (`info`, `debug`)
  - `UDPTOOL_METRICS_FORMAT` (`jsonl`, `prometheus`)
- No interactive prompts; non-zero exit code when required data is missing.

## Artifact Layout

```
artifacts/
  metrics/<language>/<environment>/<scenario>.json
  logs/<language>/<environment>/<scenario>.log
  captures/<scenario>/[files]
```

Scripts must honor this layout across all languages to satisfy automation requirements.
