#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/test_helper.bash"

# Arguments: top-level config fields as JSON, then VAR=value for supervisor-env.
supervisor_probe() {
  local config=$1
  shift
  export SUP_DIR="$BATS_TEST_TMPDIR/supervisor"
  rm -rf "$SUP_DIR"
  mkdir -p "$SUP_DIR"
  printf '1000\n' > "$SUP_DIR/now"
  : > "$SUP_DIR/trace"
  jq -n --argjson extra "$config" '
    {nvr_address: "https://nvr.invalid", username: "u", password: "p", defaults: {}} + $extra
  ' > "$SUP_DIR/config.json"
  env LOGIN_LIMIT_DIR="$SUP_DIR/run" UPTIME_FILE="$SUP_DIR/now" "$@" CONFIG_FILE="$SUP_DIR/config.json" BASH_ENV="$BATS_TEST_DIRNAME/fixtures/supervisor-env" \
    bash "$BATS_TEST_DIRNAME/../ptz-patrol.sh"
}

supervisor_trace() { printf '%s' "$(< "$BATS_TEST_TMPDIR/supervisor/trace")"; }
