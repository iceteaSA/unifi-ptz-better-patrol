#!/usr/bin/env bats

load stale_smart_helper

@test "stale smart flag needs two spaced confirmations and patrol resumes" {
  run stale_hold_probe 0 160 smart-tracking 1 other expired
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Tracking/motion active — holding (tracking)'
  assert_contains "$output" '__events now=1060 url=/events?start=-2540000&end=1060000&types=smartDetectZone&cameras=cam-1'
  assert_contains "$output" '__events now=1120 url=/events?start=-2480000&end=1120000&types=smartDetectZone&cameras=cam-1'
  local warning='Protect reports smart detection with no open smart event for 120s — treating the flag as stale until it clears or a new smart event starts'
  assert_contains "$output" "$warning"
  [[ "$output" != *"$warning"*"$warning"* ]]
  [[ "$output" == *'__events now=1120'*"$warning"*'__events now=1125'* ]]
  assert_contains "$output" 'Tracking ended at pan 8500 tilt 10200 zoom 250'
  assert_contains "$output" 'Activity hold ended after 125s (tracking 125s, smart 0s, motion 0s)'
  assert_contains "$output" '__goto=0 now=1125 requests=3'
  assert_contains "$output" '__poll now=1130 rc=1 known=1 smart=0 tracking=0'
  assert_contains "$output" '__after_next requests=3'
}

@test "open event and exact 30-second end keep unlimited tracking hold" {
  run stale_hold_probe 0 190 smart-tracking 0 open recent open
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Activity hold ended after 190s (tracking 190s, smart 0s, motion 0s)'
  assert_contains "$output" '__goto=0 now=1190 requests=3'
  assert_not_contains "$output" 'treating the flag as stale'
  assert_not_contains "$output" 'advancing anyway'
}

@test "positive event check resets one negative check in a smart hold" {
  run stale_hold_probe 0 190 smart 0 none recent none
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Tracking/motion active — holding (smart)'
  assert_contains "$output" 'Activity hold ended after 190s (tracking 0s, smart 190s, motion 0s)'
  assert_contains "$output" '__goto=0 now=1190 requests=3'
  assert_not_contains "$output" 'treating the flag as stale'
}

@test "long tracking hold includes an open event that started two hours before the check" {
  run stale_hold_probe 0 9005 long 0
  [ "$status" -eq 0 ]
  assert_not_contains "$output" 'treating the flag as stale'
  assert_contains "$output" '__events now=10000 url=/events?start=880000&end=10000000&types=smartDetectZone&cameras=cam-1'
  assert_contains "$output" 'Activity hold ended after 9005s (tracking 9005s, smart 0s, motion 0s)'
  assert_contains "$output" '__goto=0 now=10005 requests=150'
}

