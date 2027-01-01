#!/usr/bin/env bats

load field_test_helper

setup() {
  _LOG_LEVEL=3
  FIELD_DISCOVERY='{"presets":[{"slot":0},{"slot":1},{"slot":2},{"slot":3}]}'
  CLOCK_START='2026-08-14 06:29:56 UTC'
  local schedule_definition
  schedule_definition=$(source "$BATS_TEST_DIRNAME/../patrol.sh" && declare -f is_within_schedule)
  eval "$schedule_definition"
  date() { order_test_date "$@"; }
  printf() {
    if [[ "${1:-}" == -v && "${3:-}" == '%(%H:%M %u)T' && "${4:-}" == -1 ]]; then
      local clock_epoch; clock_epoch=$(command date -d "$CLOCK_START" +%s)
      TZ=UTC builtin printf -v "$2" "$3" "$((clock_epoch + FIELD_NOW - 1000))"
    else
      builtin printf "$@"
    fi
  }
}

order_test_date() {
  if [[ "$*" == '+%s' ]]; then
    printf '%s\n' "$FIELD_NOW"
    return
  fi
  local epoch; epoch=$(command date -d "$CLOCK_START" +%s)
  if [[ "$1" == -d || "$1" == -v-1d ]]; then
    epoch=$((epoch - 86400))
    shift
    if [[ "$1" == yesterday ]]; then shift; fi
  fi
  LC_ALL=C TZ=UTC command date -d "@$((epoch + FIELD_NOW - 1000))" "$@"
}

order_trace() {
  local line
  while IFS= read -r line; do
    case "$line" in
      __goto=*|*'Patrol order changed'*|*'Outside schedule window'*|*'Schedule window active'*|*'Activity hold ended'*) printf '%s\n' "$line" ;;
    esac
  done <<< "$output"
}

@test "an order starts after the current dwell and the first match supplies the path and dwell" {
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":10,"preset_dwell_seconds":{"0":8},"preset_orders":[
    {"name":"day","start":"06:30","end":"18:30","preset_slots":[3,2,1],"dwell_seconds":4,"preset_dwell_seconds":{"3":6},"path_mode":"pingpong"},
    {"name":"later match","start":"06:30","end":"19:00","preset_slots":[0,2]}]}' 6
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '__goto=0 now=1000
[Overwatch] info: Patrol order changed to day (3,2,1,2)
__goto=3 now=1008
__goto=2 now=1014
__goto=1 now=1018
__goto=2 now=1022
__goto=3 now=1026' ]
}

@test "an overnight order uses the start day and ends at the exclusive end minute" {
  CLOCK_START='2026-08-15 06:29:56 UTC'
  local config='{"preset_slots":[0,1],"dwell_seconds":4,"preset_orders":[
    {"start":"18:30","end":"06:30","days":["Fri"],"preset_slots":[2,3]}]}'
  run field_probe "$config" 3
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '[Overwatch] info: Patrol order changed to 18:30-06:30 (2,3)
__goto=2 now=1000
[Overwatch] info: Patrol order changed to normal (0,1)
__goto=0 now=1004
__goto=1 now=1008' ]
  CLOCK_START='2026-08-15 18:30:00 UTC'
  run field_probe "$config" 2
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '__goto=0 now=1000
__goto=1 now=1004' ]
}

@test "invalid order windows warn once each and leave the normal order in use" {
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":4,"preset_orders":[
    {"start":"6:00","end":"18:30","preset_slots":[2,3]},
    {"start":"06:00","end":"18:30","preset_slots":[]},
    {"start":"06:00","end":"18:30","preset_slots":[2,99]},
    {"start":"06:00","end":"18:75","preset_slots":[2,3]}]}' 3
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '__goto=0 now=1000
__goto=1 now=1004
__goto=0 now=1008' ]
  local warnings=() line
  for line in "${lines[@]}"; do
    if [[ "$line" == *'warn: Invalid preset_orders'* ]]; then warnings+=("$line"); fi
  done
  [ "$(printf '%s\n' "${warnings[@]}")" = '[Overwatch] warn: Invalid preset_orders window 1: expected start and end in HH:MM; ignoring
[Overwatch] warn: Invalid preset_orders window 2: preset_slots must be a non-empty array; ignoring
[Overwatch] warn: Invalid preset_orders window 3: unknown preset slot 99; ignoring
[Overwatch] warn: Invalid preset_orders window 4: expected start and end in HH:MM; ignoring' ]
}

@test "the schedule pause defers a matching order until patrol resumes" {
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":2,"schedule":{"start":"06:30","end":"19:00"},"preset_orders":[
    {"name":"day","start":"06:00","end":"18:30","preset_slots":[2,3]}]}' 2
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '[Overwatch] info: Outside schedule window (06:30-19:00) — pausing patrol
[Overwatch] info: Schedule window active (06:30-19:00) — resuming patrol
[Overwatch] info: Patrol order changed to day (2,3)
__goto=2 now=1060
__goto=3 now=1062' ]
}

@test "an empty order list produces the same bytes as no order list" {
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":4}' 3
  [ "$status" -eq 0 ]
  local normal=$output
  [ "$(order_trace)" = '__goto=0 now=1000
__goto=1 now=1004
__goto=0 now=1008' ]
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":4,"preset_orders":[]}' 3
  [ "$status" -eq 0 ]
  [ "$output" = "$normal" ]
}

@test "the exact start minute selects the order and preserves repeated slots" {
  CLOCK_START='2026-08-14 06:30:00 UTC'
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":4,"preset_dwell_seconds":{"1":9},"preset_orders":[
    {"start":"06:30","end":"18:30","days":["fri"],"preset_slots":[1.0,1,3],"dwell_seconds":2.0}]}' 4
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '[Overwatch] info: Patrol order changed to 06:30-18:30 (1,1,3)
__goto=1 now=1000
__goto=1 now=1002
__goto=3 now=1004
__goto=1 now=1006' ]
}

@test "an overnight order with no day filter ends at the exclusive end minute" {
  CLOCK_START='2026-08-15 06:29:56 UTC'
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":4,"preset_orders":[
    {"start":"18:30","end":"06:30","preset_slots":[2,3]}]}' 2
  [ "$status" -eq 0 ]
  [ "$(order_trace)" = '[Overwatch] info: Patrol order changed to 18:30-06:30 (2,3)
__goto=2 now=1000
[Overwatch] info: Patrol order changed to normal (0,1)
__goto=0 now=1004' ]
}

@test "an order does not take over after a hold that outlasts the schedule" {
  CLOCK_START='2026-08-14 06:29:57 UTC'
  HOME_CAMERA_STATES=(
    '{"id":"cam-1","state":"CONNECTED","isSmartDetected":true}'
    '{"id":"cam-1","state":"CONNECTED","isSmartDetected":false}'
  )
  api_get() {
    [[ "$1" == /cameras/cam-1 ]] || return 1
    _LAST_HTTP_CODE=200
    _LAST_CURL_RC=0
    _LAST_BODY=${HOME_CAMERA_STATES[1]}
  }
  run field_probe '{"preset_slots":[0,1],"dwell_seconds":4,"schedule":{"start":"06:00","end":"06:30"},"preset_orders":[
    {"start":"06:30","end":"18:30","preset_slots":[2,3]}]}' 1
  [ "$(order_trace)" = '[Overwatch] info: Activity hold ended after 5s (tracking 0s, smart 5s, motion 0s)
[Overwatch] info: Outside schedule window (06:00-06:30) — pausing patrol' ]
  [ "$status" -eq 99 ]
}
