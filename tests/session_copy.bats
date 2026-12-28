#!/usr/bin/env bats

load login_limit_helper

setup() { auth_prepare; }

@test "six renewals at the same time send four logins in the first 60 seconds" {
  run limit_renewal_probe
  [ "$status" -eq 0 ]
  # The first of these logins is the start login of the main process.
  [[ "$output" == *'__renewal at=4600 logins=5'* ]]
  [[ "$output" == *'__renewal at=4660 logins=5'* ]]
  [[ "$output" == *'__renewal at=4661 logins=7'* ]]
}

@test "a camera process starts with a private copy of the session and renews only that copy" {
  run limit_copy_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'Started with a copy of the main session'* ]]
  [[ "$output" == *'__modes=600,600'* ]]
  [[ "$output" == *'__copy logins=1 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one'* ]]
  [[ "$output" == *'last login was good 59s ago, no new login'* ]]
  [[ "$output" == *'__fresh logins=1'* ]]
  [[ "$output" == *'__renewed logins=2 headers=TOKEN: sample-session-two|X-CSRF-Token: sample-csrf-two cookie=jar-sample-session-two'* ]]
  [[ "$output" == *'__main logins=2 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one'* ]]
}

@test "a session copy that is not complete is not used and the process logs in" {
  local fault
  for fault in no-cookie-file no-header-file no-cookie half-headers; do
    rm -rf "$AUTH_AUDIT_DIR"
    mkdir -p "$AUTH_AUDIT_DIR"
    run limit_bad_copy_probe "$fault"
    [ "$status" -eq 0 ]
    [[ "$output" == *'No usable copy of the main session — this process logs in'* ]]
    [[ "$output" == *'__unused logins=1 headers= cookie='$'\n'* ]]
    [[ "$output" == *"__$fault logins=2 headers=TOKEN: sample-session-one|X-CSRF-Token: sample-csrf-one cookie=jar-sample-session-one"* ]]
  done
}

@test "a main login in a command substitution starts the renewal period of all processes" {
  run limit_subshell_session_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__period logins=1'* ]]
  [[ "$output" == *'__due logins=2'* ]]
}

@test "a missing session file does not stop a process with strict shell options" {
  # Only some Bash versions stop here, for example 5.2.37 of the recorder.
  run bash -c '
    set -euo pipefail
    source "$1/api.sh"
    _COOKIE_TEMP="$2/missing-cookie"; _AUTH_HEADERS_TEMP="$2/headers"
    _SESSION_COOKIE=old; _SESSION_HEADERS=old
    printf "TOKEN: a\nX-CSRF-Token: b\n" > "$_AUTH_HEADERS_TEMP"
    api_save_session
    printf "cookie=<%s> headers=<%s>\n" "$_SESSION_COOKIE" "$_SESSION_HEADERS"
  ' strict "$BATS_TEST_DIRNAME/.." "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]
  [ "$output" = $'cookie=<> headers=<TOKEN: a\nX-CSRF-Token: b>' ]
}
