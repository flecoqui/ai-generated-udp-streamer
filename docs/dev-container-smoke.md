# Dev Container udptool suite

The Dev Container udptool suite verifies the shared `udptool` CLI contract across all language implementations before deeper benchmarking or packaging work begins.

## Prerequisites

- VS Code Dev Container opened for this repository.
- Toolchains installed in the container image (gcc, Go, Rust, .NET 8 SDK, Python 3.12, Java 21, Bats).

## Running the Suite

```bash
scripts/run/dev-container-smoke.sh --language all
```

### Key Flags

- `--language <name>`: Limit the run to a single implementation (`c`, `go`, `rust`, `dotnet`, `python`, `java`).
- `--artifacts <dir>`: Override default artifact output directory (`artifacts/dev-container/<language>`).
- `--no-build`: Skip compilation steps to reuse previously built binaries.

## What the Suite Does

1. Builds each implementation into `bin/` using language-specific toolchains.
2. Executes `udptool --help` and `udptool --version` to confirm parity.
3. Runs stub send/recv/route invocations using shared fixtures and captures structured JSON outputs.
4. Stores logs and command transcripts under `artifacts/dev-container/<language>/`.

## Expected Outcomes

- Exit code `0` when all checks succeed.
- Exit code `1` if input validation fails or a binary is missing.
- Exit code `2` if a runtime error occurs (e.g., build failure).

## Related Tests

`tests/integration/dev-container/cli_smoke.bats` wraps the smoke script to integrate with Bats for CI usage.
