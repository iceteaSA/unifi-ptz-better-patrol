#!/usr/bin/env bats

load offline_camera_helper

setup() {
  OFFLINE_LOG="$BATS_TEST_TMPDIR/log"
  : > "$OFFLINE_LOG"
  UPTIME_FILE="$BATS_TEST_TMPDIR/uptime"
  offline_at 1000
}

@test "100 polls of a disconnected camera log one change line and one line each 300 seconds" {
  local i
  for (( i = 0; i < 100; i++ )); do
    offline_at "$(( 1000 + i * 5 ))"
    offline_poll DISCONNECTED
  done
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1300] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active' ]
}

@test "a long disconnect gives its duration in each 300-second line" {
  local i
  for (( i = 0; i <= 180; i++ )); do
    offline_at "$(( 1000 + i * 5 ))"
    offline_poll DISCONNECTED
  done
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1300] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active
[1600] [WARN] [cam-1] Camera state=DISCONNECTED for 600s — treating as active
[1900] [WARN] [cam-1] Camera state=DISCONNECTED for 900s — treating as active' ]
}

@test "a change between two states that are not CONNECTED logs a line and restarts the time" {
  offline_poll DISCONNECTED
  offline_at 1200
  offline_poll CONNECTING
  offline_at 1499
  offline_poll CONNECTING
  offline_at 1500
  offline_poll CONNECTING
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1200] [WARN] [cam-1] Camera state=CONNECTING — treating as active
[1500] [WARN] [cam-1] Camera state=CONNECTING for 300s — treating as active' ]
}

@test "a camera that is CONNECTED again logs one info line and a new disconnect logs again" {
  offline_poll CONNECTED
  offline_poll DISCONNECTED
  offline_at 1100
  offline_poll CONNECTED
  offline_poll CONNECTED
  offline_at 1105
  offline_poll DISCONNECTED
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1100] [INFO] [cam-1] Camera state=CONNECTED again — was DISCONNECTED for 100s
[1105] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active' ]
}

@test "the state persists between the real polls of a patrol hold" {
  run offline_hold_probe
  [ "$status" -eq 0 ]
  [ "$(grep 'Camera state=' <<< "$output")" = '[cam-1] warn: Camera state=DISCONNECTED — treating as active
[cam-1] warn: Camera state=DISCONNECTED for 300s — treating as active
[cam-1] info: Camera state=CONNECTED again — was DISCONNECTED for 600s' ]
  assert_contains "$output" '__goto=0 now=1600'
}

@test "a forward step of the wall clock does not change the cadence or the duration" {
  offline_at 1000 1000000
  offline_poll DISCONNECTED
  offline_at 1005 2000000
  offline_poll DISCONNECTED
  offline_at 1299 2000294
  offline_poll DISCONNECTED
  offline_at 1300 2000295
  offline_poll DISCONNECTED
  offline_at 1310 2000305
  offline_poll CONNECTED
  [ "$(< "$OFFLINE_LOG")" = '[1000000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[2000295] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active
[2000305] [INFO] [cam-1] Camera state=CONNECTED again — was DISCONNECTED for 310s' ]
}

@test "a backward step of the wall clock does not stop the 300-second lines" {
  offline_at 1000 2000000
  offline_poll DISCONNECTED
  offline_at 1300 2000300
  offline_poll DISCONNECTED
  offline_at 1305 1000005
  offline_poll DISCONNECTED
  offline_at 1600 1000300
  offline_poll DISCONNECTED
  [ "$(< "$OFFLINE_LOG")" = '[2000000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[2000300] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active
[1000300] [WARN] [cam-1] Camera state=DISCONNECTED for 600s — treating as active' ]
}

@test "a wall clock step to before the disconnect gives no negative duration" {
  offline_at 1000 1000000
  offline_poll DISCONNECTED
  offline_at 1300 999500
  offline_poll DISCONNECTED
  offline_at 1305 999505
  offline_poll CONNECTED
  [ "$(< "$OFFLINE_LOG")" = '[1000000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[999500] [WARN] [cam-1] Camera state=DISCONNECTED for 300s — treating as active
[999505] [INFO] [cam-1] Camera state=CONNECTED again — was DISCONNECTED for 305s' ]
}

@test "an uptime that is not readable keeps the hold and the change lines without a duration" {
  rm "$UPTIME_FILE"
  offline_poll DISCONNECTED
  offline_poll DISCONNECTED
  builtin printf 'bad\n' > "$UPTIME_FILE"
  offline_poll DISCONNECTED
  offline_poll CONNECTED
  [ "$(< "$OFFLINE_LOG")" = '[1000] [WARN] [cam-1] Camera state=DISCONNECTED — treating as active
[1000] [INFO] [cam-1] Camera state=CONNECTED again — was DISCONNECTED' ]
}
