#!/usr/bin/env python3
"""Unified udptool CLI implementation for Python."""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import socket
import sys
import time
from dataclasses import dataclass
from pathlib import Path

VERSION = "0.1.0"
CHUNK_SIZE = 4096
SOCKET_TIMEOUT = 0.2


@dataclass
class Options:
    mode: str
    file: str | None
    address: str | None
    input_address: str | None
    output_address: str | None
    counter: int
    duration_ms: int
    bitrate_bps: int


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="udptool",
        add_help=False,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description=(
            "Usage: udptool [--version] [--help] (--send|--recv|--route) [OPTIONS]\n\n"
            "Common options:\n"
            "  --file PATH                Required for --send/--recv.\n"
            "  --address IP:PORT          Required for --send/--recv.\n"
            "  --input-address IP:PORT    Required for --route.\n"
            "  --output-address IP:PORT   Required for --route.\n"
            "  --counter N                Optional repetition count (0 = infinite). Default: 1.\n"
            "  --durationms MS            Optional duration in milliseconds (0 = no limit). Default: 0.\n\n"
            "  --bitrate BPS              Optional for --send: target bitrate in bits per second (pacing).\n\n"
            "Exit codes:\n"
            "  0 Success\n"
            "  1 Validation error\n"
            "  2 Runtime error"
        ),
    )

    parser.add_argument("--help", action="store_true", dest="show_help")
    parser.add_argument("--version", action="store_true", dest="show_version")
    parser.add_argument("--send", action="store_true")
    parser.add_argument("--recv", action="store_true")
    parser.add_argument("--route", action="store_true")
    parser.add_argument("--file")
    parser.add_argument("--address")
    parser.add_argument("--input-address")
    parser.add_argument("--output-address")
    parser.add_argument("--counter", type=int, default=1)
    parser.add_argument("--durationms", type=int, default=0)
    parser.add_argument("--bitrate", type=int, default=0)
    return parser


def _is_valid_address(value: str | None) -> bool:
    if not value or ":" not in value:
        return False
    host, _, port = value.rpartition(":")
    if not host or not port:
        return False
    try:
        int(port)
    except ValueError:
        return False
    return True


def parse_args(argv: list[str]) -> Options:
    parser = build_parser()
    namespace, _ = parser.parse_known_args(argv)

    if namespace.show_help:
        build_parser().print_help()
        sys.exit(0)

    if namespace.show_version:
        print(f"udptool {VERSION} (Python implementation)")
        sys.exit(0)

    mode_flags = [namespace.send, namespace.recv, namespace.route]
    if sum(bool(flag) for flag in mode_flags) != 1:
        raise ValueError("one of --send, --recv, or --route must be specified")

    selected_mode = "send" if namespace.send else "recv" if namespace.recv else "route"

    counter = namespace.counter
    duration = namespace.durationms
    bitrate = namespace.bitrate
    if counter is None or counter < 0:
        raise ValueError("--counter must be a non-negative integer")
    if duration is None or duration < 0:
        raise ValueError("--durationms must be a non-negative integer")

    file_path = namespace.file
    address = namespace.address
    input_address = namespace.input_address
    output_address = namespace.output_address

    if selected_mode in {"send", "recv"}:
        if not file_path:
            raise ValueError("--file is required for --send/--recv")
        if not _is_valid_address(address):
            raise ValueError("--address must be provided as IP:PORT")

    if selected_mode == "route":
        if not (_is_valid_address(input_address) and _is_valid_address(output_address)):
            raise ValueError("--input-address and --output-address must be provided as IP:PORT")
        if input_address == output_address:
            raise ValueError("--input-address and --output-address must differ")

    return Options(
        mode=selected_mode,
        file=file_path,
        address=address,
        input_address=input_address,
        output_address=output_address,
        counter=counter,
        duration_ms=duration,
        bitrate_bps=bitrate,
    )


def split_host_port(value: str) -> tuple[str, int]:
    host, _, port_str = value.rpartition(":")
    if not host or not port_str:
        raise ValueError(f"Invalid address: {value}")
    return host, int(port_str)


