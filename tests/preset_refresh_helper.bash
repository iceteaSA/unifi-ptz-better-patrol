#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/good_move_helper.bash"

REFRESH_FAILS=""
REFRESH_MOVED_AT=99999
REFRESH_MOVED_PAN=9000
REFRESH_STEP_AT=0
REFRESH_UNREADABLE=0
REFRESH_UNREADABLE_FROM=1048
REFRESH_UNREADABLE_TO=1065
REFRESH_SLOT0=""

# An unreadable dwell leaves the first position check to the top of the loop.
_refresh_state_definition=$(declare -f api_get_camera_state)
eval "${_refresh_state_definition/api_get_camera_state/_refresh_capped_state}"
api_get_camera_state() {
  if (( REFRESH_UNREADABLE && FIELD_NOW > REFRESH_UNREADABLE_FROM && FIELD_NOW < REFRESH_UNREADABLE_TO )); then return 1; fi
  _refresh_capped_state
}

# The device moves the camera to the preset that is saved now, not to the cached one.
refresh_pan() {
  case "$1" in
    0) REFRESH_PAN=7000 ;;
    4) if (( FIELD_NOW >= REFRESH_MOVED_AT )); then REFRESH_PAN=$REFRESH_MOVED_PAN; else REFRESH_PAN=12000; fi ;;
    *) REFRESH_PAN=17000 ;;
  esac
}

# This stub runs in a command substitution, so it counts reads in a file.
api_get_preset_positions() {
  local -a lines=()
  printf '%s\n' "$FIELD_NOW" >> "$BATS_TEST_TMPDIR/preset-reads"
  mapfile -t lines < "$BATS_TEST_TMPDIR/preset-reads"
  if [[ " $REFRESH_FAILS " == *" ${#lines[@]} "* ]]; then
    printf '[]'
    return
  fi
  refresh_pan 4
  # The later replies omit slot 0 or give it unusable coordinates.
  if [[ -n "$REFRESH_SLOT0" ]] && (( ${#lines[@]} > 1 )); then
    printf '[%s{"slot":4,"pan":%s,"tilt":10000,"zoom":97},{"slot":2,"pan":17000,"tilt":10000,"zoom":97}]' "${REFRESH_SLOT0#omit}" "$REFRESH_PAN"
    return
  fi
  # The text of an equal reply can differ from the cached text.
  local space=""
  (( ${#lines[@]} == 1 )) || space=" "
  printf '[%s{"slot":0,"pan":7000,"tilt":10000,"zoom":97},{"slot":4,"pan":%s,"tilt":10000,"zoom":97},{"slot":2,"pan":17000,"tilt":10000,"zoom":97}]' "$space" "$REFRESH_PAN"
}

REFRESH_AT_SLOT=0
REFRESH_VIEW=7000
api_get_ptz_position() { printf '%s\t10000\t97\n' "$(( REFRESH_VIEW + MOVE_POSITION_OFFSET ))"; }
api_get_ptz_home() { return 1; }

_refresh_post_definition=$(declare -f api_post_with_retry)
eval "${_refresh_post_definition/api_post_with_retry/_refresh_capped_post}"
api_post_with_retry() {
  _refresh_capped_post "$@"
  REFRESH_AT_SLOT=${1##*/}
  refresh_pan "$REFRESH_AT_SLOT"
  REFRESH_VIEW=$REFRESH_PAN
}

_refresh_sleep_definition=$(declare -f sleep)
eval "${_refresh_sleep_definition/sleep/_refresh_field_sleep}"
sleep() {
  _refresh_field_sleep "$@"
  if (( REFRESH_STEP_AT > 0 && FIELD_NOW >= REFRESH_STEP_AT )); then
    FIELD_NOW=$(( FIELD_NOW - 500 ))
    REFRESH_STEP_AT=0 MOVE_END=$(( MOVE_END - 500 ))
  fi
}

refresh_probe() {
  : > "$BATS_TEST_TMPDIR/preset-reads"
  MOVE_END=$1
  ( move_probe '{}' 99999 )
  local -a times=()
  mapfile -t times < "$BATS_TEST_TMPDIR/preset-reads"
  printf '__reads=%s\n' "${times[*]}"
}
