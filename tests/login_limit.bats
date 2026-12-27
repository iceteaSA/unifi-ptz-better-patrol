#!/usr/bin/env bats

load login_limit_helper

setup() { auth_prepare; }

# Sets LINES_FOUND to the number of output lines that contain the text.
count_lines() {
  local line
  LINES_FOUND=0
  while IFS= read -r line; do
    [[ "$line" != *"$1"* ]] || LINES_FOUND=$(( LINES_FOUND + 1 ))
  done <<< "$output"
}

@test "a fifth login in 60 seconds sends no request and a free slot sends it" {
  run limit_full_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'Login delayed by the shared limit (4 in 60s) — next free slot in 31s'* ]]
  [[ "$output" == *'__full rc=1 wait=31 delay=0 logins=0 ledger=1000 1010 1020 1030'* ]]
  [[ "$output" == *'__boundary rc=1 wait=1 delay=0 logins=0 '* ]]
  [[ "$output" == *'__free rc=0 wait=0 delay=0 logins=1 ledger=1010 1020 1030 1061'* ]]
}

@test "failed login requests use slots of the shared limit" {
  run limit_failed_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__process4 rc=1 wait=0 delay=10 logins=4 ledger=1000 1000 1000 1000'* ]]
  [[ "$output" == *'__process5 rc=1 wait=61 delay=0 logins=4 '* ]]
}

@test "only one of two processes gets the last slot" {
  run limit_race_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__race logins=1 ledger=990 991 992 1000'* ]]
  [[ "$output" == *'Login delayed by the shared limit (4 in 60s) — next free slot in 51s'* ]]
  [[ "$output" != *'Cannot use the shared login limit'* ]]
}

@test "a lock or ledger that is not usable gives one warning and the own login delay" {
  local item
  for item in lock ledger directory flock held; do
    rm -rf "$AUTH_AUDIT_DIR" "$LOGIN_LIMIT_DIR"
    mkdir -p "$AUTH_AUDIT_DIR"
    run limit_fallback_probe "$item"
    [ "$status" -eq 0 ]
    [[ "$output" == *'__first rc=1 wait=0 delay=10 logins=1 '* ]]
    [[ "$output" == *'Login delayed after a failure — next attempt in 10s'* ]]
    [[ "$output" == *'__delayed rc=1 wait=10 delay=10 logins=1 '* ]]
    [[ "$output" == *'__second rc=0 wait=0 delay=0 logins=2 '* ]]
    count_lines 'Cannot use the shared login limit'
    [ "$LINES_FOUND" -eq 1 ]
  done
}

@test "the startup retry sleeps until the shared limit has a free slot" {
  run limit_ready_probe
  [ "$status" -eq 0 ]
  count_lines '__sleep'
  [ "$LINES_FOUND" -eq 1 ]
  [[ "$output" == *'__sleep 31'* ]]
  [[ "$output" == *'The shared login limit has no free slot — retrying in 31s'* ]]
  # No request was sent, so the log must not show a failed login.
  [[ "$output" != *'Auth attempt'* ]]
  [[ "$output" == *'__ready at=1061 logins=1'* ]]
}

@test "a login that the shared limit stops does not mark an endpoint as denied" {
  run limit_reauth_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'Login delayed by the shared limit'* ]]
  [[ "$output" == *$'__denied logins=1 endpoints=\n'* ]]
  [[ "$output" == *'__free logins=2'* ]]
}

@test "ledger times later than the uptime do not block a login" {
  run limit_old_boot_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__old_boot rc=0 wait=0 delay=0 logins=1 ledger=1000'* ]]
}

@test "discover.sh tells the operator when the shared limit stops its login" {
  run limit_discover_probe
  [ "$status" -eq 1 ]
  [[ "$output" == *'The shared login limit has no free slot — run this command again in '* ]]
  [ ! -e "$AUTH_AUDIT_DIR/logins" ]
}

@test "a slot counts from the time of the request, not from the start of its setup" {
  run limit_send_time_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__process4 rc=0 wait=0 delay=0 logins=4 ledger=1002 1002 1002 1002'* ]]
  [[ "$output" == *'__boundary rc=1 wait=1 delay=0 logins=4 '* ]]
  [[ "$output" == *'__free rc=0 wait=0 delay=0 logins=5 '* ]]
}

@test "a wall clock step back does not clear the shared limit" {
  run limit_wall_step_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__stepped rc=1 wait=1 delay=0 logins=4 ledger=500 500 500 500'* ]]
  [[ "$output" == *'__free rc=0 wait=0 delay=0 logins=5 ledger=561'* ]]
}