@test "failed corroboration resets the count and warns once per failure episode" {
  run stale_hold_probe 0 370 smart 0 none http curl none empty documents
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Smart flag event check failed (HTTP 503, curl rc 0) — keeping activity hold'
  assert_contains "$output" 'Smart flag event check failed (HTTP 200, curl rc 0) — keeping activity hold'
  local warnings=${output//Smart flag event check failed/§}
  warnings=${warnings//[^§]/}
  [ "$warnings" = '§§' ]
  assert_not_contains "$output" 'treating the flag as stale'
  assert_contains "$output" 'Activity hold ended after 370s (tracking 0s, smart 370s, motion 0s)'
  assert_contains "$output" '__goto=0 now=1370 requests=6'
}

@test "a false flag clears the latch without an events request" {
  run stale_latch_probe clear
  [ "$status" -eq 0 ]
  assert_contains "$output" '[Overwatch] info: Protect smart flag cleared'
  assert_contains "$output" '__poll now=1125 rc=1 known=1 smart=0 tracking=0'
  assert_contains "$output" '__poll now=1130 rc=0 known=1 smart=1 tracking=1'
  assert_contains "$output" '__done latch=0 requests=0'
}

@test "only an open event starting after the latch time restores trust" {
  run stale_latch_probe new
  [ "$status" -eq 0 ]
  assert_contains "$output" '__poll now=1125 rc=1 known=1 smart=0 tracking=0'
  assert_contains "$output" '__poll now=1130 rc=1 known=1 smart=0 tracking=0'
  [[ "$output" == *'__events now=1135'*'[Overwatch] info: New smart event — trusting the smart flag again'*'__poll now=1135 rc=0 known=1 smart=1 tracking=1'* ]]
  assert_contains "$output" '__poll now=1140 rc=0 known=1 smart=1 tracking=1'
  assert_contains "$output" '__done latch=0 requests=2'
}

@test "failed latched polls keep ignoring smart with one warning per failure episode" {
  run stale_latch_probe fail
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Smart flag event check failed (HTTP 000, curl rc 28) — keeping stale flag ignored'
  assert_contains "$output" 'Smart flag event check failed (HTTP 200, curl rc 0) — keeping stale flag ignored'
  local warnings=${output//Smart flag event check failed/§}
  warnings=${warnings//[^§]/}
  [ "$warnings" = '§§' ]
  assert_contains "$output" '__poll now=1165 rc=1 known=1 smart=0 tracking=0'
  assert_contains "$output" '__done latch=1120 requests=5'
}

@test "latched polls use the exact latch time and check six times in sixty seconds" {
  run stale_latch_probe budget
  [ "$status" -eq 0 ]
  assert_contains "$output" '__events now=1125 url=/events?start=1120000&end=1125000&types=smartDetectZone&cameras=cam-1'
  assert_contains "$output" '__events now=1175 url=/events?start=1120000&end=1175000&types=smartDetectZone&cameras=cam-1'
  assert_contains "$output" '__poll now=1180 rc=1 known=1 smart=0 tracking=0'
  assert_contains "$output" '__done latch=1120 requests=6'
  assert_contains "$output" '__event_jq=0'
}

@test "motion keeps the same activity hold after smart tracking becomes stale" {
  run stale_hold_probe 0 140 motion-after 0 none none
  [ "$status" -eq 0 ]
  assert_contains "$output" 'treating the flag as stale'
  assert_contains "$output" 'Activity hold ended after 140s (tracking 125s, smart 0s, motion 15s)'
  assert_contains "$output" '__goto=0 now=1140 requests=4'
}

@test "activity hold heartbeat gives reason totals at five and ten minutes" {
  run stale_hold_probe 0 605 mixed 0
  [ "$status" -eq 0 ]
  assert_contains "$output" 'info: Still holding (unknown) after 5m — tracking 5s, smart 5s, motion 5s, unknown 285s'
  assert_contains "$output" 'info: Still holding (unknown) after 10m — tracking 5s, smart 5s, motion 5s, unknown 585s'
  local heartbeats=${output//Still holding/§}
  heartbeats=${heartbeats//[^§]/}
  [ "$heartbeats" = '§§' ]
  assert_contains "$output" 'Activity hold ended after 605s (tracking 5s, smart 5s, motion 5s, unknown 590s)'
  assert_contains "$output" '__goto=0 now=1605 requests=0'
}

@test "smart cap still applies during an open event" {
  run stale_hold_probe 65 130 smart-tracking 0 open
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Max smart wait (65s) hit while tracking active — advancing anyway'
  assert_contains "$output" 'Activity hold ended after 65s (tracking 65s, smart 0s, motion 0s)'
  assert_contains "$output" '__goto=0 now=1065 requests=1'
}

@test "short holds and ordinary polls outside a hold make no event requests" {
  run stale_hold_probe 0 55 smart 0
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Activity hold ended after 55s (tracking 0s, smart 55s, motion 0s)'
  assert_contains "$output" '__goto=0 now=1055 requests=0'
  run stale_latch_probe outside
  [ "$status" -eq 0 ]
  assert_contains "$output" '__poll now=1125 rc=0 known=1 smart=1 tracking=1'
  assert_contains "$output" '__done latch=0 requests=0'
}

@test "an explicit tracking flag still holds when the smart flag is stale" {
  run stale_latch_probe explicit
  [ "$status" -eq 0 ]
  assert_contains "$output" '__poll now=1125 rc=0 known=1 smart=1 tracking=1'
  assert_contains "$output" '__done latch=1120 requests=0'
}

@test "field timeline resumes through a disconnect, trusts a new event, then latches again" {
  run stale_field_probe
  [ "$status" -eq 0 ]
  local warning='Protect reports smart detection with no open smart event for'
  [[ "$output" == *"$warning 120s"*'Camera state=DISCONNECTED — treating as active'*'Activity hold ended after 130s (tracking 125s, smart 0s, motion 0s, unknown 5s)'*'__goto=0 now=1796383127 requests=3'*'New smart event — trusting the smart flag again'*'Activity during dwell — holding'*"$warning 180s"*'Activity hold ended after 185s (tracking 185s, smart 0s, motion 0s)'*'__goto=0 now=1796384901 requests=8'* ]]
  assert_not_contains "$output" 'Protect smart flag cleared'
  assert_not_contains "$output" '__events now=1796383122'
}
