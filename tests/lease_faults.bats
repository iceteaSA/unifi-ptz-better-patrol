#!/usr/bin/env bats

load lease_helper

setup() { lease_setup; }

HELD='lease 1 held by tracker — patrol paused'
ENDED='lease 1 ended — patrol resumes'
CUE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"cues":[{"camera_id":"fixed1","slot":2,"hold_seconds":30,"cooldown_seconds":90}]}'

# The caller-scope variables of patrol_camera that the gate and the cue poll use.
gate_state() {
  cam_id=$CAM cam_name=Eye lease_ended_at=0 lease_event_bound=0 external_control_until=0 sched_home=false manual_hold=120 manual_reason=drift
  last_commanded_slot=0 cue_pending=-1 cue_poll_failed=0 nadir_event_cutoff=0 cue_query='&cameras=fixed1' cue_no_goto=0
  cue_camera_ids=(fixed1) cue_slots=(2) cue_types=($'\t"person"\t') cue_holds=(10) cue_cooldowns=(0) cue_names=(Fixed) cue_until=(0) cue_zones=("")
  declare -gA cue_seen=() cue_zone_labels=()
}
state_poll() { api_get_camera_state "$CAM"; is_tracking "$CAM" 15 0 0 "$_CACHED_CAM_STATE" || true; }

# --- A lease that patrol cannot judge ---

@test "an unreadable uptime under a lease keeps patrol paused and sends no write" {
  at() {
    case "$1" in
      1005) lease_ssh "acquire $CAM 10 tracker" > /dev/null; break_uptime ;;
      1025) repair_uptime ;;
    esac
  }
  LEASE_LIMIT=1040
  run lease_patrol
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ -z "$(writes_between 1005 1024)" ]
  [ -n "$(writes_between 1025 1028)" ]
}

@test "an unreadable uptime refuses a write in each process and marks no lease as known" {
  gate_state
  _patrol_lease_init
  lease_ssh "acquire $CAM 10 tracker"
  break_uptime
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = leased ]
  ! lease_commit_end "$CAM" || false
  [ "$_LEASE_SEEN" = 0 ]
  _LEASE_SEEN=""
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = leased ]
  [ -z "$(writes)" ]
}

@test "an unreadable uptime does not stop patrol for a lease that it saw at its end" {
  gate_state
  lease_ssh "acquire $CAM 5 tracker"
  set_up 1010
  _patrol_lease_init
  [ "$_LEASE_SEEN" = 1 ]
  break_uptime
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = 200 ]
}

@test "a patrol start with an unreadable uptime keeps the lease visible" {
  gate_state
  lease_ssh "acquire $CAM 5 tracker"
  break_uptime
  _patrol_lease_init
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = leased ]
  set_up 1010; repair_uptime
  [ "$(api_post "/cameras/$CAM/ptz/goto/1")" = leased ]
  _patrol_lease_gate
  [ "$_LEASE_SEEN" = 1 ]
  [ "$lease_ended_at" -eq 1005000 ]
}

@test "a lock error in patrol refuses the write with a log line, also without a lease" {
  local code
  for code in 71 127; do
    eval "flock() { return $code; }"
    _LEASE_SEEN=0
    local rc=0
    api_post "/cameras/$CAM/ptz/goto/1" > "$BATS_TEST_TMPDIR/code" 2> "$BATS_TEST_TMPDIR/log" || rc=$?
    [ "$rc" -eq 1 ]
    [ "$(< "$BATS_TEST_TMPDIR/code")" = 000 ]
    assert_contains "$(< "$BATS_TEST_TMPDIR/log")" "Cannot lock the camera in $LEASE_DIR — write not sent"
    [ -z "$(writes)" ]
  done
  # lease.sh gives no lease for this id.
  [ "$(api_post '/cameras/cam1/ptz/goto/1')" = 200 ]
}

@test "a lock error at the end of a lease keeps patrol paused until the lock works" {
  gate_state
  _patrol_lease_init
  lease_ssh "acquire $CAM 5 tracker"
  set_up 1006
  flock() { return 71; }
  at() { if (( $1 == 1017 )); then unset -f flock; fi; }
  _patrol_lease_gate > "$BATS_TEST_TMPDIR/log"
  lease_up
  [ "$LEASE_UP" -ge 1017 ]
  [ "$(grep -c 'patrol stays paused' "$BATS_TEST_TMPDIR/log")" -eq 1 ]
  [ "$(grep -c "$ENDED" "$BATS_TEST_TMPDIR/log")" -eq 1 ]
}

# --- Reconciliation ---