@test "a fallback in a command substitution writes the warning one time and not to its output" {
  run limit_quiet_fallback_probe
  [ "$status" -eq 0 ]
  count_lines 'Cannot use the shared login limit'
  [ "$LINES_FOUND" -eq 1 ]
  [[ "$output" == *'Cannot use the shared login limit'*'__next_poll'* ]]
  [[ "$output" == *'__substitution logins=2'* ]]
  [[ "$output" == *'__quiet logins=3'* ]]
  [[ "$output" != *'__captured'* && "$output" != *'__left'* ]]
}

@test "a failed ledger write or move keeps the old requests" {
  local step
  for step in write move; do
    rm -rf "$AUTH_AUDIT_DIR" "$LOGIN_LIMIT_DIR"
    mkdir -p "$AUTH_AUDIT_DIR"
    run limit_failed_write_probe "$step"
    [ "$status" -eq 0 ]
    [[ "$output" == *'__failed rc=2 ledger=990 991 992'$'\n'* ]]
    [[ "$output" == *'__healthy rc=0 wait=0 delay=0 logins=1 ledger=990 991 992 1000'* ]]
    [[ "$output" == *'__fifth rc=1 wait=51 delay=0 logins=1 '* ]]
    # Only the lock and the ledger stay in the directory.
    [[ "$output" == *'__files=.[!.]* login.lock logins |'* ]]
  done
}

@test "four requests that return at 1003 block a fifth login until 1064" {
  run limit_two_wave_probe
  [ "$status" -eq 0 ]
  [[ "$output" != *'__timeout'* && "$output" != *'Cannot use the shared login limit'* ]]
  [[ "$output" =~ '__in_flight ledger=pending 1000 '[0-9]+' pending 1000 '[0-9]+' pending 1000 '[0-9]+' pending 1000 '[0-9]+$'\n' ]]
  [[ "$output" == *'__returned ledger=1003 1003 1003 1003'$'\n'* ]]
  [[ "$output" == *'__refused rc=1 wait=1 delay=0 logins=4 '* ]]
  [[ "$output" == *'__free rc=0 wait=0 delay=0 logins=5 ledger=1064'* ]]
}

@test "a reservation that cannot be finished blocks until 1071" {
  run limit_not_finished_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__process4 rc=0 '* ]]
  [[ "$output" == *'__refused rc=1 wait=1 delay=0 logins=4 '* ]]
  [[ "$output" == *'__free rc=0 wait=0 delay=0 logins=5 ledger=1071'* ]]
}

@test "the reservation of a stopped process ends at 1071" {
  run limit_stopped_probe
  [ "$status" -eq 0 ]
  [[ "$output" != *'__process'* ]]
  [[ "$output" == *'__refused rc=1 wait=1 delay=0 logins=4 '* ]]
  [[ "$output" == *'__free rc=0 wait=0 delay=0 logins=5 ledger=1071'* ]]
}

@test "a login that stops in its setup uses no slot" {
  run limit_failed_setup_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__setup rc=1 wait=0 delay=10 logins=0 ledger='$'\n'* || "$output" == *'__setup rc=1 wait=0 delay=10 logins=0 ledger=' ]]
}

@test "an uptime that is not readable or not a number gives the fallback and no slot" {
  local value
  for value in missing '' $'\n' $'abc 5\n' $'-5.0 1\n' $'12x.0 1\n' $'.5 1\n' $'007.0 1\n'; do
    rm -rf "$AUTH_AUDIT_DIR"
    mkdir -p "$AUTH_AUDIT_DIR"
    run limit_bad_uptime_probe "$value"
    [ "$status" -eq 0 ]
    [[ "$output" == *'__slot rc=2 ledger=997 998 999 1000'$'\n'* ]]
    [[ "$output" == *'__second rc=0 wait=0 delay=0 logins=2 ledger=997 998 999 1000'* ]]
    count_lines 'Cannot use the shared login limit'
    [ "$LINES_FOUND" -eq 1 ]
  done
}

@test "the directory of the shared limit has mode 0755 for each umask" {
  run limit_directory_probe
  [ "$status" -eq 0 ]
  [[ "$output" == *'__umask=000 modes=755,755'* ]]
  [[ "$output" == *'__umask=077 modes=755,755'* ]]
}

@test "a camera process writes its own fallback warning after the main process" {
  run limit_child_warning_probe
  [ "$status" -eq 0 ]
  count_lines 'Cannot use the shared login limit'
  [ "$LINES_FOUND" -eq 2 ]
  output=${output#*__camera}
  count_lines 'Cannot use the shared login limit'
  [ "$LINES_FOUND" -eq 1 ]
  [[ "$output" == *'__second rc=0 wait=0 delay=0 logins=3 '* ]]
}
