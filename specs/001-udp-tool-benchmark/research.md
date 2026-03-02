# Research Findings

## POSIX UDP Socket Implementation (C)
- **Decision**: Use non-blocking POSIX sockets with `sendto`/`recvfrom`, `setsockopt` for buffer sizing, and `poll` for timeouts.
- **Rationale**: Non-blocking mode with `poll` allows consistent handling of `--durationms` ceilings, packet counters, and multicast group joins while keeping the code portable across Linux distributions inside Dev Container, Docker, and Kubernetes.
- **Alternatives Considered**:
  - Blocking sockets with threads: rejected due to difficulty enforcing deterministic timing and increased memory footprint.
  - `libuv`: rejected to avoid extra dependency overhead and preserve resource discipline.

## Go net Package
- **Decision**: Leverage Go's `net`/`netpacket` primitives with goroutines for send/receive loops and context deadlines for `--durationms` enforcement.
- **Rationale**: Go's standard library already supports UDP multicast via `ListenPacket` and `JoinGroup`, making additional dependencies unnecessary while aligning with constitution lean dependency principle.
- **Alternatives Considered**:
  - Third-party networking libraries (e.g., `golang.org/x/net/ipv4` only): partially redundant; only the multicast helpers from `x/net/ipv4` will be included when kernel-specific controls are required.

## Rust Async Runtime
- **Decision**: Use `tokio` runtime with `socket2` for fine-grained socket configuration and `tokio::time` for deterministic timers.
- **Rationale**: `tokio` provides reliable async I/O with minimal overhead; `socket2` exposes multicast joins and buffer tuning not available in Rust stdlib.
- **Alternatives Considered**:
  - Pure std `std::net::UdpSocket` with threads: lacks async timer precision and multicast ergonomics.
  - `smol` runtime: lighter but with fewer ecosystem integrations for metrics instrumentation.

## .NET Sockets (C#)
- **Decision**: Implement using `System.Net.Sockets.Socket` with `SocketAsyncEventArgs` to avoid allocations and support multicast.
- **Rationale**: Async socket APIs allow deterministic cancellation via `CancellationToken` tied to duration; aligns with resource budgets by minimizing GC pressure.
- **Alternatives Considered**:
  - `UdpClient`: simpler but limited multicast control and synchronous operations that complicate budget enforcement.

## Python Asyncio + socket
- **Decision**: Use `asyncio` loops with `socket` configured in non-blocking mode, wrapped via `loop.add_reader`/`add_writer`, and freeze the binary with PyInstaller.
- **Rationale**: `asyncio` ensures consistent timing for duration/counter logic and integrates cleanly with structured logging; PyInstaller satisfies self-contained binary requirement.
- **Alternatives Considered**:
  - `trio` library: attractive API but adds dependency overhead; `asyncio` suffices and ships with Python 3.12.
  - Pure synchronous loops: risk blocking metrics collectors and complicated signal handling.

## Java DatagramChannel (NIO)
- **Decision**: Utilize `java.nio.channels.DatagramChannel` with selector-based multiplexing and scheduled executor for duration enforcement.
- **Rationale**: NIO channels handle multicast membership and provide non-blocking operations with low overhead; executor services offer precise timing for budgets.
- **Alternatives Considered**:
  - Legacy `DatagramSocket`: lacks non-blocking support and complicates integration with performance metrics.
  - Netty: powerful but introduces significant dependency weight contrary to lean-resource principle.

## Metrics Collection & Serialization
- **Decision**: Record metrics via language-local structures, serialize to JSON Lines with shared schema, and optionally emit Prometheus text format for scraping.
- **Rationale**: JSONL simplifies comparison scripts while Prometheus exposition supports future scraping integrations; both formats align with constitution observability requirements.
- **Alternatives Considered**:
  - Binary formats (e.g., protobuf): high fidelity but add cross-language maintenance overhead.
  - Plain text logs without schema: insufficient for automated comparison.

## Container Build Strategy
- **Decision**: Base images on lightweight distros (Alpine for statically-linked binaries where feasible, Debian-slim for glibc-dependent builds) with multi-stage Dockerfiles per language.
- **Rationale**: Multi-stage builds keep final images under 600 MB, enforce deterministic toolchains, and reduce attack surface.
- **Alternatives Considered**:
  - Single-stage images: simpler but fail size constraints and mix build/runtime dependencies.
  - Distroless images: attractive but complicate debugging and may hinder dynamic language runtimes.

## Benchmark Orchestration
- **Decision**: Author Bash-based orchestration scripts invoking per-language binaries through a shared interface, with helper utilities in Python for metrics post-processing.
- **Rationale**: Bash is readily available in all target environments, while Python scripts enable richer data handling without reimplementing logic per language.
- **Alternatives Considered**:
  - Fully Python-based orchestration: increases coupling to Python runtime for all contributors.
  - Makefiles only: insufficient for dynamic logic like retry policies and metrics parsing.

## Multicast Support in Kubernetes
- **Decision**: Document requirement for AKS node pools with multicast-enabled CNI or provide fallback to unicast test mode with metrics annotations.
- **Rationale**: Not all CNIs support multicast; explicit guidance prevents false failures and aligns with constitution's deterministic benchmarking principle.
- **Alternatives Considered**:
  - Forcing hostNetwork mode: violates container-fidelity and security boundaries.
  - Ignoring multicast in Kubernetes: unacceptable because parity across environments is required; instead provide skip+annotate mechanism.