def build_payload(opts: Options, extra: dict[str, object]) -> dict[str, object]:
    payload: dict[str, object] = {
        "event": "udptool_stub",
        "language": "python",
        "mode": opts.mode,
        "file": opts.file,
        "address": opts.address,
        "input_address": opts.input_address,
        "output_address": opts.output_address,
        "counter": opts.counter,
        "duration_ms": opts.duration_ms,
        "bitrate_bps": opts.bitrate_bps if (opts.mode == "send" and opts.bitrate_bps > 0) else None,
    }
    payload.update(extra)
    
    # Calculate reception bitrate for recv mode
    if opts.mode == "recv" and "bytes_received" in extra and "elapsed_ms" in extra:
        bytes_received = extra["bytes_received"]
        elapsed_ms = extra["elapsed_ms"]
        if bytes_received > 0 and elapsed_ms > 0:
            elapsed_seconds = elapsed_ms / 1000.0
            payload["recv_bitrate_bps"] = int(bytes_received * 8.0 / elapsed_seconds)
        else:
            payload["recv_bitrate_bps"] = None
    else:
        payload["recv_bitrate_bps"] = None
    
    return payload


def is_multicast(host: str) -> bool:
    try:
        return ipaddress.ip_address(host).is_multicast
    except ValueError:
        return False


def deadline_seconds(duration_ms: int) -> float | None:
    if duration_ms <= 0:
        return None
    return time.perf_counter() + duration_ms / 1000.0


def run_send(opts: Options) -> dict[str, object]:
    host, port = split_host_port(opts.address or "")
    destination = (host, port)
    file_path = Path(opts.file or "")
    data = file_path.read_bytes()
    header_file = f"FILE:{file_path.name}\n".encode()
    header_length = f"LENGTH:{len(data)}\n".encode()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    iterations_done = 0
    bytes_sent = 0
    start = time.perf_counter()
    deadline = deadline_seconds(opts.duration_ms)

    # Pacing configuration (50ms window)
    pacing_interval_ms = 50
    bytes_in_interval = 0
    interval_start = time.perf_counter()

    try:
        while True:
            if opts.counter and iterations_done >= opts.counter:
                break
            if deadline is not None and iterations_done > 0 and time.perf_counter() >= deadline:
                break

            sock.sendto(header_file, destination)
            sock.sendto(header_length, destination)
            for offset in range(0, len(data), CHUNK_SIZE):
                chunk = data[offset : offset + CHUNK_SIZE]
                
                # Per-packet pacing: account for actual send time
                send_start = time.perf_counter() if opts.bitrate_bps > 0 else 0
                
                sock.sendto(chunk, destination)
                
                # Calculate delay based on target bitrate, subtracting actual send time
                if opts.bitrate_bps > 0:
                    send_time = time.perf_counter() - send_start
                    chunk_bits = len(chunk) * 8.0
                    target_delay = chunk_bits / opts.bitrate_bps
                    
                    if target_delay > send_time:
                        actual_delay = target_delay - send_time
                        
                        # For delays >= 1ms, use time.sleep to avoid burning CPU
                        if actual_delay >= 0.001:
                            time.sleep(actual_delay)
                        elif actual_delay > 0:
                            # For sub-millisecond delays, use busy-wait for precise timing
                            deadline_time = time.perf_counter() + actual_delay
                            while time.perf_counter() < deadline_time:
                                # Busy-wait (spin) for precise timing
                                pass
            bytes_sent += len(data)
            iterations_done += 1

            if deadline is not None and time.perf_counter() >= deadline:
                break
            if opts.counter == 0 and deadline is None:
                time.sleep(0.01)
    finally:
        sock.close()

    elapsed_ms = int((time.perf_counter() - start) * 1000)
    return build_payload(
        opts,
        {
            "bytes_sent": bytes_sent,
            "files_processed": iterations_done,
            "elapsed_ms": elapsed_ms,
        },
    )


def receiver_target(base: Path, index: int, total: int | None) -> Path:
    if total is not None and total > 1:
        return base.with_name(f"{base.name}.{index}")
    return base


