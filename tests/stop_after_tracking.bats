#!/usr/bin/env bats

load supervisor_helper
load lease_helper

setup() { lease_setup; }

DISABLE='{"smartDetectSettings":{"autoTrackingObjectTypes":[]}}'
STOP='{"type":"continuous","payload":{"x":0,"y":0,"z":0}}'
PAUSE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"dynamic_auto_tracking":true,"schedule":{"start":"01:00","end":"02:00","home_on_pause":true}}'

# The replies to the disable request and to the stop. 000 is a timeout.
DISABLE_CODE=200
MOVE_CODE=200
LEASE_ON_DISABLE=0
eval "$(declare -f curl | sed '1s/^curl/answer_curl/')"
curl() {
  local code=""
  case "$*" in
    *'"autoTrackingObjectTypes":[]'*)
      code=$DISABLE_CODE
      if (( LEASE_ON_DISABLE )); then
        mkdir -p "$LEASE_DIR"
        printf 'seq=7 expires=1040000 owner=tracker\n' > "$LEASE_DIR/$CAM"
        printf '7\n' > "$LEASE_DIR/$CAM.seq"
      fi ;;
    */move*) code=$MOVE_CODE ;;
  esac
  if [[ -z "$code" ]]; then answer_curl "$@"; return; fi
  answer_curl "$@" > /dev/null
  printf '%s' "$code"
  [[ "$code" != 000 ]] || return 28
}

# The schedule window ends at uptime 1020. A poll finds the end some seconds later.
pause_patrol() {
  LEASE_CONFIG=$PAUSE_CONFIG LEASE_LIMIT=${1:-1035}
  is_within_schedule() { lease_up; (( LEASE_UP < 1020 )); }
  run lease_patrol
  [ "$status" -eq 0 ]
}
# The requests after the window end, without their times.
pause_writes() { writes_between 1020 9999 | cut -d' ' -f2-; }

# Arguments: the VAR=value settings of the fixture.
stop_service() {
  run supervisor_probe '{"rediscovery_interval_seconds":1,"defaults":{"dynamic_auto_tracking":true,"home_on_shutdown":true}}' \
    SUP_TRACE_WRITES=1 SUP_STOP_ON='main-sleep 1' "$@"
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Shutdown complete'
}
# The disable, stop and home requests of the service.
stop_writes() { grep -E '^(move |goto -1|patch [^ ]+ .*Types":\[\])' <<< "$(supervisor_trace)" || true; }

