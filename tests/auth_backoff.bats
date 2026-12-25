#!/usr/bin/env bats

load auth_backoff_helper

setup() { auth_prepare; }

@test "a rejected hourly login keeps the old session until a new login works" {
  local mode
  for mode in rate-limited failure transfer empty malformed no-csrf; do
    rm -rf "$AUTH_AUDIT_DIR"
    mkdir -p "$AUTH_AUDIT_DIR"
    AUTH_MODE=success
    run backoff_session_probe "$mode"
    [ "$status" -eq 0 ]
    [[ "$output" == *'Auth failed — '* ]]
    [[ "$output" == *'__first logins=1 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one'* ]]
    [[ "$output" == *$'__rejected\n'* ]]
    [[ "$output" == *'__rejected logins=2 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one'* ]]
    [[ "$output" == *'__waiting logins=2 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one'* ]]
    [[ "$output" == *'__renewed logins=3 headers=TOKEN: sample-session-two|X-CSRF-Token: sample-csrf-two cookie=jar-sample-session-two'* ]]
  done
}

@test "login delay doubles from 10 to 300 seconds and a good login resets it" {
  run backoff_delay_probe
  [ "$status" -eq 0 ]
  local expected
  for expected in '__at=2000 logins=2' '__at=2009 logins=2' '__at=2010 logins=3' '__at=2029 logins=3' \
    '__at=2030 logins=4' '__at=2069 logins=4' '__at=2070 logins=5' '__at=2149 logins=5' \
    '__at=2150 logins=6' '__at=2309 logins=6' '__at=2310 logins=7' '__at=2609 logins=7' \
    '__at=2610 logins=8' '__at=2909 logins=8' '__at=2910 logins=9' \
    '__reset_at=3300 logins=11' '__reset_at=3309 logins=11' '__reset_at=3310 logins=12'; do
    [[ "$output" == *"$expected"* ]]
  done
}

@test "a failed login in a command substitution delays the parent process" {
  run backoff_subshell_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__subshell logins=2'* ]]
}

@test "a clock step back does not extend the login delay" {
  run backoff_clock_back_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__clock_back logins=3'* ]]
}

@test "session temp files stay private and cleanup removes all of them" {
  run backoff_cleanup_probe
  [ "$status" -eq 0 ]
  local mode
  for mode in success rate-limited no-csrf; do
    [[ "$output" == *"__$mode modes=600"$'\n'* ]]
    [[ "$output" == *"__$mode left=0"* ]]
  done
}

@test "one hour of rejected logins during an activity hold sends at most 20 requests" {
  run backoff_hold_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'Tracking/motion active — holding (smart)'* ]]
  [[ "$output" == *'Still holding (unknown) after'* ]]
  [[ "$output" == *'Auth failed — login rate-limited (HTTP 429)'* ]]
  [[ "$output" != *'consecutive failures — backing off'* ]]
  [[ "$output" == *'__hour logins='* ]]
  local logins=${output##*__hour logins=}
  logins=${logins%%$'\n'*}
  # One login is the good one before the hold. Zero retries would also be a fault.
  (( logins >= 10 && logins <= 21 ))
}

@test "a delay that cannot be stored still blocks repeated logins" {
  run backoff_unwritable_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__subshell logins=1'* ]]
  [[ "$output" == *'__same_second logins=2'* ]]
  [[ "$output" == *'__subshell_due logins=2'* ]]
  [[ "$output" == *'__due logins=3'* ]]
  [[ "$output" == *'__doubled logins=3'* ]]
  [[ "$output" == *'__recovered logins=4 stored=yes'* ]]
}