def run_recv(opts: Options) -> dict[str, object]:
    host, port = split_host_port(opts.address or "")
    bind_host = host if host not in {"", "0.0.0.0"} else "0.0.0.0"

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8*1024*1024)  # 8MB receive buffer
    sock.bind((bind_host, port))

    if is_multicast(host):
        mreq = socket.inet_aton(host) + socket.inet_aton("0.0.0.0")
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)

    sock.settimeout(SOCKET_TIMEOUT)

    base_path = Path(opts.file or "capture.dat")
    files_expected = opts.counter if opts.counter > 0 else None

    state = "wait_file"
    target_path: Path | None = None
    expected_size: int | None = None
    received_for_file = 0
    current_file = None

    files_captured = 0
    bytes_received = 0
    total_elapsed_ms = 0

    start = time.perf_counter()
    deadline = deadline_seconds(opts.duration_ms)
    payload_start = 0.0

    try:
        while True:
            if files_expected is not None and files_captured >= files_expected:
                break
            if deadline is not None and time.perf_counter() >= deadline:
                break

            try:
                data, _ = sock.recvfrom(65535)
            except socket.timeout:
                continue

            if state == "wait_file":
                if data.startswith(b"FILE:"):
                    # Always use the base_path specified by --file, ignoring the filename from the sender
                    target_path = receiver_target(base_path, files_captured + 1, files_expected)
                    state = "wait_length"
                continue

            if state == "wait_length":
                if data.startswith(b"LENGTH:"):
                    try:
                        expected_size = int(data[7:].strip())
                    except ValueError:
                        expected_size = 0
                    if target_path is None:
                        target_path = receiver_target(base_path, files_captured + 1, files_expected)
                    target_path.parent.mkdir(parents=True, exist_ok=True)
                    current_file = target_path.open("wb")
                    received_for_file = 0
                    payload_start = time.perf_counter()
                    state = "receiving"
                continue

            if state == "receiving":
                if current_file is not None:
                    current_file.write(data)
                received_for_file += len(data)
                bytes_received += len(data)
                if expected_size is not None and received_for_file >= expected_size:
                    payload_end = time.perf_counter()
                    total_elapsed_ms += int((payload_end - payload_start) * 1000)
                    if current_file is not None:
                        current_file.close()
                        current_file = None
                    files_captured += 1
                    expected_size = None
                    state = "wait_file"
    finally:
        if current_file is not None:
            current_file.close()
        sock.close()

    return build_payload(
        opts,
        {
            "bytes_received": bytes_received,
            "files_processed": files_captured,
            "elapsed_ms": total_elapsed_ms,
        },
    )


def run_route(opts: Options) -> dict[str, object]:
    in_host, in_port = split_host_port(opts.input_address or "")
    out_host, out_port = split_host_port(opts.output_address or "")

    bind_host = in_host if in_host not in {"", "0.0.0.0"} else "0.0.0.0"

    recv_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    recv_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    recv_sock.bind((bind_host, in_port))

    if is_multicast(in_host):
        mreq = socket.inet_aton(in_host) + socket.inet_aton("0.0.0.0")
        recv_sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)

    recv_sock.settimeout(SOCKET_TIMEOUT)

    send_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    destination = (out_host, out_port)

    bytes_forwarded = 0
    packets_forwarded = 0
    start = time.perf_counter()
    deadline = deadline_seconds(opts.duration_ms)

    try:
        while True:
            if deadline is not None and time.perf_counter() >= deadline:
                break
            try:
                data, _ = recv_sock.recvfrom(65535)
            except socket.timeout:
                continue
            send_sock.sendto(data, destination)
            bytes_forwarded += len(data)
            packets_forwarded += 1
    finally:
        recv_sock.close()
        send_sock.close()

    elapsed_ms = int((time.perf_counter() - start) * 1000)
    return build_payload(
        opts,
        {
            "bytes_forwarded": bytes_forwarded,
            "packets_forwarded": packets_forwarded,
            "elapsed_ms": elapsed_ms,
        },
    )


def emit_payload(payload: dict[str, object]) -> None:
    json.dump(payload, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv:
        build_parser().print_help()
        return 1

    try:
        opts = parse_args(argv)
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    try:
        if opts.mode == "send":
            payload = run_send(opts)
        elif opts.mode == "recv":
            payload = run_recv(opts)
        else:
            payload = run_route(opts)
    except OSError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2

    emit_payload(payload)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
