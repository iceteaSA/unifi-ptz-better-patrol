#!/usr/bin/env bats

load hold_homeview_helper

@test "drift publishes its existing HomeView read and clears it on unread or failed paths" {
  run hold_globals_probe
  [ "$status" -eq 0 ]
  assert_contains "$output" '__known_home=8500/10200/250'
  assert_contains "$output" '__unread_home=-1/-1/-1'
  assert_contains "$output" '__failed_home=-1/-1/-1'
  assert_contains "$output" '__home_requests=2'
}

@test "normal-dwell hold ends after two HomeView polls before its deadline" {
  run hold_patrol_probe normal
  [ "$status" -eq 0 ]
  assert_contains "$output" '__hold_start origin=normal now=1020 target=8500/10200/250 deadline=1140'
  assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
  assert_contains "$output" '__next_goto=0 now=1025 hold_reads=2 home_reads=2'
  assert_not_contains "$output" 'Manual control hold expired'
  [[ "$output" == *'__state=holding_manual'*'Camera returned to its HomeView — ending manual hold'*'__state=patrolling'*'__next_goto=0'* ]]
}

@test "an off-HomeView hold poll resets the consecutive-match streak" {
  run hold_patrol_probe normal "$HOLD_HERE" "$HOLD_OFF" "$HOLD_HERE" "$HOLD_HERE"
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
  assert_contains "$output" '__next_goto=0 now=1035 hold_reads=4 home_reads=2'
}

@test "a still camera with unknown HomeView keeps the original manual hold deadline" {
  local mode
  for mode in failed malformed; do
    HOLD_HOME_CODE=503
    if [[ "$mode" == malformed ]]; then
      HOLD_HOME_CODE=200
      HOLD_HOME_BODY='{"ptz":{"pan":8500,"tilt":10200}}'
    fi
    run hold_patrol_probe normal "$HOLD_OFF"
    [ "$status" -eq 0 ]
    assert_contains "$output" '__hold_start origin=normal now=1020 target=-1/-1/-1 deadline=1140'
    assert_contains "$output" '__next_goto=0 now=1140 hold_reads=24 home_reads=2'
    assert_contains "$output" 'Manual control hold expired after 120s — resuming patrol'
    assert_not_contains "$output" 'ending manual hold'
    assert_not_contains "$output" 'extending hold'
  done
}

@test "continuous movement extends a manual hold until 120 seconds after the last move" {
  local HOLD_HOME_CODE=503 i
  local -a positions=()
  for (( i=0; i<28; i++ )); do
    if (( i % 2 )); then positions+=("$HOLD_OFF"); else positions+=("$HOLD_HERE"); fi
  done
  run hold_patrol_probe normal "${positions[@]}"
  [ "$status" -eq 0 ]
  assert_contains "$output" 'info: Manual control continues — extending hold'
  assert_not_contains "$output" 'ending manual hold'
  [[ "$output" != *'extending hold'*'extending hold'* ]]
  assert_contains "$output" '__hold_position=28 now=1155'
  assert_contains "$output" 'Manual control hold expired after 255s — resuming patrol'
  assert_contains "$output" '__next_goto=0 now=1275 hold_reads=51 home_reads=2'
}

@test "unreadable hold polls neither extend nor release the hold" {
  run hold_patrol_probe normal "$HOLD_OFF" __FAIL__ $'bad\t10200\t250' $'-1\t-1\t-1' "$HOLD_HERE"$'\t0' "$HOLD_HERE"$'\n0' ''
  assert_not_contains "$output" 'extending hold'
  assert_not_contains "$output" 'ending manual hold'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Manual control hold expired after 120s — resuming patrol'
  assert_contains "$output" '__next_goto=0 now=1140 hold_reads=24 home_reads=2'
}

@test "movement compares with the last valid poll after an unreadable poll" {
  run hold_patrol_probe normal "$HOLD_OFF" __FAIL__ $'9100\t10200\t250'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'info: Manual control continues — extending hold'
  assert_contains "$output" 'Manual control hold expired after 130s — resuming patrol'
  assert_contains "$output" '__next_goto=0 now=1150 hold_reads=26 home_reads=2'
}

@test "movement at or below every drift threshold does not extend a manual hold" {
  run hold_patrol_probe normal "$HOLD_OFF" $'8950\t10350\t275' $'9150\t10550\t305'
  assert_not_contains "$output" 'extending hold'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Manual control hold expired after 120s — resuming patrol'
  assert_contains "$output" '__next_goto=0 now=1140 hold_reads=24 home_reads=2'
}

@test "movement beyond the tilt or zoom threshold alone extends a manual hold" {
  local position
  for position in $'8800\t9999\t250' $'8800\t10200\t281'; do
    run hold_patrol_probe normal "$HOLD_OFF" "$position"
    [ "$status" -eq 0 ]
    assert_contains "$output" 'info: Manual control continues — extending hold'
    assert_contains "$output" 'Manual control hold expired after 125s — resuming patrol'
    assert_contains "$output" '__next_goto=0 now=1145 hold_reads=25 home_reads=2'
  done
}

