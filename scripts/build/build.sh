#!/usr/bin/env bash

set -euo pipefail

usage() {
	cat <<'EOF'
Usage: build.sh [OPTIONS]

Options:
	--language <name|all>   Limit to specific implementation(s) (comma-separated). Default: all.
	--artifacts <dir>       Directory to store smoke outputs. Default: artifacts/dev-container.
	--no-build              Reuse existing binaries instead of rebuilding.
	--help                  Show this help message and exit.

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

resolve_python_shared_library() {
	local python_bin="$1"
	"$python_bin" - <<'PY'
import sys
import sysconfig
from pathlib import Path

lib_name = sysconfig.get_config_var("LDLIBRARY") or ""
if not lib_name:
	raise SystemExit(1)

candidates = []
lib_dir = sysconfig.get_config_var("LIBDIR") or ""
if lib_dir:
	candidates.append(Path(lib_dir) / lib_name)

exe = Path(sys.executable).resolve()
root = exe.parent.parent
candidates.append(root / "lib" / lib_name)
candidates.append(root / "libs" / lib_name)

for candidate in candidates:
	if candidate.is_file():
		print(candidate)
		break
else:
	raise SystemExit(1)
PY
}

ensure_standalone_python() {
	local install_root="$repo_root/.python-standalone"
	local python_bin="$install_root/bin/python3"
	if [[ -x "$python_bin" ]]; then
		printf '%s\n' "$python_bin"
		return
	fi

	log "[python] Downloading standalone CPython runtime"
	local tmp_dir archive url
	tmp_dir="$(mktemp -d)"
	archive="$tmp_dir/python-standalone.tar.gz"
	if ! url="$(python3 - <<'PY'
import json
import sys
import urllib.request

url = "https://api.github.com/repos/astral-sh/python-build-standalone/releases/latest"
with urllib.request.urlopen(url) as resp:
	data = json.load(resp)
for asset in data.get("assets", []):
	name = asset.get("name") or ""
	if "cpython-3.12" in name and "x86_64-unknown-linux-gnu-install_only.tar.gz" in name:
		print(asset["browser_download_url"])
		sys.exit(0)
raise SystemExit("No x86_64 CPython asset found in python-build-standalone release feed")
PY
)"; then
		rm -rf "$tmp_dir"
		die "[python] Unable to resolve python-build-standalone download URL"
	fi
	curl -fsSL "$url" -o "$archive"
	rm -rf "$install_root"
	mkdir -p "$install_root"
	if ! tar -C "$install_root" --strip-components=1 -xf "$archive"; then
		rm -rf "$tmp_dir" "$install_root"
		die "[python] Failed to extract standalone CPython archive"
	fi
	rm -rf "$tmp_dir"
	printf '%s\n' "$python_bin"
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

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
bin_dir="$repo_root/bin"
java_binary="$bin_dir/udptooljava"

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

supported=(c go rust dotnet python java)
selected=()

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
		if [[ " ${selected[*]} " != *" $candidate "* ]]; then
			selected+=("$candidate")
		fi
	done
fi

artifact_root="${artifacts_arg:-$repo_root/artifacts/dev-container}"
mkdir -p "$bin_dir" "$artifact_root"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

sample_file="$tmp_dir/sample.txt"
recv_placeholder="$tmp_dir/recv.bin"
printf 'hello from udptool smoke test\n' > "$sample_file"
: > "$recv_placeholder"

run_language_command() {
	local lang="$1"
	shift
	case "$lang" in
		c) "$bin_dir/udptoolc" "$@" ;;
		go) "$bin_dir/udptoolgo" "$@" ;;
		rust) "$bin_dir/udptoolrust" "$@" ;;
		dotnet) "$bin_dir/udptooldotnet" "$@" ;;
		python) "$bin_dir/udptoolpython" "$@" ;;
		java) "$java_binary" "$@" ;;
		*) die "Unknown language runtime: $lang" ;;
	esac
}

do_build_c() {
	gcc -std=c17 -Wall -Wextra -O2 -o "$bin_dir/udptoolc" "$repo_root/src/c/udptoolc/main.c"
}

do_build_go() {
	(cd "$repo_root/src/go/udptoolgo" && go build -o "$bin_dir/udptoolgo" .)
}

do_build_rust() {
	(cd "$repo_root/src/rust/udptoolrust" && cargo build --quiet)
	cp "$repo_root/src/rust/udptoolrust/target/debug/udptoolrust" "$bin_dir/udptoolrust"
	chmod +x "$bin_dir/udptoolrust"
}

do_build_dotnet() {
	local publish_dir="$bin_dir/udptooldotnet_publish"
	rm -rf "$publish_dir"
	mkdir -p "$publish_dir"
	dotnet publish \
		"$repo_root/src/dotnet/udptooldotnet/udptooldotnet.csproj" \
		-c Release \
		-r linux-x64 \
		--self-contained true \
		-p:PublishSingleFile=true \
		-p:DebugType=None \
		-p:StripSymbols=true \
		-o "$publish_dir" \
		--nologo
	mv "$publish_dir/udptooldotnet" "$bin_dir/udptooldotnet"
	chmod +x "$bin_dir/udptooldotnet"
	rm -rf "$publish_dir"
}

