#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  cd "$REPO_ROOT"
}

@test "Dev container smoke orchestrator succeeds" {
  artifacts_dir="$BATS_TEST_TMPDIR/artifacts"
  run scripts/run/dev-container-smoke.sh --language all --artifacts "$artifacts_dir"
  echo "$output"
  [ "$status" -eq 0 ]

  for lang in c go rust dotnet python java; do
    help_file="$artifacts_dir/$lang/help.stdout"
    version_file="$artifacts_dir/$lang/version.stdout"

    [ -f "$help_file" ]
    grep -Fq "Usage: udptool" "$help_file"

    [ -f "$version_file" ]
    grep -Fq "0.1.0" "$version_file"

    for step in send recv route; do
      payload="$artifacts_dir/$lang/${step}.json"
      [ -f "$payload" ]
      grep -Fq "udptool_stub" "$payload"
    done
  done
}
