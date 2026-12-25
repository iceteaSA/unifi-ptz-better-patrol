#!/usr/bin/env bats

load good_move_helper

@test "an acquired goto writes one UTC line with public read mode" {
  export TZ=XXX-2
  umask 077
  run move_probe '{}' 2
  [ "$status" -eq 0 ]
  [ "$(move_file)" = '1008 1970-01-01T00:16:48Z slot=0 confirmed=position camera=Overwatch' ]
  [ "$(stat -c %a "$GOOD_MOVE_DIR/cam-1")" = 644 ]
  [ "$(ls -A "$GOOD_MOVE_DIR")" = cam-1 ]
  assert_not_contains "$output" 'last good move'
}

@test "each acquisition replaces the line and home never counts as a slot" {
  move_audit_mv
  run move_probe '{"home_between_cycles":true}' 6
  [ "$status" -eq 0 ]
  assert_contains "$output" '__goto=-1 now=1036'
  [ "$(grep '^new=' "$BATS_TEST_TMPDIR/moves")" = 'new=1008 1970-01-01T00:16:48Z slot=0 confirmed=position camera=Overwatch
new=1020 1970-01-01T00:17:00Z slot=4 confirmed=position camera=Overwatch
new=1032 1970-01-01T00:17:12Z slot=2 confirmed=position camera=Overwatch
new=1056 1970-01-01T00:17:36Z slot=0 confirmed=position camera=Overwatch' ]
}

@test "acquisition during the hold check after an interrupted dwell is recorded" {
  CAPPED_AT=0
  run move_probe '{}' 2
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Activity during dwell — holding'
  [ "$(move_file)" = '1004 1970-01-01T00:16:44Z slot=0 confirmed=position camera=Overwatch' ]
}

@test "a goto that does not reach its target writes no line" {
  MOVE_POSITION_OFFSET=900
  run move_probe '{}' 4
  [ "$status" -eq 0 ]
  assert_contains "$output" 'Goto target not acquired'
  [ -d "$GOOD_MOVE_DIR" ]
  [ ! -e "$GOOD_MOVE_DIR/cam-1" ]
}

@test "a camera without position targets records an accepted goto only" {
  MOVE_TARGETS=0
  run move_probe '{}' 2
  [ "$status" -eq 0 ]
  [ "$(move_file)" = '1000 1970-01-01T00:16:40Z slot=0 confirmed=http camera=Overwatch' ]
  rm "$GOOD_MOVE_DIR/cam-1"
  FIELD_REJECT_SLOT=0 FIELD_REJECT_CODE=500
  run move_probe '{}' 2
  assert_contains "$output" 'Unexpected HTTP 500 on goto slot 0'
  [ ! -e "$GOOD_MOVE_DIR/cam-1" ]
}

@test "a camera with position targets does not record on HTTP success alone" {
  move_audit_mv
  run move_probe '{}' 3
  [ "$status" -eq 0 ]
  assert_contains "$(< "$BATS_TEST_TMPDIR/moves")" 'confirmed=position'
  assert_not_contains "$(< "$BATS_TEST_TMPDIR/moves")" 'confirmed=http'
}

@test "a read-only directory keeps patrol moving and warns once in an hour" {
  (( EUID != 0 )) || skip 'root can write to a read-only directory'
  printf 'old line\n' > "$GOOD_MOVE_DIR/cam-1"
  chmod 555 "$GOOD_MOVE_DIR"
  MOVE_END=4600
  run move_probe '{}' 9999
  [ "$status" -eq 0 ]
  assert_contains "$output" '__end gotos=300'
  [ "$(move_count 'Cannot write the last good move')" -eq 1 ]
  MOVE_END=4700
  run move_probe '{}' 9999
  chmod 755 "$GOOD_MOVE_DIR"
  [ "$(move_count 'Cannot write the last good move')" -eq 2 ]
  [ "$(move_file)" = 'old line' ]
}

@test "the visible file changes only by a rename of a complete temp file" {
  move_audit_mv
  run move_probe '{}' 3
  [ "$status" -eq 0 ]
  [ "$(< "$BATS_TEST_TMPDIR/moves")" = 'same_dir=yes hidden=yes
new=1008 1970-01-01T00:16:48Z slot=0 confirmed=position camera=Overwatch
same_dir=yes hidden=yes
new=1020 1970-01-01T00:17:00Z slot=4 confirmed=position camera=Overwatch
old=1008 1970-01-01T00:16:48Z slot=0 confirmed=position camera=Overwatch' ]
}

@test "a failed rename keeps the old line and warns" {
  printf 'old line\n' > "$GOOD_MOVE_DIR/cam-1"
  move_audit_mv
  export MOVE_MV_FAILS=1
  run move_probe '{}' 3
  [ "$status" -eq 0 ]
  [ "$(move_file)" = 'old line' ]
  [ "$(move_count 'Cannot write the last good move')" -eq 1 ]
}

@test "a camera name stays on one line and an unsafe id writes no file" {
  run move_record_probe cam-1 $'North\nGate #abc123'
  assert_contains "$output" '__record=0'
  [ "$(move_file)" = '1000 1970-01-01T00:16:40Z slot=3 confirmed=position camera=North Gate #abc123' ]
  # Without a check, mv accepts this id and puts the temp file in the parent.
  run move_record_probe .. North
  assert_contains "$output" '__record=0'
  assert_contains "$output" 'Cannot write the last good move'
  [ ! -e "$GOOD_MOVE_DIR/../.tmp-.." ]
}
