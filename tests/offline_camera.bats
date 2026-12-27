#!/usr/bin/env bats

load offline_camera_helper

setup() {
  OFFLINE_LOG="$BATS_TEST_TMPDIR/log"
  : > "$OFFLINE_LOG"
}

@test "100 polls of a disconnected camera log one change line and one line each 300 seconds" {
  local i
  for (( i = 0; i < 100; i++ )); do
    offline_poll DISCONNECTED
    OFFLINE_NOW=$(( OFFLINE_NOW + 5 ))
  done
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1300] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active' ]
}

@test "a long disconnect gives its duration in each 300-second line" {
  local i
  for (( i = 0; i <= 180; i++ )); do
    offline_poll DISCONNECTED
    OFFLINE_NOW=$(( OFFLINE_NOW + 5 ))
  done
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1300] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active
[1600] [WARN] [cam-1] Camera state=DISCONNECTED for 600s — treating as active
[1900] [WARN] [cam-1] Camera state=DISCONNECTED for 900s — treating as active' ]
}

@test "a change between two states that are not CONNECTED logs a line and restarts the time" {
  offline_poll DISCONNECTED
  OFFLINE_NOW=1200
  offline_poll CONNECTING
  OFFLINE_NOW=1499
  offline_poll CONNECTING
  OFFLINE_NOW=1500
  offline_poll CONNECTING
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1200] [WARN] [cam-1] Camera state=CONNECTING — treating as active
[1500] [WARN] [cam-1] Camera state=CONNECTING for 300s — treating as active' ]
}

@test "a camera that is CONNECTED again logs one info line and a new disconnect logs again" {
  offline_poll CONNECTED
  offline_poll DISCONNECTED
  OFFLINE_NOW=1100
  offline_poll CONNECTED
  offline_poll CONNECTED
  OFFLINE_NOW=1105
  offline_poll DISCONNECTED
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1100] [INFO] [cam-1] Camera state=CONNECTED again — was DISCONNECTED for 100s
[1105] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active' ]
}

@test "the state persists between the real polls of a patrol hold" {
  load stale_smart_helper
  run stale_hold_probe 0 600 unknown 0
  [ "$status" -eq 0 ]
  [ "$(grep 'Camera state=' <<< "$output")" = '[cam-1] warn: Camera state=DISCONNECTED — treating as active
[cam-1] warn: Camera state=DISCONNECTED for 300s — treating as active
[cam-1] info: Camera state=CONNECTED again — was DISCONNECTED for 600s' ]
  assert_contains "$output" '__goto=0 now=1600'
}
