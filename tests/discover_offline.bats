#!/usr/bin/env bats

load log_body_helper

# body_prepare keeps the EXIT trap of api_init away from Bats.
teardown() { api_cleanup; }

EAST='{"id":"aa1","name":"East","type":"UVC G6 PTZ","state":"CONNECTED"}'
WEST='{"id":"bb2","name":"Overwatch West - PTZ","type":"UVC G6 PTZ","state":"DISCONNECTED"}'
NORTH='{"id":"cc3","name":"North","featureFlags":{"isPtz":true},"state":"CONNECTING"}'
FIXED='{"id":"dd4","name":"Door","type":"UVC G5 Bullet","state":"DISCONNECTED"}'
WEST_LINE='[WARN] [main] Overwatch West - PTZ (bb2): state DISCONNECTED — skipped by discovery'
NORTH_LINE='[WARN] [main] North (cc3): state CONNECTING — skipped by discovery'

# Prepare as ptz-patrol.sh does. The command discover.sh does not set the file.
daemon_prepare() {
  body_prepare "$@"
  _DISCOVER_SKIPPED_FILE="$_COOKIE_TEMP.skipped"
}

# Arguments: the ids that discovery must return, then the log lines without their time.
discover_check() {
  body_capture discover_ptz_cameras
  [ "$(command jq -r 'map(.id) | join(" ")' <<< "$CAPTURED")" = "$1" ]
  [ "$(sed 's/^\[[^]]*\] //' <<< "$JOURNAL")" = "$2" ]
}

@test "discovery logs a skipped PTZ camera and does not return it" {
  daemon_prepare "200 [$EAST,$WEST,$FIXED]" '200 []'
  discover_check aa1 "$WEST_LINE"
}

@test "discovery logs skipped cameras again only when their set changes" {
  daemon_prepare "200 [$WEST]" "200 [$WEST]" "200 [$NORTH,$WEST]" "200 [$WEST,$NORTH]" "200 [$NORTH]" \
    '200 []' "200 [$NORTH]"
  discover_check '' "$WEST_LINE"
  discover_check '' ''
  discover_check '' "$WEST_LINE"$'\n'"$NORTH_LINE"
  discover_check '' ''
  discover_check '' "$NORTH_LINE"
  discover_check '' ''
  discover_check '' "$NORTH_LINE"
}

@test "a failed camera list does not change the set of skipped cameras" {
  daemon_prepare "200 [$WEST]" '503 ' '503 ' '503 ' "200 [$WEST]"
  _LOG_LEVEL=2
  discover_check '' "$WEST_LINE"
  discover_check '' ''
  discover_check '' ''
}

@test "a PTZ camera without a state or a name still gets a complete line" {
  daemon_prepare '200 [{"id":"ee5","type":"PTZ"}]'
  discover_check '' '[WARN] [main] (unnamed) (ee5): state UNKNOWN — skipped by discovery'
}

@test "an empty or blank field gets its own text and does not move the other fields" {
  daemon_prepare '200 [{"id":"ff6","name":"Empty state","type":"PTZ","state":""},{"id":"gg7","name":" ","type":"PTZ","state":"DISCONNECTED"}]'
  discover_check '' '[WARN] [main] Empty state (ff6): state UNKNOWN — skipped by discovery
[WARN] [main] (unnamed) (gg7): state DISCONNECTED — skipped by discovery'
}

@test "a skipped camera without an id is named and tells that the id is missing" {
  daemon_prepare '200 [{"name":"Lost","type":"PTZ","state":"DISCONNECTED"}]' '200 [{"id":"","type":"PTZ"}]' "200 [$WEST]"
  discover_check '' '[WARN] [main] Lost (no id): state DISCONNECTED — skipped by discovery'
  discover_check '' ''
  discover_check '' "$WEST_LINE"
}

@test "the discover command keeps no file and logs the skipped cameras each time" {
  body_prepare "200 [$WEST]" "200 [$WEST]"
  discover_check '' "$WEST_LINE"
  discover_check '' "$WEST_LINE"
  [ ! -e "$_COOKIE_TEMP.skipped" ]
}

@test "only the owner can read the file with the skipped cameras" {
  umask 022
  daemon_prepare "200 [$WEST]"
  discover_check '' "$WEST_LINE"
  [ "$(stat -c %a "$_COOKIE_TEMP.skipped")" = 600 ]
}

@test "cleanup removes the file with the skipped cameras" {
  daemon_prepare "200 [$WEST]"
  discover_check '' "$WEST_LINE"
  [ -e "$_COOKIE_TEMP.skipped" ]
  api_cleanup
  [ ! -e "$_COOKIE_TEMP.skipped" ]
}
