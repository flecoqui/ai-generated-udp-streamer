#!/usr/bin/env bash

set -euo pipefail

usage() {
	cat <<'EOF'
Usage: build-docker.sh [OPTIONS]

Options:
  --language <name|all>   Comma-separated list of implementations to build (default: all).
  --tag-prefix <prefix>   Prefix for docker image tags (default: udptool).
  --no-build              Reuse existing binaries instead of invoking build.sh.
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
build_script="$repo_root/scripts/build/build.sh"

tag_prefix="udptool"
language_arg="all"
no_build=false

while [[ $# -gt 0 ]]; do
	case "$1" in
		--language)
			shift || die "--language requires a value"
			[[ -n "${1:-}" ]] || die "--language requires a value"
			language_arg="$1"
			;;
		--tag-prefix)
			shift || die "--tag-prefix requires a value"
			[[ -n "${1:-}" ]] || die "--tag-prefix requires a value"
			tag_prefix="$1"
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

join_by() {
	local IFS="$1"; shift
	echo "$*"
}

lang_binary_path() {
	local lang="$1"
	case "$lang" in
		c) echo "$bin_dir/udptoolc" ;;
		go) echo "$bin_dir/udptoolgo" ;;
		rust) echo "$bin_dir/udptoolrust" ;;
		dotnet) echo "$bin_dir/udptooldotnet" ;;
		python) echo "$bin_dir/udptoolpython" ;;
		java) echo "$bin_dir/udptooljava" ;;
		*) return 1 ;;
	esac
}

build_context_for_lang() {
	local lang="$1"
	local binary="$2"
	local context="$3"

	cp "$binary" "$context/udptool"

	if [[ "$lang" == "dotnet" ]]; then
		cat >"$context/Dockerfile" <<'EOF'
FROM debian:12-slim
RUN apt-get update \
 	&& apt-get install -y --no-install-recommends bash ca-certificates libstdc++6 libicu72 \
 	&& rm -rf /var/lib/apt/lists/*
COPY udptool /usr/local/bin/udptool
RUN chmod +x /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
EOF
	else
		cat >"$context/Dockerfile" <<'EOF'
FROM debian:12-slim
RUN apt-get update \
 	&& apt-get install -y --no-install-recommends bash ca-certificates libstdc++6 \
 	&& rm -rf /var/lib/apt/lists/*
COPY udptool /usr/local/bin/udptool
RUN chmod +x /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
EOF
	fi
}

if [[ "$no_build" == false ]]; then
	comma_langs="$(join_by ',' "${selected[@]}")"
	log "Building binaries via build.sh for: $comma_langs"
	"$build_script" --language "$comma_langs" >/dev/null
else
	log "Skipping binary build (--no-build set)"
fi

for lang in "${selected[@]}"; do
	binary_path="$(lang_binary_path "$lang")" || die "Unknown language: $lang"
	[[ -x "$binary_path" ]] || die "Missing binary for $lang at $binary_path. Run without --no-build."

	context_dir="$(mktemp -d)"
	build_context_for_lang "$lang" "$binary_path" "$context_dir"

	tag="$tag_prefix-$lang:latest"
	log "[$lang] Building Docker image $tag"
	if ! docker build -q -t "$tag" "$context_dir" >/dev/null; then
		rm -rf "$context_dir"
		die "[$lang] docker build failed"
	fi
	rm -rf "$context_dir"
	docker image inspect "$tag" >/dev/null 2>&1 && log "[$lang] Built image $tag"
	done

log "Docker images built: ${selected[*]}"