@test "HomeView releases a manual hold even after movement extends it" {
  run hold_patrol_probe normal "$HOLD_OFF" "$HOLD_HERE" "$HOLD_HERE"
  [ "$status" -eq 0 ]
  [[ "$output" == *'extending hold'*'Camera returned to its HomeView — ending manual hold'* ]]
  assert_not_contains "$output" 'Manual control hold expired'
  assert_contains "$output" '__next_goto=0 now=1030 hold_reads=3 home_reads=2'

  run hold_patrol_probe normal $'8300\t10200\t250' $'8700\t10200\t250'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
  assert_not_contains "$output" 'extending hold'
  assert_contains "$output" '__next_goto=0 now=1025 hold_reads=2 home_reads=2'
}

@test "each manual hold start clears the previous position before the first poll" {
  local HOLD_SEED_PREVIOUS=1 origin
  for origin in normal top home; do
    run hold_patrol_probe "$origin" "$HOLD_HERE" "$HOLD_HERE"
    [ "$status" -eq 0 ]
    assert_contains "$output" "__hold_start origin=$origin"
    assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
    assert_not_contains "$output" 'extending hold'
  done
}

@test "failed or nonnumeric hold reads reset the HomeView match streak" {
  local bad
  for bad in __FAIL__ $'bad\t10200\t250' $'-1\t-1\t-1' ''; do
    run hold_patrol_probe normal "$HOLD_HERE" "$bad" "$HOLD_HERE" "$HOLD_HERE"
    [ "$status" -eq 0 ]
    assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
    assert_contains "$output" '__next_goto=0 now=1035 hold_reads=4 home_reads=2'
  done
}

@test "hold release accepts positions just inside every positive and negative threshold" {
  local position
  for position in $'8699\t10200\t250' $'8301\t10200\t250' $'8500\t10399\t250' $'8500\t10001\t250' $'8500\t10200\t279' $'8500\t10200\t221'; do
    run hold_patrol_probe normal "$position" "$position"
    [ "$status" -eq 0 ]
    assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
    assert_contains "$output" '__next_goto=0 now=1025 hold_reads=2 home_reads=2'
  done
}

@test "hold release includes exact HomeView threshold boundaries on all axes" {
  local position
  for position in $'8700\t10400\t280' $'8300\t10000\t220'; do
    run hold_patrol_probe normal "$position" "$position"
    [ "$status" -eq 0 ]
    assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
    assert_contains "$output" '__next_goto=0 now=1025 hold_reads=2 home_reads=2'
  done
}

@test "a position just outside any HomeView threshold keeps the full hold" {
  local position
  for position in $'8701\t10200\t250' $'8299\t10200\t250' $'8500\t10401\t250' $'8500\t9999\t250' $'8500\t10200\t281' $'8500\t10200\t219'; do
    run hold_patrol_probe normal "$position"
    [ "$status" -eq 0 ]
    assert_contains "$output" '__next_goto=0 now=1140 hold_reads=24 home_reads=2'
    assert_contains "$output" 'Manual control hold expired after 120s — resuming patrol'
    assert_not_contains "$output" 'ending manual hold'
  done
}

@test "home-dwell hold passes its cached HomeView target through caller scope" {
  run hold_patrol_probe home
  [ "$status" -eq 0 ]
  assert_contains "$output" 'External control detected during home dwell'
  assert_contains "$output" '__hold_start origin=home now=1060 target=8500/10200/250 deadline=1180'
  assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
  assert_contains "$output" '__next_goto=0 now=1065 hold_reads=2 home_reads=2'
}

@test "top-of-loop hold passes its cached HomeView target" {
  run hold_patrol_probe top
  [ "$status" -eq 0 ]
  assert_contains "$output" '__hold_start origin=top now=1015 target=8500/10200/250 deadline=1135'
  assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
  assert_contains "$output" '__next_goto=4 now=1025 hold_reads=2 home_reads=2'
}

@test "early HomeView release clears stale expected positions and drift state before classification" {
  run hold_patrol_probe normal
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
  assert_contains "$output" '__classify now=1025 expected=-1/-1/-1 acquisition=acquiring/0 drift=0/0/0'
  assert_contains "$output" '__next_goto=0 now=1025 hold_reads=2 home_reads=2 expected=-1/-1/-1 acquisition=acquiring/0'
  assert_not_contains "$output" 'Manual control hold expired'
}

@test "early HomeView release does not use the old goto start in any manual hold path" {
  local HOLD_RETRY_AFTER_RELEASE=1 origin slot
  for origin in normal top home; do
    slot=0
    [[ "$origin" != top ]] || slot=4
    run hold_patrol_probe "$origin"
    assert_contains "$output" "__hold_start origin=$origin"
    assert_contains "$output" 'Camera returned to its HomeView — ending manual hold'
    assert_not_contains "$output" 'Outside goto envelope'
    assert_contains "$output" 'Goto target not acquired — live pan=8500 tilt=10600 zoom=250'
    assert_contains "$output" "__retry_goto=$slot failed=1"
    assert_contains "$output" "Re-issued goto for slot $slot after failed execution"
  done
}