do_build_python() {
	local src_dir="$repo_root/src/python/udptoolpython"
	local venv_dir="$repo_root/.venv-pyinstaller"
	local pyinstaller_bin="$venv_dir/bin/pyinstaller"
	local python_bin="$venv_dir/bin/python"
	local pip_bin="$venv_dir/bin/pip"
	local bootstrap_python rebuild_venv needs_shared

	bootstrap_python="$(ensure_standalone_python)"
	rebuild_venv=false

	if [[ ! -x "$pyinstaller_bin" ]]; then
		rebuild_venv=true
	else
		needs_shared="$("$python_bin" -c 'import sysconfig; lib = sysconfig.get_config_var("LDLIBRARY") or ""; print(0 if lib.endswith(".so") else 1)' 2>/dev/null || echo 1)"
		if [[ "$needs_shared" != "0" ]]; then
			rebuild_venv=true
		fi
	fi

	if [[ "$rebuild_venv" == true ]]; then
		log "[python] Setting up PyInstaller virtual environment"
		rm -rf "$venv_dir"
		"$bootstrap_python" -m venv "$venv_dir"
		"$python_bin" -m pip install --upgrade pip >/dev/null
		"$pip_bin" install --upgrade pyinstaller >/dev/null
	fi

	local shared_lib
	if ! shared_lib="$(resolve_python_shared_library "$python_bin")"; then
		die "[python] Unable to locate shared library for PyInstaller"
	fi

	rm -rf "$src_dir/build" "$src_dir/dist"
	(
		export PYINSTALLER_LIB_PATH="$shared_lib"
		cd "$src_dir"
		"$python_bin" <<'PY'
import os
import sysconfig
from PyInstaller.__main__ import run as pyinstaller_run

lib_path = os.environ["PYINSTALLER_LIB_PATH"]
lib_dir = os.path.dirname(lib_path)
for key in ("LIBDIR", "LIBPL"):
	sysconfig._CONFIG_VARS[key] = lib_dir

pyinstaller_run(["--clean", "--onefile", "--name", "udptoolpython", "main.py"])
PY
	) >/dev/null
	mv "$src_dir/dist/udptoolpython" "$bin_dir/udptoolpython"
	chmod +x "$bin_dir/udptoolpython"
	rm -rf "$src_dir/build" "$src_dir/dist"
}

do_build_java() {
	local java_src_dir="$repo_root/src/java/udptooljava/src/main/java"
	local main_class="com.example.udptool.Main"
	local tmp_root class_dir jar_path app_image_root payload_dir tarball payload_sha stub_path

	tmp_root="$(mktemp -d)"
	class_dir="$tmp_root/classes"
	mkdir -p "$class_dir"

	local -a java_sources=()
	while IFS= read -r -d '' file; do
		java_sources+=("$file")
	done < <(find "$java_src_dir" -name '*.java' -print0)

	if [[ ${#java_sources[@]} -eq 0 ]]; then
		echo "No Java sources found" >&2
		rm -rf "$tmp_root"
		return 1
	fi

	javac -d "$class_dir" "${java_sources[@]}"

	jar_path="$tmp_root/udptooljava.jar"
	(cd "$class_dir" && jar --create --file "$jar_path" --main-class "$main_class" .)
	install -Dm644 "$jar_path" "$bin_dir/udptooljava.jar"

	input_dir="$tmp_root/input"
	mkdir -p "$input_dir"
	cp "$jar_path" "$input_dir/"

	app_image_root="$tmp_root/app-image"
	mkdir -p "$app_image_root"
	jpackage \
		--type app-image \
		--name udptooljava \
		--input "$input_dir" \
		--main-jar "$(basename "$jar_path")" \
		--main-class "$main_class" \
		--dest "$app_image_root"

	payload_dir="$app_image_root/udptooljava"
	if [[ ! -d "$payload_dir" ]]; then
		echo "jpackage output not found" >&2
		rm -rf "$tmp_root"
		return 1
	fi

	tarball="$tmp_root/udptooljava-app.tar.gz"
	tar -C "$app_image_root" -czf "$tarball" udptooljava
	payload_sha="$(sha256sum "$tarball" | awk '{print $1}')"

	stub_path="$java_binary"
	cat > "$stub_path" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail

APP_NAME="udptooljava"
PAYLOAD_SHA="__PAYLOAD_SHA__"
CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}"
APP_HOME="${CACHE_ROOT}/${APP_NAME}-${PAYLOAD_SHA}"

extract_payload() {
	local dest="$1"
	local marker_line
	marker_line=$(awk '/^__PAYLOAD_BELOW__/ {print NR + 1; exit}' "$0")
	tail -n +"${marker_line}" "$0" | tar -xz -C "$dest"
}

if [[ ! -d "$APP_HOME" ]]; then
	tmp_dir="${APP_HOME}.tmp"
	rm -rf "$tmp_dir"
	mkdir -p "$tmp_dir"
	extract_payload "$tmp_dir"
	mv "$tmp_dir/udptooljava" "$APP_HOME"
	rm -rf "$tmp_dir"
fi

exec "$APP_HOME/bin/udptooljava" "$@"
exit $?
__PAYLOAD_BELOW__
STUB

	python3 - "$stub_path" "$payload_sha" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
data = path.read_text()
path.write_text(data.replace("__PAYLOAD_SHA__", sys.argv[2]))
PY

	cat "$tarball" >> "$stub_path"
	chmod +x "$stub_path"
	rm -rf "$tmp_root"
}

build_language() {
	local lang="$1"
	local log_file="$2"
	case "$lang" in
		c) do_build_c >"$log_file" 2>&1 ;;
		go) do_build_go >"$log_file" 2>&1 ;;
		rust) do_build_rust >"$log_file" 2>&1 ;;
		dotnet) do_build_dotnet >"$log_file" 2>&1 ;;
		python) do_build_python >"$log_file" 2>&1 ;;
		java) do_build_java >"$log_file" 2>&1 ;;
		*) die "Unsupported language: $lang" ;;
	esac
}

