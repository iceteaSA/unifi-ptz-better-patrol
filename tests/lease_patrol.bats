#!/usr/bin/env bats

load lease_helper

setup() { lease_setup; }

HELD='lease 1 held by tracker — patrol paused'
ENDED='lease 1 ended — patrol resumes'

@test "a lease that expires in a dwell pauses patrol and permits the next goto in one poll" {
  at() {
    case "$1" in
      1014) lease_ssh "acquire $CAM 15 tracker" > /dev/null ;;
      1016) tracker_move 20000 ;;
    esac
  }
  LEASE_LIMIT=1050
  run lease_patrol
  [ "$status" -eq 0 ]
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  assert_not_contains "$output" 'External control detected'
  assert_not_contains "$output" 'PTZ drift detected'
  # The lease ends at 1029, and the poll interval is 3 seconds.
  [ -z "$(writes_between 1014 1028)" ]
  [ -n "$(writes_between 1029 1032)" ]
  # The interrupted slot is the first one after the lease.
  [ "$(tail -n 2 <<< "$(writes_between 1000 1013)" | tail -n 1 | cut -d' ' -f3)" = "$(writes_between 1029 1032 | cut -d' ' -f3)" ]
}

@test "a tracker that stops during renewals has the same result as an expiry" {
  at() {
    case "$1" in
      1014) lease_ssh "acquire $CAM 5 tracker" > /dev/null; tracker_move 20000 ;;
      1017|1020|1023) lease_ssh "renew $CAM 1 5" > /dev/null; tracker_move "$(( 1000 * ($1 - 1000) ))" ;;
    esac
  }
  LEASE_LIMIT=1050
  run lease_patrol
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ -z "$(writes_between 1014 1027)" ]
  [ -n "$(writes_between 1028 1031)" ]
  assert_not_contains "$output" 'External control detected'
}

@test "a release permits the next goto in one poll" {
  at() {
    case "$1" in
      1014) lease_ssh "acquire $CAM 15 tracker" > /dev/null; tracker_move 20000 ;;
      1020) lease_ssh "release $CAM 1" > /dev/null ;;
    esac
  }
  LEASE_LIMIT=1040
  run lease_patrol
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ -z "$(writes_between 1014 1019)" ]
  [ -n "$(writes_between 1020 1023)" ]
}

@test "a lease between two polls does not start a manual hold" {
  at() {
    if (( $1 == 1014 )); then
      lease_ssh "acquire $CAM 15 tracker" > /dev/null
      tracker_move 20000
      lease_ssh "release $CAM 1" > /dev/null
    fi
  }
  LEASE_LIMIT=1050
  run lease_patrol
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  assert_not_contains "$output" 'patrol paused'
  assert_not_contains "$output" 'PTZ drift detected'
  assert_not_contains "$output" 'External control detected'
  [ -n "$(writes_between 1014 1017)" ]
}

@test "a patrol start during a lease waits for its end" {
  lease_ssh "acquire $CAM 15 tracker"
  LEASE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"dynamic_auto_tracking":true}'
  LEASE_LIMIT=1040
  run lease_patrol
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  assert_not_contains "$output" 'Failed to set auto-tracking'
  [ -z "$(writes_between 1000 1014)" ]
  assert_contains "$(writes_between 1015 1018)" "PATCH $CAM {\"smartDetectSettings\":{\"autoTrackingObjectTypes\":[\"person\"]}}"
  assert_contains "$(writes_between 1015 1018)" "POST $CAM/ptz/goto/0"
}

@test "patrol keeps the usual tracking hold after a lease" {
  at() {
    case "$1" in
      1014) lease_ssh "acquire $CAM 5 tracker" > /dev/null
        printf '{"id":"%s","name":"Eye","state":"CONNECTED","isAutoTracking":true}' "$CAM" > "$STATE" ;;
      1040) printf '{"id":"%s","name":"Eye","state":"CONNECTED"}' "$CAM" > "$STATE" ;;
    esac
  }
  LEASE_LIMIT=1060
  run lease_patrol
  assert_contains "$output" "$ENDED"
  assert_contains "${output#*"$ENDED"}" 'Tracking/motion active — holding (tracking)'
  [ -z "$(writes_between 1014 1039)" ]
  [ -n "$(writes_between 1040 1046)" ]
}

