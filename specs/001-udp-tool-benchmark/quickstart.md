# Quickstart Guide

## Prerequisites

- VS Code Dev Container with repository opened (`Remote - Containers` extension).
- Docker Engine ≥ 26.x with permissions to build images.
- Azure CLI ≥ 2.60 with access to the target subscription (for Kubernetes benchmarks).
- kubectl ≥ 1.29 configured to talk to the benchmark cluster when running Kubernetes scenarios.

## Step 1: Build All Implementations

```bash
scripts/build/build-all.sh
```

- Compiles C, Go, Rust, .NET, Python (PyInstaller), and Java binaries inside the Dev Container.
- Artifacts are placed under `src/<language>/dist/` and symlinked into `bin/` for convenience.

## Step 2: Run Dev Container udptool suite

```bash
scripts/run/dev-container-smoke.sh --language all
```

- Verifies CLI help parity, executes send/recv/route scenarios with seeded fixtures, and stores outputs in `artifacts/dev-container/<language>/`.
- Fails if exit codes or help text differ across implementations.

## Step 3: Build Docker Images & Benchmarks

```bash
scripts/run/docker-benchmark.sh --language all
```

- Builds per-language container images using `docker/<language>/Dockerfile`.
- Executes the full benchmark matrix, enforcing resource budgets and writing metrics to `artifacts/metrics/<language>/docker/`.

## Step 4: (Optional) Kubernetes Benchmarks

```bash
scripts/deploy/deploy-aks.sh
scripts/run/k8s-benchmark.sh --language all
```

- Deploys/updates the AKS benchmark cluster and runs Jobs for each implementation.
- Metrics synchronized to `artifacts/metrics/<language>/kubernetes/`.

## Step 5: Generate Consolidated Report

```bash
scripts/report/generate-summary.sh
```

- Aggregates metrics across all environments, producing `artifacts/reports/summary.md` with tables and variance analysis.

## Cleanup

```bash
scripts/deploy/destroy-aks.sh   # Removes AKS resources
rm -rf artifacts/*              # Purge local metrics (optional)
```

Use cleanup after exporting required artifacts to keep workspace tidy.
