#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/field_test_helper.bash"

RETRY_FAILS=1
RETRY_PAUSE_UNTIL=0
RETRY_STEP_AT=0
RETRY_CLOSE_AT=99999
RETRY_END=1300

printf() {
  if [[ "${1:-}" == -v && "${3:-}" == '%(%s)T' ]]; then
    builtin printf -v "$2" '%s' "$FIELD_NOW"
  else
    # shellcheck disable=SC2059 # Preserve the caller's format in this time stub.
    builtin printf "$@"
  fi
}

# This stub runs in a command substitution, so it counts requests in a file.
api_patch() {
  local -a lines=()
  printf '%s\n' "$FIELD_NOW" >> "$BATS_TEST_TMPDIR/patches"
  mapfile -t lines < "$BATS_TEST_TMPDIR/patches"
  if (( ${#lines[@]} <= RETRY_FAILS )); then printf 503; else printf 200; fi
}

is_within_schedule() { (( FIELD_NOW >= RETRY_PAUSE_UNTIL && FIELD_NOW < RETRY_CLOSE_AT )); }

sleep() {
  FIELD_NOW=$(( FIELD_NOW + $1 ))
  if (( RETRY_STEP_AT > 0 && FIELD_NOW >= RETRY_STEP_AT )); then
    FIELD_NOW=$(( FIELD_NOW - 500 ))
    RETRY_STEP_AT=0 RETRY_END=$(( RETRY_END - 500 ))
  fi
  if (( FIELD_NOW >= RETRY_END )); then
    printf '__end tracking_enabled=%s\n' "$tracking_enabled"
    exit 0
  fi
}

# Prints each PATCH time in the output, on one line.
tracking_retry_probe() {
  : > "$BATS_TEST_TMPDIR/patches"
  ( field_probe "$1" 99 )
  local -a times=()
  mapfile -t times < "$BATS_TEST_TMPDIR/patches"
  printf '__patches=%s\n' "${times[*]}"
}

RETRY_SMART_UNTIL=0

retry_state() {
  _CACHED_CAM_STATE='{"id":"cam-1","state":"CONNECTED"}'
  if (( FIELD_NOW < RETRY_SMART_UNTIL )); then
    _CACHED_CAM_STATE='{"id":"cam-1","state":"CONNECTED","isSmartDetected":true}'
  fi
}
api_get_camera_state() { retry_state; }
api_get_with_retry() {
  retry_state
  _LAST_BODY=$_CACHED_CAM_STATE
}