@test "a lease in an activity hold ends that hold without a write" {
  printf '{"id":"%s","name":"Eye","state":"CONNECTED","isAutoTracking":true}' "$CAM" > "$STATE"
  at() {
    case "$1" in
      1012) lease_ssh "acquire $CAM 10 tracker" > /dev/null ;;
      1016) printf '{"id":"%s","name":"Eye","state":"CONNECTED"}' "$CAM" > "$STATE" ;;
    esac
  }
  LEASE_LIMIT=1040
  run lease_patrol
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ -z "$(writes_between 1000 1021)" ]
  [ -n "$(writes_between 1022 1025)" ]
}

@test "a lease in the home dwell prevents the drift check and a manual hold" {
  LEASE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"home_between_cycles":true}'
  at() {
    if grep -q 'goto/-1' "$TRACE" && [[ ! -e "$BATS_TEST_TMPDIR/home" ]]; then
      printf '%s\n' "$1" > "$BATS_TEST_TMPDIR/home"
    fi
    [[ -e "$BATS_TEST_TMPDIR/home" ]] || return 0
    local home; home=$(< "$BATS_TEST_TMPDIR/home")
    if (( $1 == home + 6 )); then lease_ssh "acquire $CAM 8 tracker" > /dev/null; tracker_move 20000; fi
  }
  LEASE_LIMIT=1070
  run lease_patrol
  local home; home=$(< "$BATS_TEST_TMPDIR/home")
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  assert_not_contains "$output" 'PTZ drift detected'
  assert_not_contains "$output" 'External control detected'
  [ -z "$(writes_between "$(( home + 1 ))" "$(( home + 13 ))")" ]
  assert_contains "$(writes_between "$(( home + 14 ))" "$(( home + 17 ))")" 'goto/0'
}

@test "acquire waits for a goto that is in progress, and the next write is not sent" {
  _LEASE_SEEN=0
  curl() {
    printf 'start\n' >> "$TRACE"
    command sleep 0.4
    printf 'done\n' >> "$TRACE"
    builtin printf 200
  }
  api_post "/cameras/$CAM/ptz/goto/1" > "$BATS_TEST_TMPDIR/code" &
  until [[ -s "$TRACE" ]]; do command sleep 0.02; done
  # The answer must come after the request.
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$output" = 'ok 1 10000' ]
  [ "$(writes)" = $'start\ndone' ]
  wait
  [ "$(< "$BATS_TEST_TMPDIR/code")" = 200 ]
  [ "$(api_post "/cameras/$CAM/ptz/goto/2")" = leased ]
  [ "$(api_patch "/cameras/$CAM" '{}')" = leased ]
  [ "$(writes)" = $'start\ndone' ]
}

