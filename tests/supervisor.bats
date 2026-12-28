#!/usr/bin/env bats

load supervisor_helper

@test "a configuration error exit keeps status 1 through the shutdown trap" {
  local value
  for value in false '"off"'; do
    run supervisor_probe "{\"auto_discover\":$value}"
    assert_contains "$output" 'auto_discover is disabled'
    assert_contains "$output" 'Shutdown complete'
    [ "$status" -eq 1 ]
    # No login for a configuration that cannot patrol, and a slow restart.
    [ "$(supervisor_trace)" = 'main-sleep 300 at 1000' ]
  done
}

@test "a strict-shell stop exits with a nonzero status" {
  run supervisor_probe '{}' SUP_JQ_FAILS_ON='.[0].id'
  assert_contains "$output" 'Found 1 PTZ camera(s)'
  assert_not_contains "$output" 'patrol launched'
  assert_contains "$output" 'Shutdown complete'
  [ "$status" -ne 0 ]
}

@test "SIGTERM exits with status 0 after a complete shutdown" {
  run supervisor_probe '{}' SUP_STOP_ON='main-sleep 600'
  assert_contains "$output" 'patrol launched'
  assert_contains "$output" 'Shutdown complete'
  [ "$status" -eq 0 ]
}

@test "the end of all camera processes without re-discovery is not a clean exit" {
  run supervisor_probe '{"rediscovery_interval_seconds":0}' SUP_CHILD_DIES=1
  assert_contains "$output" 'patrol launched'
  assert_contains "$output" 'All camera processes ended'
  assert_contains "$(supervisor_trace)" 'main-sleep 300 at 1000'
  assert_contains "$output" 'Shutdown complete'
  [ "$status" -eq 1 ]
}

@test "one failed login in the re-discovery loop does not stop the supervisor" {
  run supervisor_probe '{"reauth_seconds":100}' SUP_LOGIN_FAILS=2 SUP_STOP_ON='main-login 3 ok'
  assert_contains "$output" 'Auth failed — no device token in login reply (HTTP 503)'
  [ "$status" -eq 0 ]
  local trace
  trace=$(supervisor_trace)
  assert_contains "$trace" 'main-login 2 failed'
  assert_contains "$trace" 'main-login 3 ok'
  assert_contains "$trace" 'cameras 2 CONNECTED'
}

@test "startup login continues with a growing delay until Protect answers" {
  run supervisor_probe '{}' SUP_LOGIN_FAILS='1 2 3 4 5 6 7' SUP_STOP_ON='main-sleep 600'
  assert_contains "$output" 'Auth attempt 6 failed — retrying in 300s'
  assert_contains "$output" 'Auth attempt 7 failed — retrying in 300s'
  assert_contains "$output" 'Found 1 PTZ camera(s)'
  [ "$status" -eq 0 ]
  local trace
  trace=$(supervisor_trace | grep main- )
  assert_contains "$trace" $'main-login 1 failed\nmain-sleep 10 at 1000\nmain-login 2 failed\nmain-sleep 20 at 1010\nmain-login 3 failed\nmain-sleep 40 at 1030\nmain-login 4 failed\nmain-sleep 80 at 1070\nmain-login 5 failed\nmain-sleep 160 at 1150\nmain-login 6 failed\nmain-sleep 300 at 1310\nmain-login 7 failed\nmain-sleep 300 at 1610\nmain-login 8 ok'
}

@test "discovery continues with a growing delay until a PTZ camera connects" {
  run supervisor_probe '{}' SUP_CAMERAS_LATE=11 SUP_STOP_ON='main-sleep 600'
  assert_contains "$output" 'No PTZ cameras found (attempt 1) — retrying in 10s'
  assert_contains "$output" 'No PTZ cameras found (attempt 6) — retrying in 300s'
  assert_contains "$output" 'No PTZ cameras found (attempt 11) — retrying in 300s'
  assert_contains "$output" 'Found 1 PTZ camera(s)'
  [ "$status" -eq 0 ]
  local trace
  trace=$(supervisor_trace)
  assert_contains "$trace" $'cameras 5 DISCONNECTED\nmain-sleep 160 at 1150\ncameras 6 DISCONNECTED\nmain-sleep 300 at 1310\ncameras 7 DISCONNECTED\nmain-sleep 300 at 1610'
}

