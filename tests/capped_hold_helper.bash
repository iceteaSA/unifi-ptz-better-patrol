#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/field_test_helper.bash"

CAPPED_REASON=motion
CAPPED_AT=""
CAPPED_UNTIL=99999
CAPPED_CURRENT=none

# Activity depends on the view: it is on only at the slot in CAPPED_AT.
capped_state() {
  _CACHED_CAM_STATE='{"id":"cam-1","state":"CONNECTED"}'
  if [[ " $CAPPED_AT " == *" $CAPPED_CURRENT "* ]] && (( FIELD_NOW < CAPPED_UNTIL )); then
    case "$CAPPED_REASON" in
      motion) _CACHED_CAM_STATE='{"id":"cam-1","state":"CONNECTED","isMotionDetected":true}' ;;
      smart) _CACHED_CAM_STATE='{"id":"cam-1","state":"CONNECTED","isSmartDetected":true}' ;;
    esac
  fi
}

api_get_camera_state() { capped_state; }
api_get_with_retry() {
  capped_state
  _LAST_BODY=$_CACHED_CAM_STATE
}
api_get_ptz_position() { printf '%s\t%s\t%s\n' -1 -1 -1; }

sleep() {
  FIELD_NOW=$(( FIELD_NOW + $1 ))
  (( FIELD_NOW < 1400 )) || exit 99
}

_capped_post_definition=$(declare -f api_post_with_retry)
eval "${_capped_post_definition/api_post_with_retry/_capped_field_post}"
api_post_with_retry() {
  _capped_field_post "$@"
  [[ "$_LAST_HTTP_CODE" != 200 ]] || CAPPED_CURRENT=${1##*/}
}

capped_probe() {
  local extra=$1
  field_probe "$(jq -nc --argjson extra "$extra" '
    {dwell_seconds: 6, ptz_settle_seconds: 0, motion_hold_seconds: 1, max_tracking_wait: 10, max_smart_wait: 10} + $extra
  ')" "$2"
}

capped_gotos() {
  local line gotos=""
  while IFS= read -r line; do
    [[ "$line" == __goto=* ]] || continue
    line=${line#__goto=}
    gotos+=" ${line%% *}"
  done <<< "$output"
  printf '%s' "$gotos"
}