@test "a new lease during the end of the last one stays unknown until its own end" {
  gate_state
  _patrol_lease_init
  lease_ssh "acquire $CAM 10 tracker"; lease_ssh "release $CAM 1"
  local definition; definition=$(declare -f lease_held)
  eval "${definition/#lease_held/real_lease_held}"
  # The new lease comes after the last check that patrol does without the lock.
  lease_held() {
    local rc=0
    real_lease_held "$@" || rc=$?
    (( rc == 0 )) || printf 'x' >> "$BATS_TEST_TMPDIR/free"
    if (( rc != 0 )) && [[ "$(< "$BATS_TEST_TMPDIR/free")" == xx ]]; then
      lease_ssh "acquire $CAM 10 next" > "$BATS_TEST_TMPDIR/next"
      [[ "$_LEASE_SEEN" == 0 ]] || printf 'known too early\n'
    fi
    return "$rc"
  }
  _patrol_lease_gate > "$BATS_TEST_TMPDIR/log"
  [ "$(< "$BATS_TEST_TMPDIR/next")" = 'ok 2 10000' ]
  lease_up
  [ "$LEASE_UP" -ge 1010 ]
  assert_not_contains "$(< "$BATS_TEST_TMPDIR/log")" 'known too early'
  assert_contains "$(< "$BATS_TEST_TMPDIR/log")" 'lease 2 held by next — patrol paused'
  assert_contains "$(< "$BATS_TEST_TMPDIR/log")" 'lease 2 ended — patrol resumes'
  [ "$_LEASE_SEEN" = 2 ]
  [ "$lease_ended_at" -eq 1010000 ]
  event_at 1005
  ! _patrol_poll_cues || false
}

@test "the end of a lease is read and stored in the lock" {
  gate_state
  _patrol_lease_init
  lease_ssh "acquire $CAM 5 tracker"
  set_up 1006
  local definition; definition=$(declare -f lease_commit_end)
  eval "${definition/#lease_commit_end/real_commit_end}"
  lease_commit_end() {
    lease_ssh "acquire $CAM 5 next" > "$BATS_TEST_TMPDIR/next" || true
    real_commit_end "$@"
  }
  _patrol_lease_gate > /dev/null
  [ "$(< "$BATS_TEST_TMPDIR/next")" = 'error busy' ]
  [ "$_LEASE_SEEN" = 1 ]
}

# --- Cues after a lease ---

@test "a step back of the wall clock after a release does not make an old event new" {
  gate_state
  lease_ssh "acquire $CAM 15 tracker"
  set_up 1008; event_at 1008
  set_up 1009; lease_ssh "release $CAM 1"
  printf '999995\n' > "$WALL_FILE"
  set_up 1018
  _patrol_lease_init
  ! _patrol_poll_cues > "$BATS_TEST_TMPDIR/log" || false
  assert_contains "$(< "$BATS_TEST_TMPDIR/log")" 'reason=before-lease-end'
  event_at 1017
  _patrol_poll_cues
}

@test "a step back in the lease does not make an old event new, for a release and an expiry" {
  local end
  for end in release expiry; do
    lease_setup; rm -rf "$LEASE_DIR"; gate_state
    lease_ssh "acquire $CAM 10 tracker"
    set_up 1003; event_at 1003
    printf '999995\n' > "$WALL_FILE"
    set_up 1004; lease_ssh "renew $CAM 1 5"
    if [[ "$end" == release ]]; then set_up 1005; lease_ssh "release $CAM 1"; fi
    set_up 1010
    _patrol_lease_init
    ! _patrol_poll_cues > /dev/null || false
  done
}

@test "a step forward after a release keeps old events old and new events new" {
  gate_state
  lease_ssh "acquire $CAM 15 tracker"
  set_up 1008; event_at 1008
  set_up 1009; lease_ssh "release $CAM 1"
  _patrol_lease_init
  printf '1000050\n' > "$WALL_FILE"
  set_up 1012
  ! _patrol_poll_cues > /dev/null || false
  # A store in the changed clock can get this time for an event of the lease.
  event_at 1008
  ! _patrol_poll_cues > /dev/null || false
  event_at 1011
  _patrol_poll_cues
}

@test "a cue from before a lease has no cooldown after the lease" {
  LEASE_CONFIG=$CUE_CONFIG
  at() {
    case "$1" in
      1003) event_at 1003 ;;
      1012) lease_ssh "acquire $CAM 6 tracker" > /dev/null; tracker_move 20000 ;;
      1020) event_at 1020 ;;
    esac
  }
  LEASE_LIMIT=1040
  run lease_patrol
  assert_contains "$output" "$ENDED"
  [ "$(count_lines "$output" 'Cue: Fixed person')" -eq 2 ]
  assert_contains "$(writes_between 1020 1024)" 'goto/2'
}

