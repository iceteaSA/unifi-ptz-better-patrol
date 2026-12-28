#!/usr/bin/env bats

load lease_helper

setup() { lease_setup; }

@test "acquire, renew, release and status give the answers of the protocol" {
  run lease_ssh "status $CAM"
  [ "$status" -eq 0 ]; [ "$output" = free ]
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$status" -eq 0 ]; [ "$output" = 'ok 1 10000' ]
  [ "$(< "$LEASE_DIR/$CAM")" = 'seq=1 expires=1010000 owner=tracker' ]
  [ "$(< "$LEASE_DIR/$CAM.seq")" = 1 ]
  set_up 1004
  run lease_ssh "status $CAM"
  [ "$status" -eq 0 ]; [ "$output" = 'held 1 6000 tracker' ]
  run lease_ssh "acquire $CAM 10 other"
  [ "$status" -eq 1 ]; [ "$output" = 'refused held 6' ]
  run lease_ssh "renew $CAM 1 15"
  [ "$status" -eq 0 ]; [ "$output" = 'ok 1 15000' ]
  [ "$(< "$LEASE_DIR/$CAM")" = 'seq=1 expires=1019000 owner=tracker' ]
  run lease_ssh "renew $CAM 2 15"
  [ "$status" -eq 1 ]; [ "$output" = lost ]
  run lease_ssh "release $CAM 2"
  [ "$status" -eq 1 ]; [ "$output" = lost ]
  [ -e "$LEASE_DIR/$CAM" ]
  run lease_ssh "release $CAM 1"
  [ "$status" -eq 0 ]; [ "$output" = 'ok 1 0' ]
  [ ! -e "$LEASE_DIR/$CAM" ]
  run lease_ssh "release $CAM 1"
  [ "$status" -eq 1 ]; [ "$output" = lost ]
  run lease_ssh "acquire $CAM 5 tracker"
  [ "$output" = 'ok 2 5000' ]
}

@test "the state is private and its parent stays readable for other users" {
  export LEASE_DIR="$BATS_TEST_TMPDIR/run/lease"
  umask 077
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$BATS_TEST_TMPDIR/run")" = 755 ]
  [ "$(stat -c %a "$LEASE_DIR")" = 700 ]
  [ "$(stat -c %a "$LEASE_DIR"/* | sort -u)" = 600 ]
}

@test "an expired lease cannot be renewed, and a wall clock step changes nothing" {
  lease_ssh "acquire $CAM 10 tracker"
  printf '9000000\n' > "$WALL_FILE"
  run lease_ssh "renew $CAM 1 10"
  [ "$output" = 'ok 1 10000' ]
  # The expiry time is not part of the lease.
  set_up 1010
  run lease_ssh "status $CAM"
  [ "$output" = free ]
  run lease_ssh "renew $CAM 1 10"
  [ "$status" -eq 1 ]; [ "$output" = lost ]
  run lease_ssh "acquire $CAM 10 other"
  [ "$output" = 'ok 2 10000' ]
}

