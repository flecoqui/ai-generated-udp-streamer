#!/usr/bin/env bash
# Orchestrate Kubernetes-based smoke benchmarks for udptool implementations.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: k8s-benchmark.sh [OPTIONS]

Options:
  --language <name|all>   Comma-separated implementations to test (default: all).
  --namespace <value>     Kubernetes namespace to use (default: udptool-benchmark).
  --artifacts <dir>       Directory for collected logs (default: artifacts/k8s).
  --help                  Show this message and exit.

Environment:
  Set K8S_IMAGE_<LANGUAGE> variables (e.g. K8S_IMAGE_C, K8S_IMAGE_GO) to reference
  published container images that contain the udptool binaries.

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

render_template() {
  local template="$1"
  shift || true
  python3 - "$template" "$@" <<'PY'
import pathlib
import sys
path = pathlib.Path(sys.argv[1])
content = path.read_text()
for item in sys.argv[2:]:
    key, value = item.split("=", 1)
    content = content.replace(f"__{key}__", value)
sys.stdout.write(content)
PY
}

is_supported_language() {
  local candidate="$1"
  local supported=(c go rust dotnet python java)
  for lang in "${supported[@]}"; do
    if [[ "$lang" == "$candidate" ]]; then
      return 0
    fi
  done
  return 1
}

uppercase_key() {
  local value="$1"
  value="${value//-/_}"
  echo "${value^^}"
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
env_file="$repo_root/scripts/run/k8s-benchmark.env"
if [[ -f "$env_file" ]]; then
  # shellcheck disable=SC1090
  source "$env_file"
fi

language_arg="all"
namespace="udptool-benchmark"
artifacts_arg=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --language)
      shift || die "--language requires a value"
      [[ -n "${1:-}" ]] || die "--language requires a value"
      language_arg="$1"
      ;;
    --namespace)
      shift || die "--namespace requires a value"
      [[ -n "${1:-}" ]] || die "--namespace requires a value"
      namespace="$1"
      ;;
    --artifacts)
      shift || die "--artifacts requires a value"
      [[ -n "${1:-}" ]] || die "--artifacts requires a value"
      artifacts_arg="$1"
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

command -v kubectl >/dev/null 2>&1 || die "kubectl CLI not found"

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
      *" $candidate "*) ;;
      *) selected+=("$candidate") ;;
    esac
  done
fi

artifact_root="${artifacts_arg:-$repo_root/artifacts/k8s}"
mkdir -p "$artifact_root"

if ! kubectl get namespace "$namespace" >/dev/null 2>&1; then
  log "Creating namespace $namespace"
  kubectl create namespace "$namespace" >/dev/null
fi

log "Ensuring benchmark config map in namespace $namespace"
render_template "$repo_root/k8s/config/benchmark-configmap.yaml" \
  "NAMESPACE=$namespace" | kubectl apply -f - >/dev/null

declare -A images
for lang in "${selected[@]}"; do
  upper="$(uppercase_key "$lang")"
  image_var="K8S_IMAGE_${upper}"
  image="${!image_var:-}"
  [[ -n "$image" ]] || die "Set ${image_var} to the container image for ${lang}"
  images[$lang]="$image"
done

JOB_TIMEOUT="${K8S_BENCHMARK_TIMEOUT:-180}"
SCENARIOS=(help version send recv route)

assert_contains() {
  local file="$1"
  local needle="$2"
  local message="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    die "$message (file: $file)"
  fi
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

run_job() {
  local lang="$1"
  local mode="$2"
  local template_path="$3"
  local image="$4"
  local lang_artifacts="$5"

  local manifest
  manifest="$(render_template "$template_path" "NAMESPACE=$namespace" "IMAGE=$image" "MODE=$mode")"

  local job_name
  job_name="$(printf '%s' "$manifest" | kubectl create -f - -o jsonpath='{.metadata.name}' 2>/dev/null)"
  [[ -n "$job_name" ]] || die "[$lang] Failed to create job for mode ${mode}"

  if ! kubectl wait --namespace "$namespace" --for=condition=complete "job/${job_name}" --timeout="${JOB_TIMEOUT}s" >/dev/null 2>&1; then
    kubectl logs "job/${job_name}" -n "$namespace" || true
    kubectl describe "job/${job_name}" -n "$namespace" >&2 || true
    kubectl delete "job/${job_name}" -n "$namespace" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    die "[$lang] Job ${job_name} failed for mode ${mode}"
  fi

  local extension
  case "$mode" in
    help|version) extension="stdout" ;;
    *) extension="json" ;;
  esac
  local output_path="$lang_artifacts/${mode}.${extension}"
  if ! kubectl logs "job/${job_name}" -n "$namespace" >"$output_path"; then
    kubectl delete "job/${job_name}" -n "$namespace" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    die "[$lang] Failed to capture logs for job ${job_name}"
  fi

  kubectl delete "job/${job_name}" -n "$namespace" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  printf '%s' "$output_path"
}

for lang in "${selected[@]}"; do
  local_artifacts="$artifact_root/$lang"
  mkdir -p "$local_artifacts"
  template="$repo_root/k8s/jobs/udptool-${lang}.yaml"
  [[ -f "$template" ]] || die "[$lang] Missing job template at $template"
  image="${images[$lang]}"

  log "[$lang] Executing Kubernetes benchmarks"

  help_file="$(run_job "$lang" help "$template" "$image" "$local_artifacts")"
  assert_contains "$help_file" "Usage: udptool" "[$lang] Help output missing signature"

  version_file="$(run_job "$lang" version "$template" "$image" "$local_artifacts")"
  assert_contains "$version_file" "0.1.0" "[$lang] Version output missing 0.1.0"

  send_file="$(run_job "$lang" send "$template" "$image" "$local_artifacts")"
  validate_payload "$lang" "$send_file" "send" 1 1 0 0

  recv_file="$(run_job "$lang" recv "$template" "$image" "$local_artifacts")"
  validate_payload "$lang" "$recv_file" "recv" 1 1 0 0

  route_file="$(run_job "$lang" route "$template" "$image" "$local_artifacts")"
  validate_payload "$lang" "$route_file" "route" 0 0 1 1

done

log "Kubernetes benchmark suite complete for languages: ${selected[*]}"