@test "a write that holds the lock for 2 seconds makes acquire and renew busy after 0.5 seconds" {
  lease_ssh "acquire $CAM 10 tracker"
  local before started answer request
  before=$(lease_files)
  _LEASE_SEEN=1
  # The lease must not prevent the write of this test.
  lease_blocks_patrol() { return 1; }
  curl() { printf 'start\n' >> "$TRACE"; command sleep 2; printf 'done\n' >> "$TRACE"; }
  for request in "acquire $CAM 10 tracker" "renew $CAM 1 10"; do
    : > "$TRACE"
    api_post "/cameras/$CAM/ptz/goto/1" &
    until [[ -s "$TRACE" ]]; do command sleep 0.02; done
    started=${EPOCHREALTIME//[!0-9]/}
    run lease_ssh "$request"
    [ "$status" -eq 2 ]; [ "$output" = 'error busy' ]
    (( ${EPOCHREALTIME//[!0-9]/} - started < 750000 ))
    # The write is still in progress, so the answer did not wait for it.
    [ "$(writes)" = start ]
    wait
  done
  [ "$(lease_files)" = "$before" ]
  rm "$LEASE_DIR/$CAM"
  : > "$TRACE"
  api_post "/cameras/$CAM/ptz/goto/1" &
  until [[ -s "$TRACE" ]]; do command sleep 0.02; done
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$output" = 'error busy' ]
  wait
  [ ! -e "$LEASE_DIR/$CAM" ]
  [ "$(< "$LEASE_DIR/$CAM.seq")" = 1 ]
}

@test "a refused write has no retry and is not a failure of Protect" {
  lease_ssh "acquire $CAM 10 tracker"
  local rc=0
  api_post_with_retry "/cameras/$CAM/ptz/goto/1" 3 5 > "$BATS_TEST_TMPDIR/out" || rc=$?
  [ "$rc" -eq 1 ]
  [ "$(< "$BATS_TEST_TMPDIR/out")" = leased ]
  [ "$_LAST_HTTP_CODE" = leased ]
  [ "$_CONSECUTIVE_FAILURES" -eq 0 ]
  lease_up; [ "$LEASE_UP" -eq 1000 ]
  [ -z "$(writes)" ]
  # A different camera is not in the lease.
  [ "$(api_post '/cameras/89abcdef0123456789abcdef/ptz/goto/1')" = 200 ]
}

@test "a goto from before a lease is not sent after the lease" {
  local cam_id=$CAM lease_ended_at=0
  _patrol_lease_init
  [ "$_LEASE_SEEN" = 0 ]
  lease_ssh "acquire $CAM 10 tracker"; lease_ssh "release $CAM 1"
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = leased ]
  _patrol_lease_wait
  [ "$_LEASE_SEEN" = 1 ]
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = 200 ]
}

@test "a lock of a stopped process and an unusable directory prevent a write" {
  mkdir -p "$LEASE_DIR"
  flock() { return 1; }
  run api_post "/cameras/$CAM/ptz/goto/1"
  [ "$output" = 000 ]
  [ -z "$(writes)" ]
  unset -f flock
  LEASE_DIR="$UPTIME_FILE/lease"
  run api_post "/cameras/$CAM/ptz/goto/1"
  assert_contains "$output" 'write not sent'
  [ -z "$(writes)" ]
  # lease.sh does not accept this id, so there can be no lease.
  [ "$(api_post '/cameras/cam1/ptz/goto/1')" = 200 ]
}

@test "events from before the lease end give no cue, and a newer event gives one" {
  LEASE_CONFIG='{"dwell_seconds":30,"ptz_settle_seconds":2,"cues":[{"camera_id":"fixed1","slot":2,"hold_seconds":10}]}'
  at() {
    case "$1" in
      1010) lease_ssh "acquire $CAM 15 tracker" > /dev/null ;;
      1018) event_at 1018 ;;
      1019) lease_ssh "release $CAM 1" > /dev/null ;;
      1040) event_at 1022 ;;
    esac
  }
  LEASE_LIMIT=1048
  run lease_patrol
  assert_contains "$output" 'reason=before-lease-end event=event-10'
  [ "$(count_lines "$output" 'Cue: Fixed person')" -eq 1 ]
  [ -z "$(writes_between 1019 1039 | grep 'goto/2')" ]
  assert_contains "$(writes_between 1040 1046)" 'goto/2'
}

@test "the cue cutoff is exact for a release and an expiry, also with a wall clock step" {
  local cam_id=$CAM cam_name=Eye lease_ended_at=0 last_commanded_slot=0 cue_pending=-1 cue_poll_failed=0 nadir_event_cutoff=0
  local cue_query='&cameras=fixed1' cue_no_goto=0 cue_match="" cue_matched_at=0
  local -a cue_camera_ids=(fixed1) cue_slots=(2) cue_types=($'\t"person"\t') cue_holds=(10) cue_cooldowns=(0) cue_names=(Fixed) cue_until=(0) cue_zones=("")
  local -A cue_seen=() cue_zone_labels=()
  lease_ssh "acquire $CAM 5 tracker"
  set_up 1007
  _patrol_lease_init
  [ "$lease_ended_at" -eq 1005000 ]
  event_at 1004
  ! _patrol_poll_cues || false
  printf '1500000\n' > "$WALL_FILE"
  event_at 1004
  ! _patrol_poll_cues || false
  event_at 1006
  _patrol_poll_cues
  [ "$cue_pending" -eq 0 ]
  lease_ssh "acquire $CAM 5 tracker"
  set_up 1009
  lease_ssh "release $CAM 2"
  set_up 1011
  _patrol_lease_init
  [ "$lease_ended_at" -eq 1009000 ]
  # The end stays, but it does not reject a later event.
  set_up 1300
  event_at 1295
  cue_pending=-1
  _patrol_poll_cues
  [ "$cue_pending" -eq 0 ]
}