@test "a bad request gives exit 2 and changes no state" {
  lease_ssh "acquire $CAM 10 tracker"
  local before request
  before=$(lease_files)
  local -a bad=(
    '' ' ' 'help' 'acquire' "acquire $CAM" "acquire $CAM 10" "acquire $CAM 0 t" "acquire $CAM 16 t" "acquire $CAM 05 t"
    "acquire $CAM -1 t" "acquire $CAM 1.5 t" "acquire $CAM 10 t extra" "acquire  $CAM 10 t" " acquire $CAM 10 t"
    "acquire ${CAM^^} 10 t" "acquire ${CAM}0 10 t" "acquire ${CAM:1} 10 t" "acquire ../../../../etc/passwd 10 t"
    "acquire $CAM 10 a;b" "acquire $CAM 10 \$(touch $BATS_TEST_TMPDIR/pwned)" "acquire $CAM 10 \`id\`" "acquire $CAM 10 a/b"
    "acquire $CAM 10 $(printf 'a%.0s' {1..33})" "renew $CAM x 10" "renew $CAM 1 16" "renew $CAM 1 0" "renew $CAM a[\$(touch\${IFS}$BATS_TEST_TMPDIR/pwned)] 10"
    "release $CAM" "release $CAM x" "release $CAM 1; rm -rf /" "release $CAM 1 2" "status" "status $CAM x" "status $CAM;id"
    "release $CAM 1"$'\n' "release $CAM 1"$'\n'"id" $'status\t'"$CAM" "ACQUIRE $CAM 10 t"
  )
  for request in "${bad[@]}"; do
    run lease_ssh "$request"
    [ "$status" -eq 2 ] || { echo "accepted: $request"; false; }
    [ "$output" = 'error bad request' ]
  done
  [ "$(lease_files)" = "$before" ]
  [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
}

@test "a manual hold refuses acquire, and renew then ends the lease" {
  mkdir -p "$MANUAL_DIR"
  lease_ssh "acquire $CAM 10 tracker"
  printf 'expires=1050500 reason=moved\n' > "$MANUAL_DIR/$CAM"
  run lease_ssh "renew $CAM 1 10"
  [ "$status" -eq 1 ]; [ "$output" = 'refused manual 51' ]
  [ ! -e "$LEASE_DIR/$CAM" ]
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$status" -eq 1 ]; [ "$output" = 'refused manual 51' ]
  run lease_ssh "status $CAM"
  [ "$status" -eq 0 ]; [ "$output" = 'manual 51' ]
  set_up 1051
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$output" = 'ok 2 10000' ]
}

@test "a manual hold without proof of a person permits acquire and renew" {
  mkdir -p "$MANUAL_DIR"
  local line seq=0
  for line in 'expires=1050500 reason=drift' 'expires=1050500' 'expires=1050500 reason=' 'reason=moved'; do
    printf '%s\n' "$line" > "$MANUAL_DIR/$CAM"
    seq=$(( seq + 1 ))
    run lease_ssh "status $CAM"
    [ "$output" = free ]
    run lease_ssh "acquire $CAM 10 tracker"
    [ "$status" -eq 0 ]; [ "$output" = "ok $seq 10000" ]
    run lease_ssh "renew $CAM $seq 10"
    [ "$status" -eq 0 ]; [ "$output" = "ok $seq 10000" ]
    lease_ssh "release $CAM $seq"
  done
}

@test "arguments replace the SSH request and get the same checks" {
  run env SSH_ORIGINAL_COMMAND="release $CAM 1" bash "$BATS_TEST_DIRNAME/../lease.sh" acquire "$CAM" 10 tracker
  [ "$status" -eq 0 ]; [ "$output" = 'ok 1 10000' ]
  run env -u SSH_ORIGINAL_COMMAND bash "$BATS_TEST_DIRNAME/../lease.sh" renew "$CAM" 1 10
  [ "$status" -eq 0 ]; [ "$output" = 'ok 1 10000' ]
  local before; before=$(lease_files)
  run env SSH_ORIGINAL_COMMAND="release $CAM 1" bash "$BATS_TEST_DIRNAME/../lease.sh" release "$CAM" '1;id'
  [ "$status" -eq 2 ]; [ "$output" = 'error bad request' ]
  run env -u SSH_ORIGINAL_COMMAND bash "$BATS_TEST_DIRNAME/../lease.sh" acquire "$CAM" 16 tracker
  [ "$status" -eq 2 ]; [ "$output" = 'error bad request' ]
  run env -u SSH_ORIGINAL_COMMAND bash "$BATS_TEST_DIRNAME/../lease.sh"
  [ "$status" -eq 2 ]; [ "$output" = 'error bad request' ]
  [ "$(lease_files)" = "$before" ]
}

@test "an unreadable uptime gives an error and no lease" {
  local value
  for value in '' 'abc' '-5.00'; do
    printf '%s\n' "$value" > "$UPTIME_FILE"
    run lease_ssh "acquire $CAM 10 tracker"
    [ "$status" -eq 2 ]; [ "$output" = 'error uptime' ]
    [ ! -e "$LEASE_DIR/$CAM" ]
  done
  rm "$UPTIME_FILE"
  run lease_ssh "status $CAM"
  [ "$status" -eq 2 ]; [ "$output" = 'error uptime' ]
}

@test "unusable state gives an error, and a damaged number gives no lease" {
  export LEASE_DIR="$UPTIME_FILE/lease"
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$status" -eq 2 ]; [ "$output" = 'error state' ]
  export LEASE_DIR="$BATS_TEST_TMPDIR/lease"
  mkdir -p "$LEASE_DIR"
  printf 'x\n' > "$LEASE_DIR/$CAM.seq"
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$status" -eq 2 ]; [ "$output" = 'error state' ]
  [ ! -e "$LEASE_DIR/$CAM" ]
}

@test "the lock of the same camera gives the answer busy, and a different lock does not" {
  mkdir -p "$LEASE_DIR"
  # The lock of a different camera must not stop the request.
  exec 7>>"$LEASE_DIR/$CAM.lock" 8>>"$LEASE_DIR/other.lock"
  flock 7; flock 8
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$status" -eq 2 ]; [ "$output" = 'error busy' ]
  [ ! -e "$LEASE_DIR/$CAM" ]
  exec 7>&-
  run lease_ssh "acquire $CAM 10 tracker"
  [ "$output" = 'ok 1 10000' ]
}

@test "two acquire requests at the same time give one lease" {
  local number
  for number in 1 2 3 4 5 6; do
    lease_ssh "acquire $CAM 10 t$number" > "$BATS_TEST_TMPDIR/answer-$number" &
  done
  wait
  [ "$(cat "$BATS_TEST_TMPDIR"/answer-* | grep -c '^ok 1 10000$')" -eq 1 ]
  [ "$(cat "$BATS_TEST_TMPDIR"/answer-* | grep -c '^refused held 10$')" -eq 5 ]
}
