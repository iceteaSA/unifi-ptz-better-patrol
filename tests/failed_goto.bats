#!/usr/bin/env bats

load patrol_test_helper

setup() {
  _LOG_LEVEL=3
  PTZ_READS=()
  HOME_CAMERA_STATES=()
  PATROL_MODE=""
}

api_get_ptz_home() { printf '18362\t10914\t0\n'; }

@test "slot 3 tracker excursion starts a manual hold without re-issuing" {
  PTZ_READS=(
    $'18362\t10914\t0' $'18362\t10914\t0'
    $'25689\t9252\t89' $'25689\t9252\t89'
  )
  run patrol_probe 30 envelope-tracker

  local warning='[WARN] [Overwatch] Outside goto envelope — live pan=25689 tilt=9252 zoom=89, start pan=18362 tilt=10914 zoom=0, target pan=24619 tilt=9999 zoom=0; patrol will not re-issue'
  assert_contains "$output" "$warning"
  assert_not_contains "${output#*"$warning"}" 'Outside goto envelope'
  assert_contains "$output" 'External control detected — holding patrol for 120s'
  assert_contains "$output" '__hold_gotos=1 failed=0 home=18362/10914/0'
}

@test "pan-only excursion outside the goto envelope does not re-issue" {
  PTZ_READS=(
    $'18362\t10914\t0' $'18362\t10914\t0'
    $'671\t10733\t0' $'671\t10733\t0'
  )
  run patrol_probe 30 envelope-pan

  [ "$status" -eq 0 ]
  assert_contains "$output" 'Outside goto envelope — live pan=671 tilt=10733 zoom=0, start pan=18362 tilt=10914 zoom=0, target pan=13973 tilt=10733 zoom=0; patrol will not re-issue'
  assert_contains "$output" '__hold_gotos=1 failed=0 home=18362/10914/0'
  assert_not_contains "$output" '__retry_request='
}

@test "a goto across the pan seam is not judged by the linear pan range" {
  # Start 35000, target 1000: the direct path crosses 0/36000. A read on that
  # path (35500) is outside the linear range but is normal travel.
  PTZ_READS=(
    $'35000\t10733\t0' $'35000\t10733\t0'
    $'35500\t10733\t0'
  )
  run patrol_probe 30 envelope-seam

  [ "$status" -eq 0 ]
  assert_contains "$output" 'Goto target not acquired — live pan=35500 tilt=10733 zoom=0, target pan=1000 tilt=10733 zoom=0'
  assert_contains "$output" '__retry_request=/cameras/cam-1/ptz/goto/1 failed=1'
  assert_not_contains "$output" 'Outside goto envelope'
}

@test "partial pan move inside the goto envelope still re-issues" {
  PTZ_READS=(
    $'18362\t10914\t0' $'18362\t10914\t0'
    $'16000\t10800\t0'
  )
  run patrol_probe 30 envelope-pan

  [ "$status" -eq 0 ]
  assert_contains "$output" 'Goto target not acquired — live pan=16000 tilt=10800 zoom=0, target pan=13973 tilt=10733 zoom=0'
  assert_contains "$output" '__retry_request=/cameras/cam-1/ptz/goto/1 failed=1'
  assert_not_contains "$output" 'Outside goto envelope'
}

@test "acquiring HomeView match takes precedence over the goto envelope" {
  run external_probe $'18562\t10714\t30' 24619 9999 0 acquiring 1 21000/10000/80

  assert_contains "$output" '__external_status=1 magnitude=6057 reads=1 goto_failed=1 acquisition=acquiring/0'
  assert_contains "$output" 'Goto target not acquired — live pan=18562 tilt=10714 zoom=30'
}

@test "acquiring zoom-only excursion is drift, not failed execution" {
  run external_probe $'24619\t9999\t31' 24619 9999 0 acquiring 1 18362/10914/0

  assert_contains "$output" '__external_status=0 magnitude=31 reads=1 goto_failed=0 acquisition=acquiring/0'
  assert_contains "$output" 'PTZ drift detected: zoom(0→31)'
}

@test "acquiring tilt-only excursion is drift, not failed execution" {
  run external_probe $'24619\t11115\t0' 24619 9999 0 acquiring 1 18362/10914/0

  assert_contains "$output" '__external_status=0 magnitude=1116 reads=1 goto_failed=0 acquisition=acquiring/0'
  assert_contains "$output" 'PTZ drift detected: tilt(9999→11115)'
}