@test "a lease in a cue hold drops the cue and continues with the path" {
  LEASE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"cues":[{"camera_id":"fixed1","slot":2,"hold_seconds":30}]}'
  at() {
    case "$1" in
      1003) event_at 1003 ;;
      1012) lease_ssh "acquire $CAM 6 tracker" > /dev/null; tracker_move 20000 ;;
    esac
  }
  LEASE_LIMIT=1040
  run lease_patrol
  assert_contains "$output" 'Cue: Fixed person'
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  assert_not_contains "$output" 'Cue hold ended'
  assert_contains "$(writes_between 1003 1011)" 'goto/2'
  [ -z "$(writes_between 1012 1017)" ]
  assert_contains "$(writes_between 1018 1022)" 'goto/0'
}

@test "a manual hold writes its file, extends it and removes it at the end" {
  at() {
    case "$1" in
      1006) move_value 1700000010000; tracker_move 20000 ;;
      1040) lease_ssh "acquire $CAM 10 tracker" > "$BATS_TEST_TMPDIR/answer" || true
        cp "$MANUAL_DIR/$CAM" "$BATS_TEST_TMPDIR/first"
        stat -c %a "$MANUAL_DIR" "$MANUAL_DIR/$CAM" > "$BATS_TEST_TMPDIR/modes" ;;
      1050) tracker_move 24000 ;;
      1060) cp "$MANUAL_DIR/$CAM" "$BATS_TEST_TMPDIR/second" ;;
    esac
  }
  move_value 1700000000000
  LEASE_LIMIT=1200
  run lease_patrol
  assert_contains "$output" 'External control detected — holding patrol for 120s'
  assert_contains "$output" 'Manual control continues — extending hold'
  assert_contains "$output" 'Manual control hold expired'
  assert_contains "$(< "$BATS_TEST_TMPDIR/answer")" 'refused manual '
  [ "$(< "$BATS_TEST_TMPDIR/modes")" = $'700\n600' ]
  local start second
  start=$(sed -n 's/^\([0-9]*\) .*External control detected.*/\1/p' <<< "$output")
  [ "$(< "$BATS_TEST_TMPDIR/first")" = "expires=$(( (start + 120) * 1000 )) reason=moved" ]
  second=$(< "$BATS_TEST_TMPDIR/second"); [[ "$second" == *' reason=moved' ]]; second=${second#expires=}; second=${second% *}
  (( second > (start + 120) * 1000 ))
  [ ! -e "$MANUAL_DIR/$CAM" ]
}

@test "patrol starts no manual hold while a lease is valid or after an unknown lease" {
  local cam_id=$CAM cam_name=Eye manual_hold=120 external_control_until=0 lease_ended_at=0
  _patrol_lease_init
  lease_ssh "acquire $CAM 10 tracker"
  ! _patrol_start_manual_hold || false
  lease_ssh "release $CAM 1"
  ! _patrol_start_manual_hold || false
  [ "$external_control_until" -eq 0 ]
  [ ! -e "$MANUAL_DIR/$CAM" ]
  _LEASE_SEEN=1
  _patrol_start_manual_hold
  [ "$external_control_until" -gt 0 ]
  [ "$(< "$MANUAL_DIR/$CAM")" = 'expires=1120000 reason=drift' ]
}