# --- Loops that read the position ---

@test "nadir samples stop at the first sleep that ends in a lease" {
  gate_state
  local nadir_home_known=1 nadir_home_pan=30000 nadir_home_tilt=100 nadir_home_zoom=0 nadir_pan=0 nadir_tilt=0 nadir_zoom=0 nadir_sample_at=0
  local -a nadir_ring=()
  local definition; definition=$(declare -f curl)
  eval "${definition/#curl/fake_curl}"
  curl() { lease_up; printf '%s GET\n' "$LEASE_UP" >> "$TRACE"; fake_curl "$@"; }
  _patrol_lease_init
  at() { if (( $1 == 1002 )); then lease_ssh "acquire $CAM 10 tracker" > /dev/null; fi; }
  local rc=0
  _patrol_nadir_wait || rc=$?
  [ "$rc" -eq 1 ]
  [ "$(writes)" = '1001 GET' ]
  lease_up; [ "$LEASE_UP" -eq 1002 ]
}

@test "the startup settle loop stops for a lease and starts again after it" {
  gate_state
  local definition; definition=$(declare -f curl)
  eval "${definition/#curl/fake_curl}"
  # The camera is at a new position in each read, so that it does not settle.
  curl() {
    lease_up
    if [[ "$*" == *ptz/position* ]]; then
      printf '%s GET\n' "$LEASE_UP" >> "$TRACE"
      if (( LEASE_UP < 1013 )); then printf 'x' >> "$BATS_TEST_TMPDIR/moves"; tracker_move "$(( 1000 * $(stat -c %s "$BATS_TEST_TMPDIR/moves") ))"; fi
    fi
    fake_curl "$@"
  }
  at() { if (( $1 == 1003 )); then lease_ssh "acquire $CAM 10 tracker" > /dev/null; fi; }
  LEASE_LIMIT=1020
  run lease_patrol
  [ "$(count_lines "$output" "$HELD")" -eq 1 ]
  [ "$(count_lines "$output" "$ENDED")" -eq 1 ]
  [ -z "$(writes_between 1003 1012)" ]
  assert_contains "${output#*"$ENDED"}" 'Camera settled before patrol start'
}

# --- Proof of a person ---

@test "a reply without a number does not become the baseline and removes the last proof" {
  local cam_id=$CAM cam_name=Eye value
  for value in null '"2026"' -5; do
    lease_setup
    _lease_note_command
    set_up 1003; move_value "$value"; state_poll
    [ -z "$_MOVE_BASELINE" ]
    set_up 1004; move_value 1700000000000; state_poll
    [ "$_MOVE_BASELINE" = 1700000000000 ]
    ! lease_person_moved || false
    set_up 1005; move_value 1700000010000; state_poll
    lease_person_moved
    set_up 1006; move_value "$value"; state_poll
    [ "$_MOVE_BASELINE" = 1700000000000 ]
    ! lease_person_moved || false
  done
}

@test "a person who moves the camera in a hold for drift changes the reason to moved" {
  move_value 1700000000000
  at() {
    case "$1" in
      1006) tracker_move 20000 ;;
      1016) cp "$MANUAL_DIR/$CAM" "$BATS_TEST_TMPDIR/first" ;;
      1018) move_value 1700000010000; tracker_move 24000 ;;
      1025) lease_ssh "acquire $CAM 5 tracker" > "$BATS_TEST_TMPDIR/answer" || true ;;
    esac
  }
  LEASE_LIMIT=1030
  run lease_patrol
  assert_contains "$(< "$BATS_TEST_TMPDIR/first")" 'reason=drift'
  assert_contains "$(< "$BATS_TEST_TMPDIR/answer")" 'refused manual '
  assert_contains "$(< "$MANUAL_DIR/$CAM")" 'reason=moved'
}

@test "a move in a hold for drift without proof keeps the reason, and only a move causes a read" {
  local definition; definition=$(declare -f curl)
  eval "${definition/#curl/fake_curl}"
  curl() {
    lease_up
    [[ "$*" != *"/cameras/$CAM" ]] && [[ "$*" != *"/cameras/$CAM "* ]] || printf '%s STATE\n' "$LEASE_UP" >> "$BATS_TEST_TMPDIR/reads"
    fake_curl "$@"
  }
  move_value 1700000000000
  at() {
    case "$1" in
      1006) tracker_move 20000 ;;
      1022) tracker_move 24000 ;;
      1032) move_value 1700000010000; tracker_move 28000 ;;
      1042) tracker_move 20000 ;;
      1030) cp "$MANUAL_DIR/$CAM" "$BATS_TEST_TMPDIR/second" ;;
    esac
  }
  LEASE_LIMIT=1055
  run lease_patrol
  assert_contains "$(< "$BATS_TEST_TMPDIR/second")" 'reason=drift'
  assert_contains "$(< "$MANUAL_DIR/$CAM")" 'reason=moved'
  # One read for each of the two moves without proof, and none after the proof.
  local start; start=$(sed -n 's/^\([0-9]*\) .*External control detected.*/\1/p' <<< "$output")
  local at rest count=0
  while read -r at rest; do if (( at > start )); then count=$(( count + 1 )); fi; done < "$BATS_TEST_TMPDIR/reads"
  [ "$count" -eq 2 ]
}