@test "acquiring excursion with unknown start remains a failed goto" {
  run external_probe $'25689\t9252\t89' 24619 9999 0 acquiring 1

  assert_contains "$output" '__external_status=1 magnitude=1070 reads=1 goto_failed=1 acquisition=acquiring/0'
  assert_contains "$output" 'Goto target not acquired — live pan=25689 tilt=9252 zoom=89'
}

goto_start_probe() {
  local last_goto_ts=1000 goto_start=""
  local _LAST_LIVE_POSITION=18362/10914/0 _LAST_LIVE_POSITION_TS=$1
  _patrol_record_goto_start
  printf '__goto_start=%s pending=%s\n' "${goto_start:-unknown}" "${_LAST_LIVE_POSITION:-empty}"
}

@test "goto start reuses a position no more than thirty seconds old only once" {
  run goto_start_probe 970
  assert_contains "$output" '__goto_start=18362/10914/0 pending=empty'
  run goto_start_probe 969
  assert_contains "$output" '__goto_start=unknown pending=empty'
}

@test "off-target acquiring position is a failed goto, not external control" {
  run external_probe $'7200\t10400\t97' 11600 10400 97 acquiring 0

  [ "$status" -eq 1 ]
  assert_contains "$output" "__external_status=1"
  assert_contains "$output" "goto_failed=1"
  assert_not_contains "$output" "PTZ drift detected"
}

@test "position near neither preset remains external control" {
  run external_probe $'19000\t10400\t97' 11600 10400 97 7100 10400 97

  [ "$status" -eq 0 ]
  assert_contains "$output" "__external_status=0"
  assert_contains "$output" "goto_failed=0"
  assert_contains "$output" "PTZ drift detected"
}

@test "acquiring target sample advances the acquisition streak" {
  run external_probe $'11600\t10400\t97' 11600 10400 97 acquiring 1

  [ "$status" -eq 1 ]
  assert_contains "$output" "__external_status=1"
  assert_contains "$output" "goto_failed=0"
  assert_contains "$output" "acquisition=acquired/2"
}

@test "acquired departure remains external control" {
  run external_probe $'19000\t10400\t97' 11600 10400 97 acquired 2

  [ "$status" -eq 0 ]
  assert_contains "$output" "__external_status=0"
  assert_contains "$output" "goto_failed=0"
  assert_contains "$output" "PTZ drift detected"
}

@test "partial goto at 8800 is not external control" {
  run external_probe $'8800\t10200\t67' 11600 10400 97 acquiring 0 7100/10400/97

  [ "$status" -eq 1 ]
  assert_contains "$output" "__external_status=1"
  assert_contains "$output" "goto_failed=1"
  assert_contains "$output" 'Goto target not acquired — live pan=8800 tilt=10200 zoom=67'
}

@test "uncommanded drift remains external control" {
  run external_probe $'7200\t10400\t97' 11600 10400 97 none 0

  [ "$status" -eq 0 ]
  assert_contains "$output" "__external_status=0"
  assert_contains "$output" "goto_failed=0"
}

@test "failed position read produces neither hold nor failed-goto flag" {
  run external_probe "" 11600 10400 97 acquiring 0

  [ "$status" -eq 1 ]
  assert_contains "$output" "__external_status=1"
  assert_contains "$output" "goto_failed=0"
}

@test "malformed position response produces neither hold nor failed-goto flag" {
  run external_probe malformed 11600 10400 97 acquiring 0

  [ "$status" -eq 1 ]
  assert_contains "$output" "__external_status=1"
  assert_contains "$output" "goto_failed=0"
}

@test "failed-goto side channel resets before the next position check" {
  run goto_failure_reset_probe

  [ "$status" -eq 0 ]
  assert_contains "$output" "__reset_first=1/1 second=0/0 reads=2"
}

@test "bounded failed-goto retries advance the patrol" {
  PTZ_READS=(
    $'7100\t10400\t97'
    $'7100\t10400\t97'
    $'7100\t10400\t97'
    $'7100\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
    $'7200\t10400\t97'
  )

  run patrol_probe 60 failed-goto

  [ "$status" -eq 0 ]
  assert_contains "$output" "__goto_advanced=1 gotos=5"
  assert_not_contains "$output" "__external_hold=1"
}