@test "a schedule pause turns tracking off, then stops the camera, then sends it home" {
  pause_patrol
  [ "$(pause_writes)" = "PATCH $CAM $DISABLE
POST $CAM/move $STOP
POST $CAM/ptz/goto/-1" ]
  # All three have the same time, so patrol did not wait between them.
  [ "$(writes_between 1020 9999 | cut -d' ' -f1 | sort -u | wc -l)" -eq 1 ]
  assert_contains "$output" '[Eye] info: Camera stop sent after auto-tracking was turned off (HTTP 200)'
  assert_contains "$output" '[Eye] info: Sent to home position'
}

@test "a schedule pause stops the camera also when the disable request fails or times out" {
  local code
  for code in 503 000; do
    lease_setup
    DISABLE_CODE=$code
    pause_patrol
    [ "$(pause_writes)" = "PATCH $CAM $DISABLE
POST $CAM/move $STOP
POST $CAM/ptz/goto/-1" ]
    assert_contains "$output" "[Eye] warn: Failed to set auto-tracking (HTTP $code)"
    assert_contains "$output" '[Eye] info: Camera stop sent after auto-tracking was turned off (HTTP 200)'
  done
}

@test "a stop that fails gives one warning and no second request" {
  local code
  for code in 404 000; do
    lease_setup
    MOVE_CODE=$code
    pause_patrol
    [ "$(count_lines "$(pause_writes)" "/move ")" -eq 1 ]
    assert_contains "$(pause_writes)" "POST $CAM/ptz/goto/-1"
    [ "$(count_lines "$output" "[Eye] warn: Camera stop failed after auto-tracking was turned off (HTTP $code)")" -eq 1 ]
    assert_not_contains "$output" 'Camera stop sent'
  done
}

@test "a lease that starts during the disable request prevents the stop and delays the home goto" {
  LEASE_ON_DISABLE=1
  pause_patrol 1060
  assert_not_contains "$(writes)" '/move'
  [ "$(pause_writes)" = "PATCH $CAM $DISABLE
POST $CAM/ptz/goto/-1" ]
  [ -z "$(writes_between 1030 1039)" ]
  assert_contains "$output" '[Eye] info: a lease is valid — camera stop not sent'
  assert_not_contains "$output" 'Camera stop sent'
}

@test "a disable request that a lease refuses gives no stop and no stop log" {
  _LEASE_SEEN=0
  lease_ssh "acquire $CAM 10 tracker"
  run set_auto_tracking "$CAM" Eye '[]' disabled
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ -z "$(writes)" ]
}

@test "an enable request sends no stop" {
  _LEASE_SEEN=0
  run set_auto_tracking "$CAM" Eye '["person"]' enabled
  [ "$status" -eq 0 ]
  [ "$(writes)" = "1000 PATCH $CAM {\"smartDetectSettings\":{\"autoTrackingObjectTypes\":[\"person\"]}}" ]
}

@test "the stop is a command of patrol, so its move value is not proof of a person" {
  _LEASE_SEEN=0
  _MOVE_BASELINE=1700000000000 _MOVE_VALUE=1700000010000
  lease_person_moved
  # A failed disable request does not reset the baseline, but the stop does.
  DISABLE_CODE=503
  set_auto_tracking "$CAM" Eye '[]' disabled > /dev/null || true
  [ -z "$_MOVE_BASELINE" ]
  [ "$_LAST_COMMAND_AT" -eq 1000000 ]
}

@test "a shutdown turns tracking off, then stops the camera, then sends it home" {
  stop_service
  [ "$(stop_writes)" = "patch cam1 $DISABLE
move POST /cameras/cam1/move $STOP
goto -1" ]
  assert_contains "$output" '[INFO] [main] Cam: Camera stop sent after auto-tracking was turned off (HTTP 200)'
}

@test "a shutdown stops each camera immediately after its disable request" {
  stop_service SUP_CAMERAS=2
  [ "$(stop_writes)" = "patch cam1 $DISABLE
move POST /cameras/cam1/move $STOP
patch cam2 $DISABLE
move POST /cameras/cam2/move $STOP
goto -1
goto -1" ]
}

@test "a shutdown stops the camera also when the disable request fails or times out" {
  local code
  for code in 503 000; do
    stop_service SUP_DISABLE_CODE="$code"
    [ "$(stop_writes)" = "patch cam1 $DISABLE
move POST /cameras/cam1/move $STOP
goto -1" ]
    assert_contains "$output" 'Cam: Camera stop sent after auto-tracking was turned off (HTTP 200)'
  done
}

@test "a shutdown continues after a stop that fails" {
  stop_service SUP_MOVE_CODE=000
  [ "$(stop_writes)" = "patch cam1 $DISABLE
move POST /cameras/cam1/move $STOP
goto -1" ]
  assert_contains "$output" '[WARN] [main] Cam: Camera stop failed after auto-tracking was turned off (HTTP 000)'
}

@test "a lease that starts during the disable request of a shutdown prevents the stop" {
  stop_service SUP_LEASE_ON_DISABLE=1
  [ "$(stop_writes)" = "patch cam1 $DISABLE" ]
  assert_contains "$output" 'Cam: a lease is valid — camera stop not sent'
}

@test "a start stops the camera after it turns off static tracking, also when that request fails" {
  local code trace
  for code in 200 503; do
    run supervisor_probe '{"rediscovery_interval_seconds":1,"defaults":{"dynamic_auto_tracking":true}}' \
      SUP_TRACE_WRITES=1 SUP_TYPES='["person"]' SUP_DISABLE_CODE="$code" SUP_STOP_ON='main-sleep 1'
    [ "$status" -eq 0 ]
    trace=$(supervisor_trace)
    # The first sleep of the main process comes after the start.
    trace=${trace%%main-sleep*}
    assert_contains "$trace" "patch cam1 $DISABLE
move POST /cameras/cam1/move $STOP"
    assert_contains "${output%%Shutdown requested*}" '[main] Cam: Camera stop sent after auto-tracking was turned off (HTTP 200)'
  done
}

@test "a start with tracking off sends no stop" {
  run supervisor_probe '{"rediscovery_interval_seconds":1,"defaults":{"dynamic_auto_tracking":true}}' \
    SUP_TRACE_WRITES=1 SUP_STOP_ON='main-sleep 1'
  local trace; trace=$(supervisor_trace)
  assert_not_contains "${trace%%main-sleep*}" 'move '
}