@test "an advanced move value gives the reason moved, and no advance gives drift" {
  move_value 1700000000000
  at() {
    if (( $1 == 1006 )); then move_value 1700000010000; tracker_move 20000; fi
  }
  run manual_reason
  assert_contains "$(< "$BATS_TEST_TMPDIR/patrol-log")" 'External control detected'
  assert_contains "$(< "$MANUAL_DIR/$CAM")" ' reason=moved'
  run lease_ssh "acquire $CAM 10 tracker"
  assert_contains "$output" 'refused manual '

  rm "$MANUAL_DIR/$CAM"; lease_setup; move_value 1700000000000
  at() { if (( $1 == 1006 )); then tracker_move 20000; fi; }
  run manual_reason
  assert_contains "$(< "$BATS_TEST_TMPDIR/patrol-log")" 'External control detected'
  assert_contains "$(< "$MANUAL_DIR/$CAM")" ' reason=drift'
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$output" = 'ok 1 10000' ]
}

@test "a camera without the move value, or with a value that is not a number, gives drift" {
  local value
  for value in null '"2026"'; do
    lease_setup; move_value "$value"
    at() { if (( $1 == 1006 )); then tracker_move 20000; fi; }
    run manual_reason
    assert_contains "$(< "$MANUAL_DIR/$CAM")" ' reason=drift'
  done
}

@test "an advance in three seconds after a goto gives drift, and a later one gives moved" {
  move_value 1700000000000
  local cam_id=$CAM cam_name=Eye
  _lease_note_command
  # Protect changes the value 1 second after the goto. This read is too early.
  set_up 1002; move_value 1700000010000
  api_get_camera_state "$CAM"; is_tracking "$CAM" 15 0 0 "$_CACHED_CAM_STATE" || true
  [ -z "$_MOVE_BASELINE" ]
  ! lease_person_moved || false
  set_up 1003
  api_get_camera_state "$CAM"; is_tracking "$CAM" 15 0 0 "$_CACHED_CAM_STATE" || true
  [ "$_MOVE_BASELINE" = 1700000010000 ]
  ! lease_person_moved || false
  set_up 1006; move_value 1700000020000
  api_get_camera_state "$CAM"; is_tracking "$CAM" 15 0 0 "$_CACHED_CAM_STATE" || true
  lease_person_moved
  # A new command makes that advance old.
  api_post_with_retry "/cameras/$CAM/ptz/goto/1" 1 0 > /dev/null
  ! lease_person_moved || false
}

@test "patrol gives drift for a value that its own goto changed" {
  move_value 1700000000000
  at() {
    case "$1" in
      1002) move_value 1700000010000 ;;
      1006) tracker_move 20000 ;;
    esac
  }
  run manual_reason
  assert_contains "$(< "$BATS_TEST_TMPDIR/patrol-log")" 'External control detected'
  assert_contains "$(< "$MANUAL_DIR/$CAM")" ' reason=drift'
}

@test "a value that advanced only during a lease gives drift" {
  move_value 1700000000000
  at() {
    case "$1" in
      1005) lease_ssh "acquire $CAM 5 tracker" > /dev/null ;;
      1007) move_value 1700000010000 ;;
      1019) tracker_move 20000 ;;
    esac
  }
  run manual_reason
  assert_contains "$(< "$BATS_TEST_TMPDIR/patrol-log")" 'lease 1 ended'
  assert_contains "$(< "$BATS_TEST_TMPDIR/patrol-log")" 'External control detected'
  assert_contains "$(< "$MANUAL_DIR/$CAM")" ' reason=drift'
}

@test "a lease can start in a hold for drift, and then ends that hold" {
  at() {
    case "$1" in
      1006) tracker_move 20000 ;;
      1020) lease_ssh "acquire $CAM 5 tracker" > /dev/null ;;
    esac
  }
  LEASE_LIMIT=1050
  run lease_patrol
  assert_contains "$output" 'External control detected'
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ ! -e "$MANUAL_DIR/$CAM" ]
  [ -n "$(writes_between 1025 1030)" ]
}

