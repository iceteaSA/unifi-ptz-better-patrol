#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/test_helper.bash"

OFFLINE_WALL=1000
OFFLINE_LOG=""

printf() {
  if [[ "$#" == 4 && "$1" == -v && "$3" == '%(%s)T' && "$4" == -1 ]]; then
    builtin printf -v "$2" '%s' "$OFFLINE_WALL"
  else
    # shellcheck disable=SC2059 # Preserve the caller's format in this time stub.
    builtin printf "$@"
  fi
}

date() { builtin printf '%s\n' "$OFFLINE_WALL"; }

# Arguments: the uptime and, if it is different, the wall time.
offline_at() {
  OFFLINE_WALL=${2:-$1}
  builtin printf '%s.42 900.10\n' "$1" > "$UPTIME_FILE"
}

# Poll in the current shell, as patrol_camera does, so that the globals persist.
# Checks the return code and each global of a poll that is not CONNECTED.
offline_poll() {
  local state=$1 rc=0
  _LAST_SMART_ACTIVE=1 _LAST_TRACKING_ACTIVE=0 _LAST_SMART_INFERRED=1 _LAST_ACTIVITY_KNOWN=1 _LAST_CAM_NAME=old
  is_tracking cam-1 60 0 0 "{\"id\":\"cam-1\",\"name\":\"West\",\"state\":\"$state\",\"isSmartDetected\":true}" >> "$OFFLINE_LOG" || rc=$?
  OFFLINE_RESULT="$rc $_LAST_SMART_ACTIVE $_LAST_TRACKING_ACTIVE $_LAST_SMART_INFERRED $_LAST_ACTIVITY_KNOWN $_LAST_CAM_NAME"
  if [[ "$state" == CONNECTED ]]; then
    [[ "$OFFLINE_RESULT" == '0 1 0 1 1 West' ]]
  else
    [[ "$OFFLINE_RESULT" == '0 0 1 0 0 West' ]]
  fi
}

# Run a real patrol hold of 600 seconds. Its virtual sleep also moves the uptime.
offline_hold_probe() {
  # shellcheck source=/dev/null
  source "$BATS_TEST_DIRNAME/stale_smart_helper.bash"
  local definition
  definition=$(declare -f sleep)
  eval "offline_field_$definition"
  sleep() {
    offline_field_sleep "$@"
    offline_at "$FIELD_NOW"
  }
  stale_hold_probe 0 600 unknown 0
}
