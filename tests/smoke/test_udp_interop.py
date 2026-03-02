#!/usr/bin/env python3
"""End-to-end UDP interoperability smoke tests across language implementations."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Callable

ROOT = Path(__file__).resolve().parents[2]
PY_TOOL = ROOT / "src/python/udptoolpython/main.py"
C_TOOL = ROOT / "src/c/udptoolc/udptoolc"
GO_TOOL = ROOT / "src/go/udptoolgo/udptoolgo"
DOTNET_DLL = ROOT / "src/dotnet/udptooldotnet/bin/Debug/net8.0/udptooldotnet.dll"
JAVA_CP = ROOT / "src/java/udptooljava/src/main/java"
JAVA_MAIN = "com.example.udptool.Main"
RUST_TOOL = ROOT / "src/rust/udptoolrust/target/debug/udptoolrust"


def ensure_artifacts_exist() -> None:
    for path in (PY_TOOL, C_TOOL, GO_TOOL, DOTNET_DLL, RUST_TOOL):
        if not path.exists():
            raise FileNotFoundError(f"Required executable missing: {path}")
    java_main_path = JAVA_CP / JAVA_MAIN.replace(".", "/")
    if not (java_main_path.with_suffix(".class")).exists():
        raise FileNotFoundError("Java classes not compiled; run `javac` before invoking this script.")


def python_send(port: int, payload_path: Path) -> list[str]:
    return [
        sys.executable,
        str(PY_TOOL),
        "--send",
        "--file",
        str(payload_path),
        "--address",
        f"127.0.0.1:{port}",
        "--counter",
        "1",
    ]


def python_recv(port: int, capture_path: Path) -> list[str]:
    return [
        sys.executable,
        str(PY_TOOL),
        "--recv",
        "--file",
        str(capture_path),
        "--address",
        f"0.0.0.0:{port}",
        "--counter",
        "1",
        "--durationms",
        "2000",
    ]


def c_recv(port: int, capture_path: Path) -> list[str]:
    return [
        str(C_TOOL),
        "--recv",
        "--file",
        str(capture_path),
        "--address",
        f"0.0.0.0:{port}",
        "--counter",
        "1",
        "--durationms",
        "2000",
    ]


def go_send(port: int, payload_path: Path) -> list[str]:
    return [
        str(GO_TOOL),
        "--send",
        "--file",
        str(payload_path),
        "--address",
        f"127.0.0.1:{port}",
        "--counter",
        "1",
    ]


def go_recv(port: int, capture_path: Path) -> list[str]:
    return [
        str(GO_TOOL),
        "--recv",
        "--file",
        str(capture_path),
        "--address",
        f"0.0.0.0:{port}",
        "--counter",
        "1",
        "--durationms",
        "2000",
    ]


def c_send(port: int, payload_path: Path) -> list[str]:
    return [
        str(C_TOOL),
        "--send",
        "--file",
        str(payload_path),
        "--address",
        f"127.0.0.1:{port}",
        "--counter",
        "1",
    ]


def dotnet_recv(port: int, capture_path: Path) -> list[str]:
    return [
        "dotnet",
        str(DOTNET_DLL),
        "--recv",
        "--file",
        str(capture_path),
        "--address",
        f"0.0.0.0:{port}",
        "--counter",
        "1",
        "--durationms",
        "2000",
    ]


def dotnet_send(port: int, payload_path: Path) -> list[str]:
    return [
        "dotnet",
        str(DOTNET_DLL),
        "--send",
        "--file",
        str(payload_path),
        "--address",
        f"127.0.0.1:{port}",
        "--counter",
        "1",
    ]


def java_recv(port: int, capture_path: Path) -> list[str]:
    return [
        "java",
        "-cp",
        str(JAVA_CP),
        JAVA_MAIN,
        "--recv",
        "--file",
        str(capture_path),
        "--address",
        f"0.0.0.0:{port}",
        "--counter",
        "1",
        "--durationms",
        "2000",
    ]


def rust_send(port: int, payload_path: Path) -> list[str]:
    return [
        str(RUST_TOOL),
        "--send",
        "--file",
        str(payload_path),
        "--address",
        f"127.0.0.1:{port}",
        "--counter",
        "1",
    ]


def rust_recv(port: int, capture_path: Path) -> list[str]:
    return [
        str(RUST_TOOL),
        "--recv",
        "--file",
        str(capture_path),
        "--address",
        f"0.0.0.0:{port}",
        "--counter",
        "1",
        "--durationms",
        "2000",
    ]


TESTS: list[tuple[str, Callable[[int, Path], list[str]], Callable[[int, Path], list[str]]]] = [
    ("python->go", python_send, go_recv),
    ("c->dotnet", c_send, dotnet_recv),
    ("dotnet->java", dotnet_send, java_recv),
    ("python->rust", python_send, rust_recv),
    ("rust->go", rust_send, go_recv),
]


def collect_json(output: str, label: str) -> dict[str, object]:
    output = output.strip()
    if not output:
        raise RuntimeError(f"{label} produced no output")
    try:
        return json.loads(output.splitlines()[-1])
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{label} emitted non-JSON output: {output}") from exc


def run_interop(name: str, sender_builder, receiver_builder, port: int) -> None:
    with tempfile.TemporaryDirectory() as tmpdir:
        tmpdir_path = Path(tmpdir)
        payload_dir = tmpdir_path / "tx"
        payload_dir.mkdir(parents=True, exist_ok=True)
        payload_path = payload_dir / "payload.bin"
        payload_path.write_bytes(b"udp smoke test payload\n")
        capture_path = tmpdir_path / "rx" / "capture.bin"
        capture_path.parent.mkdir(parents=True, exist_ok=True)

        recv_cmd = receiver_builder(port, capture_path)
        sender_cmd = sender_builder(port, payload_path)

        receiver = subprocess.Popen(
            recv_cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            time.sleep(0.8)
            sender_result = subprocess.run(
                sender_cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=True,
            )
            try:
                recv_stdout, recv_stderr = receiver.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                receiver.kill()
                recv_stdout, recv_stderr = receiver.communicate()
                raise RuntimeError(f"{name} receiver timed out; stderr={recv_stderr}")
        finally:
            if receiver.poll() is None:
                receiver.terminate()
                try:
                    receiver.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    receiver.kill()

        if receiver.returncode != 0:
            raise RuntimeError(
                f"{name} receiver failed with code {receiver.returncode}: {recv_stderr.strip()}"
            )

        send_payload = collect_json(sender_result.stdout, f"{name} sender")
        recv_payload = collect_json(recv_stdout, f"{name} receiver")

        if send_payload.get("files_processed", 1) < 1:
            raise AssertionError(f"{name} sender reported no files processed: {send_payload}")
        if recv_payload.get("files_processed", 0) < 1:
            raise AssertionError(f"{name} receiver reported no files processed: {recv_payload}")

        candidates = [p for p in tmpdir_path.rglob("*.bin") if p != payload_path]
        if not candidates:
            contents = sorted(str(p.relative_to(tmpdir_path)) for p in tmpdir_path.rglob("*"))
            raise AssertionError(
                f"{name} receiver did not emit a capture file; contents={contents}"
            )
        if len(candidates) > 1:
            raise AssertionError(f"{name} produced multiple capture files: {candidates}")
        captured_path = candidates[0]
        captured = captured_path.read_bytes()
        if captured != payload_path.read_bytes():
            raise AssertionError(f"{name} received payload mismatch")

        print(f"[ok] {name} -> {captured_path.name}")


def main() -> int:
    ensure_artifacts_exist()
    base_port = 48000
    for idx, (name, sender_builder, receiver_builder) in enumerate(TESTS):
        port = base_port + idx
        run_interop(name, sender_builder, receiver_builder, port)
    print("All interoperability smoke tests passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