verify_language_ready() {
	local lang="$1"
	case "$lang" in
		c) [[ -x "$bin_dir/udptoolc" ]] || die "Missing C binary. Run without --no-build." ;;
		go) [[ -x "$bin_dir/udptoolgo" ]] || die "Missing Go binary. Run without --no-build." ;;
		rust) [[ -x "$bin_dir/udptoolrust" ]] || die "Missing Rust binary. Run without --no-build." ;;
		dotnet) [[ -x "$bin_dir/udptooldotnet" ]] || die "Missing .NET binary. Run without --no-build." ;;
		python) [[ -x "$bin_dir/udptoolpython" ]] || die "Missing Python binary. Run without --no-build." ;;
		java) [[ -x "$java_binary" ]] || die "Missing Java binary. Run without --no-build." ;;
		*) die "Unsupported language: $lang" ;;
	esac
}

run_capture() {
	local lang="$1"
	local artifact_dir="$2"
	local name="$3"
	local extension="$4"
	shift 4
	local stdout_file="$artifact_dir/${name}${extension}"
	local stderr_file="$artifact_dir/${name}.stderr"
	if ! run_language_command "$lang" "$@" >"$stdout_file" 2>"$stderr_file"; then
		die "[$lang] ${name} invocation failed. See ${stderr_file}."
	fi
	printf '%s\n' "$stdout_file"
}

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
	local require_file="$4"
	local require_address="$5"
	local require_input="$6"
	local require_output="$7"
	python3 - "$lang" "$json_path" "$mode" "$require_file" "$require_address" "$require_input" "$require_output" <<'PY'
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

for lang in "${selected[@]}"; do
	lang_artifacts="$artifact_root/$lang"
	mkdir -p "$lang_artifacts"
	local_build_log="$lang_artifacts/build.log"

	if [[ "$no_build" == false ]]; then
		log "[$lang] Building implementation"
		if ! build_language "$lang" "$local_build_log"; then
			die "[$lang] Build failed. See $local_build_log"
		fi
	else
		log "[$lang] Skipping build (--no-build enabled)"
	fi

	verify_language_ready "$lang"
	log "[$lang] Checking build"

	help_file=$(run_capture "$lang" "$lang_artifacts" "help" ".stdout" --help)
	assert_contains "$help_file" "Usage: udptool" "[$lang] Help output missing usage header"

	version_file=$(run_capture "$lang" "$lang_artifacts" "version" ".stdout" --version)
	assert_contains "$version_file" "0.1.0" "[$lang] Version output missing 0.1.0"

	send_file=$(run_capture "$lang" "$lang_artifacts" "send" ".json" --send --file "$sample_file" --address 127.0.0.1:9101 --counter 1 --durationms 0)
	validate_payload "$lang" "$send_file" "send" 1 1 0 0

	recv_file=$(run_capture "$lang" "$lang_artifacts" "recv" ".json" --recv --file "$recv_placeholder" --address 127.0.0.1:9102 --durationms 100)
	validate_payload "$lang" "$recv_file" "recv" 1 1 0 0

	route_file=$(run_capture "$lang" "$lang_artifacts" "route" ".json" --route --input-address 127.0.0.1:9201 --output-address 127.0.0.1:9202 --durationms 100)
	validate_payload "$lang" "$route_file" "route" 0 0 1 1

done

log "Udptool suite completed for languages: ${selected[*]}"