# --- One clock for the manual hold ---

@test "a step of the wall clock does not change the end of a manual hold" {
  local step
  for step in 1001000 999000; do
    lease_setup; rm -rf "$MANUAL_DIR" "$LEASE_DIR"
    move_value 1700000000000
    eval "at() {
      case \"\$1\" in
        1006) move_value 1700000010000; tracker_move 24000 ;;
        1017) printf '$step\n' > \"\$WALL_FILE\" ;;
        1025|1124) lease_ssh \"acquire \$CAM 5 tracker\" > \"\$BATS_TEST_TMPDIR/answer-\$1\" || true ;;
      esac
    }"
    LEASE_LIMIT=1145
    run lease_patrol
    assert_contains "$(< "$BATS_TEST_TMPDIR/answer-1025")" 'refused manual '
    assert_contains "$(< "$BATS_TEST_TMPDIR/answer-1124")" 'refused manual '
    [ "$(count_lines "$output" 'Manual control hold expired after 120s')" -eq 1 ]
    [ ! -e "$MANUAL_DIR/$CAM" ]
  done
}

@test "the hold and its file end at the same uptime, also with a fraction of a second" {
  gate_state
  builtin printf '1000.37 1.00\n' > "$UPTIME_FILE"
  _patrol_start_manual_hold
  [ "$(< "$MANUAL_DIR/$CAM")" = "expires=$(( external_control_until * 1000 )) reason=drift" ]
  [ "$external_control_until" -eq 1121 ]
  local hold_left
  builtin printf '1120.99 1.00\n' > "$UPTIME_FILE"
  _patrol_manual_hold_active
  builtin printf '1121.00 1.00\n' > "$UPTIME_FILE"
  ! _patrol_manual_hold_active || false
}

@test "a manual hold that starts with an unreadable uptime continues and gets its end later" {
  gate_state
  break_uptime
  _patrol_start_manual_hold > /dev/null
  local hold_left
  _patrol_manual_hold_active
  [ ! -e "$MANUAL_DIR/$CAM" ]
  set_up 1010; repair_uptime
  _patrol_manual_hold_active
  [ "$external_control_until" -eq 1130 ]
  [ "$(< "$MANUAL_DIR/$CAM")" = 'expires=1130000 reason=drift' ]
}

# --- Input and camera data ---

@test "each argument must be one word of the request" {
  local script="$BATS_TEST_DIRNAME/../lease.sh"
  run bash "$script" acquire "$CAM 10" tracker
  [ "$status" -eq 2 ]; [ "$output" = 'error bad request' ]
  run bash "$script" "acquire $CAM 10 tracker"
  [ "$status" -eq 2 ]
  run bash "$script" acquire "$CAM" 10 tracker ''
  [ "$status" -eq 2 ]
  run bash "$script" acquire "$CAM" 10 'a b'
  [ "$status" -eq 2 ]
  run bash "$script" acquire "$CAM" 10 $'tracker\n'
  [ "$status" -eq 2 ]
  run bash "$script" status "$CAM" ''
  [ "$status" -eq 2 ]
  run env SSH_ORIGINAL_COMMAND="status $CAM" bash "$script" ''
  [ "$status" -eq 2 ]
  [ ! -e "$LEASE_DIR/$CAM" ]
  run bash "$script" acquire "$CAM" 10 tracker
  [ "$status" -eq 0 ]
}

@test "a camera with an unusual ptz field keeps its name and has no move value" {
  local ptz
  for ptz in '"text"' null 5 '[1]' true '{}' '{"recentMoveAutoTrackResumeAtTs":"x"}'; do
    printf '{"id":"%s","name":"Eye Renamed","state":"CONNECTED","ptz":%s}' "$CAM" "$ptz" > "$STATE"
    state_poll > "$BATS_TEST_TMPDIR/log"
    [ "$_LAST_CAM_NAME" = 'Eye Renamed' ]
    [ "$_LAST_ACTIVITY_KNOWN" -eq 1 ]
    [ -z "$_MOVE_VALUE" ]
  done
}
