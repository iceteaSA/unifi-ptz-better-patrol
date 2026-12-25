#!/usr/bin/env bats

load tracking_retry_helper

@test "a failed auto-tracking enable at start succeeds on the next attempt" {
  run tracking_retry_probe '{"dynamic_auto_tracking":true,"dwell_seconds":10}'
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Failed to set auto-tracking (HTTP 503)'
  assert_contains "$output" 'Auto-tracking enabled (["person"])'
  assert_contains "$output" '__end tracking_enabled=1'
  assert_contains "$output" $'__patches=1000 1060'
}

@test "auto-tracking enable attempts are at least 60 seconds apart" {
  RETRY_FAILS=99
  run tracking_retry_probe '{"dynamic_auto_tracking":true,"dwell_seconds":10}'
  [ "$status" -eq 0 ]
  assert_contains "$output" '__end tracking_enabled=0'
  [[ "$output" == *$'__patches=1000 1060 1120 1180 1240' ]]
}

@test "enabled auto-tracking and disabled dynamic tracking send no extra PATCH" {
  RETRY_FAILS=0
  run tracking_retry_probe '{"dynamic_auto_tracking":true,"dwell_seconds":10}'
  assert_contains "$output" '__end tracking_enabled=1'
  [[ "$output" == *$'__patches=1000' ]]
  run tracking_retry_probe '{"dynamic_auto_tracking":false,"dwell_seconds":10}'
  assert_contains "$output" '__end tracking_enabled=0'
  [[ "$output" == *$'__patches=' ]]
}

@test "a schedule pause blocks enable attempts and resume starts the 60-second limit" {
  RETRY_FAILS=2 RETRY_PAUSE_UNTIL=1180
  run tracking_retry_probe '{"dynamic_auto_tracking":true,"dwell_seconds":10,"schedule":{"start":"22:00","end":"06:00"}}'
  assert_contains "$output" 'resuming patrol'
  assert_contains "$output" '__end tracking_enabled=1'
  [[ "$output" == *$'__patches=1000 1180 1240' ]]
}

@test "a clock step back does not block the next enable attempt" {
  RETRY_STEP_AT=1030
  run tracking_retry_probe '{"dynamic_auto_tracking":true,"dwell_seconds":10}'
  assert_contains "$output" '__end tracking_enabled=1'
  [[ "$output" == *$'__patches=1000 530' ]]
}
