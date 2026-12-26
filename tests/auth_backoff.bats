#!/usr/bin/env bats

load auth_backoff_helper

setup() { auth_prepare; }

@test "a rejected hourly login keeps the old session until a new login works" {
  local mode
  for mode in rate-limited failure transfer empty malformed no-csrf no-cookie; do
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
  [[ "$output" == *'__shared_again logins=5'* ]]
}

@test "a failed cookie rename leaves no session instead of a mixed session" {
  run backoff_publish_probe cookie
  [ "$status" -eq 0 ]
  [[ "$output" == *'Auth failed — cannot replace the session files'* ]]
  [[ "$output" == *'__rejected last_auth=0'* ]]
  [[ "$output" == *$'__after logins=2 headers= cookie=jar-sample-session-one'* ]]
  [[ "$output" == *'__waiting logins=2'* ]]
  [[ "$output" == *'__renewed logins=3 headers=TOKEN: sample-session-two|X-CSRF-Token: sample-csrf-two cookie=jar-sample-session-two'* ]]
}

@test "a failed header rename keeps the complete old session" {
  run backoff_publish_probe headers
  [ "$status" -eq 0 ]
  [[ "$output" == *'Auth failed — cannot replace the session files'* ]]
  [[ "$output" == *'__after logins=2 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one'* ]]
}

@test "a login reply without a cookie is rejected with its reason" {
  run auth_probe no-cookie
  [ "$status" -eq 0 ]
  [[ "$output" == *'Auth failed — no session cookie in login reply'* ]]
  [[ "$output" == *'__session-kept'* ]]
}

@test "an endpoint that always answers 403 causes at most 2 logins in 10 minutes" {
  run backoff_denied_probe 1600 /cameras/cam1/ptz/position
  [ "$status" -eq 0 ]
  [[ "$output" == *'__denied logins=2 '* ]]
  [[ "$output" == *'Auth error on GET /cameras/cam1/ptz/position (HTTP 403) — last login was good'* ]]
  local rest=$output warnings=0
  while [[ "$rest" == *'last login was good'* ]]; do
    rest=${rest#*last login was good}
    warnings=$(( warnings + 1 ))
  done
  (( warnings >= 8 && warnings <= 10 ))
}

@test "several denied endpoints share the login limit" {
  run backoff_denied_probe 4600 /cameras/cam1 /cameras/cam1/ptz/position /cameras/cam1/ptz/goto/0 /cameras/cam1/ptz/goto/1 /cameras/cam1/ptz/goto/2
  [ "$status" -eq 0 ]
  local logins=${output##*__denied logins=}
  logins=${logins%% *}
  # One login for each endpoint, then one in 10 minutes. No retry would also be a fault.
  (( logins >= 5 && logins <= 10 ))
}

@test "a lost session logs in at once although a different endpoint is denied" {
  run backoff_session_lost_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__denied logins=2 '* ]]
  [[ "$output" == *'__lost logins=3'* ]]
}

@test "an endpoint that a login corrects keeps the 60-second limit" {
  run backoff_corrected_probe
  [ "$status" -eq 0 ]
  [[ "$output" != *'__failed'* ]]
  [[ "$output" == *'__corrected logins=3'* ]]
}

@test "the cookie check accepts curl jar lines and rejects comments" {
  local jar="$BATS_TEST_TMPDIR/jar"
  printf '# Netscape HTTP Cookie File\n\n#HttpOnly_127.0.0.1\tFALSE\t/\tTRUE\t0\tTOKEN\tsample\n' > "$jar"
  _api_jar_has_cookie "$jar"
  printf '# Netscape HTTP Cookie File\n\n127.0.0.1\tFALSE\t/\tTRUE\t0\tTOKEN\tsample' > "$jar"
  _api_jar_has_cookie "$jar"
  printf '# Netscape HTTP Cookie File\n# comment\n\n' > "$jar"
  run _api_jar_has_cookie "$jar"
  [ "$status" -eq 1 ]
  : > "$jar"
  run _api_jar_has_cookie "$jar"
  [ "$status" -eq 1 ]
}

@test "a login less than 60 seconds old blocks the first login for an endpoint" {
  run backoff_fresh_login_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__fresh_at=1000 logins=1'* ]]
  [[ "$output" == *'__fresh_at=1059 logins=1'* ]]
  [[ "$output" == *'__fresh_at=1060 logins=2'* ]]
}