@test "a manual hold file that cannot be written gives one warning and keeps the hold" {
  local cam_id=$CAM cam_name=Eye manual_hold=120 external_control_until=0
  MANUAL_DIR="$UPTIME_FILE/manual"
  _patrol_start_manual_hold > "$BATS_TEST_TMPDIR/log"
  _patrol_start_manual_hold >> "$BATS_TEST_TMPDIR/log"
  [ "$external_control_until" -gt 0 ]
  [ "$(grep -c 'Cannot write the manual hold' "$BATS_TEST_TMPDIR/log")" -eq 1 ]
}

@test "a schedule pause sends the camera home again after a lease" {
  LEASE_CONFIG='{"dwell_seconds":10,"schedule":{"start":"01:00","end":"02:00","home_on_pause":true}}'
  is_within_schedule() { return 1; }
  at() {
    if (( $1 == 1030 )); then lease_ssh "acquire $CAM 10 tracker" > /dev/null; tracker_move 20000; fi
  }
  LEASE_LIMIT=1150
  run lease_patrol
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ "$(writes)" = "1000 POST $CAM/ptz/goto/-1"$'\n'"1060 POST $CAM/ptz/goto/-1" ]
}

@test "a lease file with an expiry that lease.sh cannot write does not stop patrol" {
  mkdir -p "$LEASE_DIR"
  printf 'seq=1 expires=9000000 owner=x\n' > "$LEASE_DIR/$CAM"
  printf '1\n' > "$LEASE_DIR/$CAM.seq"
  LEASE_LIMIT=1020
  run lease_patrol
  assert_not_contains "$output" 'patrol paused'
  [ -n "$(writes_between 1000 1001)" ]
}

@test "without lease files the log and the requests are the same as without the lease code" {
  LEASE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"home_between_cycles":true,"dynamic_auto_tracking":true,"cues":[{"camera_id":"fixed1","slot":2,"hold_seconds":10}]}'
  at() {
    case "$1" in
      1015) event_at 1015 ;;
      1073) tracker_move 20000 ;;
    esac
  }
  LEASE_LIMIT=1250
  run lease_patrol
  local with=$output with_writes; with_writes=$(writes)
  assert_contains "$with" 'External control detected'
  assert_contains "$with" 'Cue: Fixed person'
  assert_not_contains "$with" 'lease'
  # v1.10.3 sent the requests directly and had no checks.
  lease_setup
  _api_camera_write() { shift; "$@"; }
  lease_blocks_patrol() { return 1; }
  lease_manual_store() { _lease_uptime; _MANUAL_UNTIL=$(( _LEASE_NOW_MS / 1000 + $3 )); }
  _patrol_lease_gate() { return 1; }
  _patrol_lease_init() { :; }
  run lease_patrol
  [ "$output" = "$with" ]
  [ "$(writes)" = "$with_writes" ]
}

@test "a lease in a dwell pauses patrol also while the camera state is not readable" {
  LEASE_CONFIG='{"dwell_seconds":60,"ptz_settle_seconds":2}'
  at() {
    case "$1" in
      1008) printf 'not json' > "$STATE" ;;
      1014) lease_ssh "acquire $CAM 15 tracker" > /dev/null ;;
    esac
  }
  LEASE_LIMIT=1036
  run lease_patrol
  # A failed read has two attempts of 3 seconds, and the poll interval is 5 seconds.
  local held; held=$(sed -n "s/^\([0-9]*\) .*$HELD.*/\1/p" <<< "$output")
  [ -n "$held" ]
  (( held <= 1025 ))
}

@test "the end of a lease removes the move baseline from before it" {
  local cam_id=$CAM cam_name=Eye lease_ended_at=0 external_control_until=0 sched_home=false expected_pan=5 goto_start=1/2/3
  _patrol_lease_init
  _MOVE_BASELINE=1700000000000 _MOVE_VALUE=1700000010000 _LAST_LIVE_POSITION=1/2/3
  lease_person_moved
  lease_ssh "acquire $CAM 10 tracker"; lease_ssh "release $CAM 1"
  _patrol_lease_gate
  [ -z "$_MOVE_BASELINE" ]
  ! lease_person_moved || false
  [ "$expected_pan" -eq -1 ]
  [ -z "$goto_start$_LAST_LIVE_POSITION" ]
}
