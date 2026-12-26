#!/usr/bin/env bats

load preset_refresh_helper

@test "an empty preset list is read again each minute until it has positions" {
  REFRESH_FAILS='1 2'
  run refresh_probe 1200
  assert_contains "$output" '__end gotos='
  assert_contains "$output" 'Preset list changed in Protect — using the new positions'
  assert_contains "$output" 'Goto target acquired after 2 consecutive position reads'
  assert_contains "$(move_file)" 'confirmed=position'
  [[ "$output" == *'__reads=1000 1060 1120' ]]
}

@test "a list with positions is read again once an hour" {
  run refresh_probe 8300
  assert_contains "$output" '__end gotos='
  assert_not_contains "$output" 'Preset list changed'
  [[ "$output" == *'__reads=1000 4600 8200' ]]
}

@test "a failed hourly read keeps the old positions" {
  REFRESH_FAILS=2
  run refresh_probe 4700
  assert_contains "$output" '__end gotos='
  assert_not_contains "$output" 'Preset list changed'
  [[ "$output" == *'__reads=1000 4600' ]]
  assert_contains "$(move_file)" 'confirmed=position'
  local moved
  moved=$(move_file)
  (( ${moved%% *} > 4600 ))
}

@test "a preset saved at a new view causes no retry and no manual hold" {
  local pan
  # 9000 is between the goto start and the old target. 20000 is outside of that range.
  for pan in 9000 20000; do
    REFRESH_MOVED_AT=1040 REFRESH_MOVED_PAN=$pan
    run refresh_probe 1500
    assert_contains "$output" '__end gotos='
    assert_contains "$output" 'Preset list changed in Protect — using the new positions'
    assert_contains "$output" "PTZ check: pan=$pan/$pan"
    assert_not_contains "$output" 'External control detected'
    assert_not_contains "$output" 'Re-issued goto'
    [[ "$output" == *'__reads=1000 1052' ]]
  done
}

@test "a moved preset is found by the first check after an unreadable dwell" {
  local pan
  for pan in 9000 20000; do
    REFRESH_MOVED_AT=1040 REFRESH_MOVED_PAN=$pan REFRESH_UNREADABLE=1
    run refresh_probe 1500
    assert_contains "$output" '__end gotos='
    assert_contains "$output" 'No successful activity checks during dwell — holding patrol'
    assert_contains "$output" 'Preset list changed in Protect — using the new positions'
    assert_not_contains "$output" 'External control detected'
    assert_not_contains "$output" 'Re-issued goto'
    [[ "$output" == *'__reads=1000 1065' ]]
  done
}

@test "gotos that are not acquired cause at most one extra read in an hour" {
  MOVE_POSITION_OFFSET=1500
  run refresh_probe 4500
  assert_contains "$output" '__end gotos='
  assert_contains "$output" 'Goto target not acquired'
  assert_contains "$output" 'Re-issued goto'
  [[ "$output" == *'__reads=1000 1004' ]]
}

@test "a clock step back does not block the next preset read" {
  REFRESH_FAILS=1 REFRESH_STEP_AT=1024
  run refresh_probe 1060
  assert_contains "$output" '__end gotos='
  [[ "$output" == *'__reads=1000 524' ]]
}

@test "a change at a different preset does not delay the retry of a missed goto" {
  MOVE_POSITION_OFFSET=1500 REFRESH_MOVED_AT=1002
  run refresh_probe 1010
  assert_contains "$output" 'Preset list changed in Protect — using the new positions'
  assert_contains "$output" 'Re-issued goto for slot 0'
  assert_contains "$output" '__goto=0 now=1004'
}

@test "a refresh without usable coordinates for a slot keeps its target" {
  local slot0
  for slot0 in omit '{"slot":0,"pan":null,"tilt":null,"zoom":null},' '{"slot":0,"pan":7000,"tilt":10000,"zoom":null},' '{"slot":0,"pan":-1,"tilt":10000,"zoom":97},'; do
    rm -f "$GOOD_MOVE_DIR/cam-1"
    REFRESH_SLOT0=$slot0 MOVE_POSITION_OFFSET=1500 REFRESH_MOVED_AT=1002
    run refresh_probe 1100
    assert_contains "$output" '__end gotos='
    # Slot 4 did change, so the reply was used.
    assert_contains "$output" 'Preset list changed in Protect — using the new positions'
    assert_contains "$output" 'Re-issued goto for slot 0'
    assert_contains "$output" '__goto=0 now=1004'
    assert_contains "$output" 'advancing patrol'
    [ ! -e "$GOOD_MOVE_DIR/cam-1" ]
  done
}

@test "a missed goto uses positions from a fresh hourly read without a retry" {
  # The goto to slot 4 is at 4576. The camera is unreadable until the hourly read.
  REFRESH_UNREADABLE=1 REFRESH_UNREADABLE_FROM=4576 REFRESH_UNREADABLE_TO=4605
  REFRESH_MOVED_AT=4570
  run refresh_probe 4700
  assert_contains "$output" '__end gotos='
  assert_contains "$output" '__goto=4 now=4576'
  assert_contains "$output" 'Preset list changed in Protect — using the new positions'
  [[ "$output" == *'__reads=1000 4603' ]]
  assert_not_contains "$output" 'Re-issued goto'
  assert_not_contains "$output" 'External control detected'
}
