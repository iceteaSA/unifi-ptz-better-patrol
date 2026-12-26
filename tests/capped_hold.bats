#!/usr/bin/env bats

load capped_hold_helper

@test "continuous motion at one slot advances to the next slot at the cap" {
  CAPPED_AT=4
  run capped_probe '{}' 5
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Max wait (10s) hit on motion only — advancing anyway'
  [ "$(capped_gotos)" = ' 0 4 2 0 4' ]
}

@test "continuous smart detection at one slot advances to the next slot at the cap" {
  CAPPED_AT=4 CAPPED_REASON=smart
  run capped_probe '{"max_tracking_wait":300}' 5
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Max smart wait (10s) hit while smart active — advancing anyway'
  [ "$(capped_gotos)" = ' 0 4 2 0 4' ]
}

@test "motion at every slot still visits all slots" {
  CAPPED_AT='0 4 2'
  run capped_probe '{}' 7
  [ "$status" -eq 0 ]
  [ "$(capped_gotos)" = ' 0 4 2 0 4 2 0' ]
}

@test "a hold that clears before the cap returns to the interrupted slot" {
  CAPPED_AT=4 CAPPED_UNTIL=1013
  run capped_probe '{}' 4
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Activity hold ended after 5s'
  assert_not_contains "$output" 'advancing anyway'
  [ "$(capped_gotos)" = ' 0 4 4 2' ]
}

@test "a capped hold at home does not skip the first slot" {
  CAPPED_AT=-1
  run capped_probe '{"home_between_cycles":true}' 6
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Activity during home dwell — holding'
  assert_contains "$output" 'advancing anyway'
  [ "$(capped_gotos)" = ' 0 4 2 -1 0 4' ]
}

@test "a capped hold at the last slot keeps the home visit between cycles" {
  CAPPED_AT=2
  run capped_probe '{"home_between_cycles":true}' 5
  [ "$status" -eq 0 ]
  assert_contains "$output" 'advancing anyway'
  [ "$(capped_gotos)" = ' 0 4 2 -1 0' ]
}

@test "a capped hold after a rejected goto does not repeat the rejected slot" {
  CAPPED_AT=0 FIELD_REJECT_SLOT=4 FIELD_REJECT_CODE=500
  run capped_probe '{}' 4
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Unexpected HTTP 500 on goto slot 4'
  [ "$(capped_gotos)" = ' 0 4 2 0' ]
}
