#!/usr/bin/env bash
# Orchestrate Docker-based smoke benchmarks for udptool implementations.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: docker-benchmark.sh [OPTIONS]

Options:
  --language <name|all>   Comma-separated list of implementations to run (default: all).
  --artifacts <dir>       Directory to store benchmark logs and JSON payloads (default: artifacts/docker).
  --no-build              Skip image builds and reuse existing tags.
  --help                  Show this message and exit.

Supported languages: c, go, rust, dotnet, python, java.
EOF
}

log() {
  printf '[INFO] %s\n' "$*" >&2
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

is_supported_language() {
  local candidate="$1"
  local supported=(c go rust dotnet python java)
  for lang in "${supported[@]}"; do
    if [[ "$candidate" == "$lang" ]]; then
      return 0
    fi
  done
  return 1
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEFAULT_ENV_FILE="$repo_root/scripts/run/docker-benchmark.env"
if [[ -f "$DEFAULT_ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$DEFAULT_ENV_FILE"
fi

: "${DOCKER_BENCHMARK_TAG_PREFIX:=udptool}"
: "${DOCKER_BENCHMARK_RUNTIME_OPTS:=}"

language_arg="all"
artifacts_arg=""
no_build=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --language)
      shift || die "--language requires a value"
      [[ -n "${1:-}" ]] || die "--language requires a value"
      language_arg="$1"
      ;;
    --artifacts)
      shift || die "--artifacts requires a value"
      [[ -n "${1:-}" ]] || die "--artifacts requires a value"
      artifacts_arg="$1"
      ;;
    --no-build)
      no_build=true
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1"
      ;;
  esac
  shift || true
done

command -v docker >/dev/null 2>&1 || die "docker CLI not found"

declare -a supported=(c go rust dotnet python java)
declare -a selected=()
if [[ "$language_arg" == "all" ]]; then
  selected=("${supported[@]}")
else
  IFS=',' read -r -a requested <<< "$language_arg"
  [[ ${#requested[@]} -gt 0 ]] || die "No languages specified"
  for candidate in "${requested[@]}"; do
    [[ -n "$candidate" ]] || die "Empty language identifier"
    if ! is_supported_language "$candidate"; then
      die "Unsupported language: $candidate"
    fi
    case " ${selected[*]} " in
      *" $candidate "*) ;; # already present
      *) selected+=("$candidate") ;;
    esac
  done
fi

artifact_root="${artifacts_arg:-$repo_root/artifacts/docker}"
mkdir -p "$artifact_root"

sample_dir="$(mktemp -d)"
trap 'rm -rf "$sample_dir"' EXIT
printf 'hello from docker benchmark\n' >"$sample_dir/sample.txt"
touch "$sample_dir/recv.bin"

tag_for_lang() {
  local lang="$1"
  printf '%s-%s:benchmark' "$DOCKER_BENCHMARK_TAG_PREFIX" "$lang"
}

build_image() {
  local lang="$1"
  local tag="$2"
  local build_log="$3"
  local dockerfile="$repo_root/docker/$lang/Dockerfile"
  [[ -f "$dockerfile" ]] || die "Missing Dockerfile for $lang at $dockerfile"
  log "[$lang] Building image"
  if ! docker build -f "$dockerfile" -t "$tag" "$repo_root" >"$build_log" 2>&1; then
    die "[$lang] Docker build failed. See $build_log"
  fi
}

ensure_image_exists() {
  local tag="$1"
  if ! docker image inspect "$tag" >/dev/null 2>&1; then
    die "Image $tag not found. Run without --no-build first."
  fi
}

run_container_capture() {
  local lang="$1"
  local tag="$2"
  local name="$3"
  local artifact_dir="$4"
  shift 4
  local stdout_file="$artifact_dir/${name}.stdout"
  local stderr_file="$artifact_dir/${name}.stderr"
  if ! docker run --rm \
    -v "$sample_dir":/data:rw \
      $DOCKER_BENCHMARK_RUNTIME_OPTS \
      "$tag" "$@" >"$stdout_file" 2>"$stderr_file"; then
    die "[$lang] docker run for ${name} failed. See $stderr_file"
  fi
  printf '%s' "$stdout_file"
}

validate_payload() {
  local lang="$1"
  local json_path="$2"
  local mode="$3"
  local need_file="$4"
  local need_addr="$5"
  local need_input="$6"
  local need_output="$7"
  python3 - "$lang" "$json_path" "$mode" "$need_file" "$need_addr" "$need_input" "$need_output" <<'PY'
import json
import pathlib
import sys
lang, path, mode, need_file, need_addr, need_input, need_output = sys.argv[1:8]
payload = json.loads(pathlib.Path(path).read_text())
if payload.get("event") != "udptool_stub":
    raise SystemExit(f"{path} missing event=udptool_stub")
if payload.get("language") != lang:
    raise SystemExit(f"{path} missing language={lang}")
if payload.get("mode") != mode:
    raise SystemExit(f"{path} missing mode={mode}")
if need_file == "1" and not payload.get("file"):
    raise SystemExit(f"{path} expected file value")
if need_addr == "1" and not payload.get("address"):
    raise SystemExit(f"{path} expected address value")
if need_input == "1" and not payload.get("input_address"):
    raise SystemExit(f"{path} expected input_address value")
if need_output == "1" and not payload.get("output_address"):
    raise SystemExit(f"{path} expected output_address value")
PY
}

assert_contains() {
  local file="$1"
  local needle="$2"
  local message="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    die "$message (file: $file)"
  fi
}

for lang in "${selected[@]}"; do
  lang_artifacts="$artifact_root/$lang"
  mkdir -p "$lang_artifacts"
  build_log="$lang_artifacts/build.log"
  tag="$(tag_for_lang "$lang")"

  if [[ "$no_build" == false ]]; then
    build_image "$lang" "$tag" "$build_log"
  else
    log "[$lang] Skipping build (--no-build set)"
  fi
  ensure_image_exists "$tag"

  log "[$lang] Running Docker benchmarks"
  help_stdout=$(run_container_capture "$lang" "$tag" "help" "$lang_artifacts" --help)
  assert_contains "$help_stdout" "Usage: udptool" "[$lang] Help output missing signature"

  version_stdout=$(run_container_capture "$lang" "$tag" "version" "$lang_artifacts" --version)
  assert_contains "$version_stdout" "0.1.0" "[$lang] Version output missing 0.1.0"

  send_json=$(run_container_capture "$lang" "$tag" "send" "$lang_artifacts" --send --file /data/sample.txt --address 127.0.0.1:9301 --counter 1 --durationms 0)
  validate_payload "$lang" "$send_json" "send" 1 1 0 0

  recv_json=$(run_container_capture "$lang" "$tag" "recv" "$lang_artifacts" --recv --file /data/recv.bin --address 127.0.0.1:9302 --durationms 100)
  validate_payload "$lang" "$recv_json" "recv" 1 1 0 0

  route_json=$(run_container_capture "$lang" "$tag" "route" "$lang_artifacts" --route --input-address 127.0.0.1:9401 --output-address 127.0.0.1:9402 --durationms 100)
  validate_payload "$lang" "$route_json" "route" 0 0 1 1

done

log "Docker benchmark suite complete for languages: ${selected[*]}"