@test "a camera process waits for its login and then patrols without a relaunch" {
  run supervisor_probe '{}' SUP_SESSION_LOST=1 SUP_CHILD_LOGIN_FAILS='1 2 3 4 5 6 7' SUP_STOP_ON='goto 0'
  assert_contains "$output" 'Auth attempt 7 failed'
  assert_not_contains "$output" 'will relaunch on next discovery'
  [ "$status" -eq 0 ]
  assert_contains "$(supervisor_trace)" $'child-login 8 ok'
  assert_contains "$(supervisor_trace)" 'goto 0'
}

@test "a start with five cameras sends one login request" {
  run supervisor_probe '{"reauth_seconds":1000000}' SUP_CAMERAS=5 SUP_STOP_PATROLS=5 SUP_SLEEP_LIMIT=600
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Found 5 PTZ camera(s)'
  local trace rest=$output copies=0
  trace=$(supervisor_trace)
  assert_not_contains "$trace" 'limit'
  while [[ "$rest" == *'Started with a copy of the main session'* ]]; do
    rest=${rest#*Started with a copy of the main session}
    copies=$(( copies + 1 ))
  done
  [ "$copies" -eq 5 ]
  [ "$(grep -c 'login' <<< "$trace")" -eq 1 ]
  assert_contains "$trace" 'main-login 1 ok'
}

@test "a login during discovery gives its time to the main and camera processes" {
  # The list request at 2210 gets 401. The start login at 1000 is then older than reauth_seconds.
  run supervisor_probe '{"reauth_seconds":1000,"rediscovery_interval_seconds":1}' SUP_CAMERAS=5 SUP_CAMERAS_LATE=9 \
    SUP_LIST_401=9 SUP_STOP_PATROLS=5 SUP_SLEEP_LIMIT=600
  [ "$status" -eq 0 ]
  local trace
  trace=$(supervisor_trace)
  assert_contains "$trace" 'main-login 2 ok'
  assert_not_contains "$trace" 'main-login 3'
  assert_not_contains "$trace" 'child-login'
}

@test "a camera process without a session copy logs in and patrols" {
  run supervisor_probe '{"reauth_seconds":1000000}' SUP_SESSION_LOST=1 SUP_STOP_PATROLS=1 SUP_SLEEP_LIMIT=600
  [ "$status" -eq 0 ]
  assert_contains "$output" 'No usable copy of the main session — this process logs in'
  [ "$(grep -c 'login' <<< "$(supervisor_trace)")" -eq 2 ]
  assert_contains "$(supervisor_trace)" 'child-login 1 ok'
}

@test "a camera process survives a failed login between patrol restarts" {
  run supervisor_probe '{"reauth_seconds":100}' SUP_NO_PRESETS=1 SUP_CHILD_LOGIN_FAILS='2 3' SUP_STOP_ON='child-login 4 ok'
  assert_contains "$output" 'No presets — will re-check in 5 minutes'
  assert_not_contains "$output" 'will relaunch on next discovery'
  assert_contains "$(supervisor_trace)" 'child-login 3 failed'
  assert_contains "$(supervisor_trace)" 'child-login 4 ok'
  [ "$status" -eq 0 ]
}

@test "start creates the last-good-move directory and removes only old temp files" {
  local dir="$BATS_TEST_TMPDIR/run/ptz-patrol/last-good-move"
  umask 077
  run supervisor_probe '{}' GOOD_MOVE_DIR="$dir" SUP_STOP_ON='main-sleep 600'
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$dir")" = 755 ]
  [ "$(stat -c %a "${dir%/*}")" = 755 ]
  printf 'kept\n' > "$dir/cam9"
  printf 'part' > "$dir/.tmp-cam1"
  run supervisor_probe '{}' GOOD_MOVE_DIR="$dir" SUP_STOP_ON='main-sleep 600'
  [ "$status" -eq 0 ]
  [ ! -e "$dir/.tmp-cam1" ]
  [ "$(< "$dir/cam9")" = kept ]
}

@test "a last-good-move directory that cannot exist does not stop the service" {
  : > "$BATS_TEST_TMPDIR/file"
  run supervisor_probe '{}' GOOD_MOVE_DIR="$BATS_TEST_TMPDIR/file/dir" SUP_STOP_ON='goto 0'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Cannot create the last-good-move directory'
  assert_contains "$output" 'patrol launched'
}

@test "discovery relaunches a dead camera process while login renewal fails" {
  run supervisor_probe '{"reauth_seconds":100}' SUP_CHILD_DIES=1 SUP_LOGIN_FAILS='2 3 4' SUP_STOP_ON='main-login 4 failed'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'will relaunch on next discovery'
  local trace first
  trace=$(supervisor_trace)
  assert_not_contains "$trace" 'main-login 2 ok'
  assert_contains "$trace" $'main-login 2 failed\ncameras 2 CONNECTED'
  assert_contains "$trace" $'main-login 3 failed\ncameras 3 CONNECTED'
  first=${output#*patrol launched}
  assert_contains "$first" 'patrol launched'
}

@test "an invalid local configuration sends no login and restarts slowly" {
  local config
  for config in '{"defaults":[]}' '{"camera_overrides":"x"}' '{"camera_overrides":{"cam1":"x"}}' \
    '{"rediscovery_interval_seconds":"unset_name"}' '{"reauth_seconds":-5}' '{"nvr_address":null}'; do
    run supervisor_probe "$config"
    [ "$status" -eq 1 ]
    assert_contains "$output" 'waiting 300s before exit'
    [ "$(supervisor_trace)" = 'main-sleep 300 at 1000' ]
  done
}

@test "a valid configuration passes the local check" {
  run supervisor_probe '{"rediscovery_interval_seconds":"600","reauth_seconds":3600.0,"camera_overrides":{"cam1":{},"cam2":null}}' SUP_STOP_ON='main-sleep 600'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'patrol launched'
  # A negative interval also turns re-discovery off.
  run supervisor_probe '{"rediscovery_interval_seconds":-1}' SUP_STOP_ON='main-sleep' SUP_CHILD_DIES=1
  assert_contains "$output" 'patrol launched'
  assert_not_contains "$output" 'Invalid defaults'
}

@test "disabled cameras without re-discovery keep the service idle after one login" {
  run supervisor_probe '{"rediscovery_interval_seconds":0,"defaults":{"enabled":false}}' SUP_STOP_ON='main-sleep 300 at 1600'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'No camera to patrol and re-discovery is off'
  local rest=${output#*No camera to patrol}
  assert_not_contains "$rest" 'No camera to patrol'
  [ "$(supervisor_trace)" = $'main-login 1 ok\ncameras 1 CONNECTED\nmain-sleep 300 at 1000\nmain-sleep 300 at 1300\nmain-sleep 300 at 1600' ]
}

@test "a start and a changed set log the skipped cameras, but an equal set does not" {
  local offline='cam2:1 cam2:2 cam2:3 cam2:4 cam3:3 cam3:4 cam2:6 cam2:7'
  local two='Cam2 (cam2): state DISCONNECTED — skipped by discovery'
  local three='Cam3 (cam3): state DISCONNECTED — skipped by discovery'
  run supervisor_probe '{}' SUP_CAMERAS=3 SUP_OFFLINE="$offline" SUP_STOP_ON='cameras 2'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Found 2 PTZ camera(s)'
  assert_contains "$output" 'Cam3: patrol launched'
  assert_not_contains "$output" 'Cam2: patrol launched'
  [ "$(grep -c 'skipped by discovery' <<< "$output")" -eq 1 ]
  assert_contains "$output" "[WARN] [main] $two"
  run supervisor_probe '{}' SUP_CAMERAS=3 SUP_OFFLINE="$offline" SUP_STOP_ON='cameras 4'
  [ "$status" -eq 0 ]
  assert_not_contains "$output" 'Cam2: patrol launched'
  [ "$(grep 'skipped by discovery' <<< "$output" | sed 's/.*\[main\] //')" = "$two"$'\n'"$two"$'\n'"$three" ]
  # Request 5 finds all cameras, and requests 6 and 7 find camera 2 offline again.
  run supervisor_probe '{}' SUP_CAMERAS=3 SUP_OFFLINE="$offline" SUP_STOP_ON='cameras 7'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Cam2: patrol launched'
  [ "$(grep 'skipped by discovery' <<< "$output" | sed 's/.*\[main\] //')" = "$two"$'\n'"$two"$'\n'"$three"$'\n'"$two" ]
}

@test "a start during a lease delays the camera setup until the lease ends" {
  mkdir -p "$LEASE_DIR"
  printf 'seq=7 expires=1010000 owner=tracker\n' > "$LEASE_DIR/cam1"
  printf '7\n' > "$LEASE_DIR/cam1.seq"
  run supervisor_probe '{}' SUP_PTZ='{"returnHomeAfterInactivityMs":60000}' SUP_TRACE_WRITES=1 SUP_CAMERAS=2 SUP_STOP_PATROLS=2 SUP_SLEEP_LIMIT=600
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Cam: patrol launched'
  assert_not_contains "$output" 'Cam: failed to disable auto return-to-home'
  assert_contains "$output" '[Cam] lease 7 held by tracker — patrol paused'
  assert_contains "$output" '[Cam] lease 7 ended — patrol resumes'
  assert_contains "$output" 'Cam: disabled auto return-to-home (was 60000ms)'
  local trace; trace=$(supervisor_trace)
  # Camera 2 has no lease, so the main process does its setup before the lease ends.
  assert_contains "${trace%%main-sleep*}" 'patch cam2 {"ptz":{"returnHomeAfterInactivityMs":null}}'
  assert_not_contains "${trace%%main-sleep*}" 'patch cam1'
  assert_contains "${trace#*main-sleep}" 'patch cam1 {"ptz":{"returnHomeAfterInactivityMs":null}}'
}

@test "a shutdown during a lease sends no write to that camera" {
  mkdir -p "$LEASE_DIR"
  printf 'seq=7 expires=1015000 owner=tracker\n' > "$LEASE_DIR/cam1"
  printf '7\n' > "$LEASE_DIR/cam1.seq"
  run supervisor_probe '{"rediscovery_interval_seconds":1,"defaults":{"dynamic_auto_tracking":true,"home_on_shutdown":true}}' SUP_TRACE_WRITES=1 SUP_CAMERAS=2 SUP_STOP_ON='main-sleep 1'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Cam: a lease is valid — auto-tracking stays on'
  assert_contains "$output" 'Cam: a lease is valid — not sent to the home position'
  assert_not_contains "$output" 'Cam2: a lease is valid'
  assert_not_contains "$(supervisor_trace)" 'patch cam1'
  assert_contains "$(supervisor_trace)" 'patch cam2 {"smartDetectSettings":{"autoTrackingObjectTypes":[]}}'
  [ "$(grep -c 'goto -1' <<< "$(supervisor_trace)")" -eq 1 ]
}

@test "a stop and a start of the service keep the lease, and patrol stays paused" {
  mkdir -p "$LEASE_DIR"
  printf 'seq=7 expires=1015000 owner=tracker\n' > "$LEASE_DIR/cam1"
  printf '7\n' > "$LEASE_DIR/cam1.seq"
  local round
  for round in 1 2; do
    run supervisor_probe '{"rediscovery_interval_seconds":1}' SUP_STOP_ON='main-sleep 1 at 1003'
    [ "$status" -eq 0 ]
    assert_contains "$output" 'Shutdown complete'
    assert_contains "$output" '[Cam] lease 7 held by tracker — patrol paused'
    assert_not_contains "$output" 'patrol resumes'
    assert_not_contains "$(supervisor_trace)" 'goto'
    [ "$(< "$LEASE_DIR/cam1")" = 'seq=7 expires=1015000 owner=tracker' ]
    [ "$(< "$LEASE_DIR/cam1.seq")" = 7 ]
  done
  # systemd removes a RuntimeDirectory at each stop, and the lease with it.
  run grep -n 'RuntimeDirectory' "$BATS_TEST_DIRNAME/../ptz-patrol.service"
  [ "$status" -eq 1 ]
}
