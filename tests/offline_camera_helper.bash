#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/test_helper.bash"

OFFLINE_NOW=1000
OFFLINE_LOG=""

printf() {
  if [[ "$#" == 4 && "$1" == -v && "$3" == '%(%s)T' && "$4" == -1 ]]; then
    builtin printf -v "$2" '%s' "$OFFLINE_NOW"
  else
    # shellcheck disable=SC2059 # Preserve the caller's format in this time stub.
    builtin printf "$@"
  fi
}

date() { builtin printf '%s\n' "$OFFLINE_NOW"; }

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
