#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  cd "$REPO_ROOT"
}

@test "Docker benchmark orchestrator succeeds for python" {
  artifacts_dir="$BATS_TEST_TMPDIR/artifacts"
  run scripts/run/docker-benchmark.sh --language python --artifacts "$artifacts_dir"
  echo "$output"
  [ "$status" -eq 0 ]

  help_file="$artifacts_dir/python/help.stdout"
  version_file="$artifacts_dir/python/version.stdout"
  send_file="$artifacts_dir/python/send.stdout"

  [ -f "$help_file" ]
  grep -Fq "Usage: udptool" "$help_file"

  [ -f "$version_file" ]
  grep -Fq "0.1.0" "$version_file"

  [ -f "$send_file" ]
  grep -Fq "udptool_stub" "$send_file"
}
